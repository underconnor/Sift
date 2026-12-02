import Foundation
import XCTest
@testable import SiftCore

final class MCPRequestHandlerTests: StoreFixture {
    typealias Object = [String: Any]
    var handler: MCPRequestHandler!

    override func setUpWithError() throws {
        try super.setUpWithError()
        handler = MCPRequestHandler(store: store)
    }

    func request(_ method: String, _ params: Object = [:], id: Any = "test") throws -> Object {
        let data = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": method, "params": params, "id": id])
        let output = try XCTUnwrap(handler.handle(data))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: output) as? Object)
    }

    func result(_ method: String, _ params: Object = [:]) throws -> Object {
        try XCTUnwrap(request(method, params)["result"] as? Object)
    }

    func tool(_ name: String, _ arguments: Object = [:]) throws -> Object {
        let answer = try result("tools/call", ["name": name, "arguments": arguments])
        XCTAssertNotEqual(answer["isError"] as? Bool, true, "\(answer)")
        let content = try XCTUnwrap((answer["content"] as? [Object])?.first?["text"] as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? Object)
    }

    func testPendingLocalTranscriptIsDisclosedToReaders() throws {
        var doc = RecordingDocument(title: "Saved audio", segments: [.init(start: 0, end: 2, text: "Live text", origin: .live)], pendingLocalFinalizationFrom: 2)
        doc.recordLocalFinalizationIssue(.emptyTail)
        try store.save(doc)
        let args = ["recording_id": doc.id.uuidString]
        XCTAssertEqual(try tool("get_recording", args)["pendingLocalFinalizationFrom"] as? Double, 2)
        XCTAssertEqual(try tool("get_transcript", args)["incomplete"] as? Bool, true)
        XCTAssertEqual((try tool("get_transcript", args)["localFinalizationIssue"] as? Object)?["kind"] as? String, "emptyTail")
        try store.update(id: doc.id) { $0.pendingLocalFinalizationFrom = nil }
        XCTAssertEqual(try tool("get_transcript", args)["incomplete"] as? Bool, false)
        XCTAssertNil(try tool("get_transcript", args)["localFinalizationIssue"])
    }

    func testNegotiatesBothVersionsListsOnlyReadToolsAndSuppressesNotificationReplies() throws {
        for (requested, expected) in [("2024-11-05", "2024-11-05"), ("2025-03-26", "2025-03-26"), ("unknown", "2025-03-26")] {
            let initialize = try result("initialize", ["protocolVersion": requested, "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]])
            XCTAssertEqual(initialize["protocolVersion"] as? String, expected)
        }
        let tools = try XCTUnwrap(result("tools/list")["tools"] as? [Object])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), ["list_recordings", "search_recordings", "get_recording", "get_transcript", "get_summary", "get_audio"])
        XCTAssertNil(handler.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)))
        let batch = Data(#"[{"jsonrpc":"2.0","id":7,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/initialized"}]"#.utf8)
        let replies = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(handler.handle(batch))) as? [Object])
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(replies.first?["id"] as? Int, 7)
        XCTAssertEqual((try request("recordings/delete")["error"] as? Object)?["code"] as? Int, -32601)
        _ = try tool("list_recordings")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.rootURL.path))
    }

    func testToolsPaginateRecordingsAndReassembleLongMultilingualTranscriptAndSummary() throws {
        let text = String(repeating: "🦦숭실 café. ", count: 6000)
        let segment = TranscriptSegment(start: 1, end: 4, speakerID: "A", text: text)
        let doc = RecordingDocument(title: "Lecture", createdAt: Date(timeIntervalSince1970: 10), tags: ["course"],
                                    segments: [segment], summary: text, notes: "test note")
        try store.save(doc)
        let earlier = RecordingDocument(title: "Earlier", createdAt: Date(timeIntervalSince1970: 9))
        try store.save(earlier)
        let page = try tool("list_recordings", ["limit": 1])
        XCTAssertEqual((page["recordings"] as? [Object])?.first?["title"] as? String, "Lecture")
        let next = try tool("list_recordings", ["cursor": try XCTUnwrap(page["nextCursor"] as? String), "limit": 1])
        XCTAssertEqual((next["recordings"] as? [Object])?.first?["title"] as? String, "Earlier")
        XCTAssertNil(next["nextCursor"])
        XCTAssertEqual((try tool("search_recordings", ["query": "course"])["recordings"] as? [Object])?.count, 1)
        let arguments = ["recording_id": doc.id.uuidString]
        XCTAssertEqual(try tool("get_recording", arguments)["notes"] as? String, "test note")
        for name in ["get_transcript", "get_summary"] {
            var args = arguments
            var collected = ""
            var pages = 0
            repeat {
                let result = try tool(name, args)
                if name == "get_transcript" {
                    let segments = try XCTUnwrap(result["segments"] as? [Object])
                    for s in segments {
                        XCTAssertEqual(s["speakerID"] as? String, "A")
                        collected += try XCTUnwrap(s["text"] as? String)
                    }
                } else { collected += try XCTUnwrap(result["summary"] as? String) }
                args["cursor"] = result["nextCursor"] as? String
                pages += 1
                XCTAssertLessThan(pages, 100)
            } while args["cursor"] != nil && pages < 100
            XCTAssertGreaterThan(pages, 1)
            XCTAssertEqual(collected, text)
        }
    }

    func testResourceReadsUseRegisteredAssetIDsAndReturnAudioOnlyOnExplicitRead() throws {
        let bytes = Data([0x52, 0x49, 0x46, 0x46, 0xff])
        let asset = AudioAsset(relativePath: "mic.wav", source: .microphone)
        let doc = RecordingDocument(title: "Synthetic", audioFiles: [asset],
                                    segments: [TranscriptSegment(start: 0, end: 1, text: "hello")], summary: "short")
        try store.save(doc)
        let file = try store.audioURL(recordingID: doc.id, asset: asset)
        try bytes.write(to: file)
        let base = "sift://recordings/\(doc.id)"
        let uri = "\(base)/audio/\(asset.id)"
        let resources = try XCTUnwrap(result("resources/list")["resources"] as? [Object])
        XCTAssertEqual(Set(resources.compactMap { $0["uri"] as? String }), ["\(base)/summary", "\(base)/transcript", uri])
        let assets = try XCTUnwrap(tool("get_audio", ["recording_id": doc.id.uuidString])["audioFiles"] as? [Object])
        XCTAssertEqual(assets.first?["uri"] as? String, uri)
        XCTAssertEqual(assets.first?["path"] as? String, file.path)
        XCTAssertNil(assets.first?["blob"])
        for (kind, expected) in [("summary", "short"), ("transcript", "hello")] {
            let contents = try XCTUnwrap(result("resources/read", ["uri": "\(base)/\(kind)"])["contents"] as? [Object])
            XCTAssertTrue((contents.first?["text"] as? String)?.contains(expected) == true)
        }
        let audio = try XCTUnwrap(result("resources/read", ["uri": uri])["contents"] as? [Object])
        XCTAssertEqual(audio.first?["blob"] as? String, bytes.base64EncodedString())
        XCTAssertEqual(audio.first?["mimeType"] as? String, "audio/wav")
        for invalid in ["file:///etc/hosts", "\(base)/audio/\(UUID())", "\(base)/audio/../../x", uri + "?extra"] {
            XCTAssertNotNil(try request("resources/read", ["uri": invalid])["error"])
        }
        try Data(repeating: 0, count: MCPRequestHandler.maximumAudioBytes + 1).write(to: file)
        XCTAssertNotNil(try request("resources/read", ["uri": uri])["error"])
        try FileManager.default.removeItem(at: file)
        let outside = temporary.appendingPathComponent("outside")
        try bytes.write(to: outside)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        XCTAssertNotNil(try request("resources/read", ["uri": uri])["error"])
    }

    func testPagedResourcesCrossRecordingBoundariesAndSurfaceSkippedManifest() throws {
        let older = RecordingDocument(title: "Older", createdAt: Date(timeIntervalSince1970: 2))
        let newer = RecordingDocument(title: "Newer", createdAt: Date(timeIntervalSince1970: 3))
        try store.save(older)
        try store.save(newer)
        let bad = UUID()
        try Data([2]).write(to: store.directory(for: bad).appendingPathComponent("recording.json"))
        let first = try result("resources/list", ["limit": 3])
        let more = try XCTUnwrap(first["nextCursor"] as? String)
        let last = try result("resources/list", ["limit": 3, "cursor": more])
        XCTAssertEqual((last["resources"] as? [Object])?.first?["uri"] as? String, "sift://recordings/\(older.id)/transcript")
        XCTAssertNil(last["nextCursor"])
        let metadata = try XCTUnwrap(first["_meta"] as? Object)
        XCTAssertEqual(metadata["omittedRecordingCount"] as? Int, 1)
        let search = try tool("search_recordings", ["query": "Newer"])
        XCTAssertEqual(search["omittedRecordingCount"] as? Int, 1)
        XCTAssertEqual((search["recordings"] as? [Object])?.count, 1)
    }
}
