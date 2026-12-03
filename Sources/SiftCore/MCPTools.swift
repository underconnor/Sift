import Foundation

extension MCPRequestHandler {
    static var toolDefinitions: [Object] {
        let id: Object = ["type": "string", "format": "uuid", "description": "Recording UUID."]
        let cursor: Object = ["type": "string", "description": "nextCursor from the previous page of the same request."]
        let page: Object = ["cursor": cursor, "limit": ["type": "integer", "minimum": 1, "maximum": maximumPageSize]]
        func tool(_ name: String, _ description: String, _ properties: Object, _ required: [String] = []) -> Object {
            ["name": name, "description": description,
             "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false] as Object]
        }
        let recordingPage = page.merging(["recording_id": id]) { $1 }
        let transcript = recordingPage.merging(["view": ["type": "string", "enum": ["display", "all", "live", "final", "edited"]]]) { $1 }
        return [
            tool("list_recordings", "List recording metadata, newest first.", page),
            tool("search_recordings", "Find recordings by title, transcript, summary, notes or tags.", page.merging(["query": ["type": "string"]]) { $1 }, ["query"]),
            tool("get_recording", "Read metadata, bounded notes and collection counts for one recording.", ["recording_id": id], ["recording_id"]),
            tool("get_transcript", "Read timestamped segments. The display view adds displaySpeaker for the reader's localized speaker label. view=all includes every stored revision. Follow nextCursor to the end. A long segment can span pages with the same ID.", transcript, ["recording_id"]),
            tool("get_summary", "Read the saved summary. Follow nextCursor for remaining text.", ["recording_id": id, "cursor": cursor], ["recording_id"]),
            tool("get_audio", "List original audio asset IDs, local paths and resource URIs. Read an audio resource explicitly for bytes (2 MiB maximum).", recordingPage, ["recording_id"])
        ]
    }

    func callTool(_ params: Object, language: InterfaceLanguage) throws -> Object {
        guard let name = params["name"] as? String else { throw Failure.params("Missing tool name.") }
        let args = try Self.object(params["arguments"])
        do {
            let payload: Object
            switch name {
            case "list_recordings", "search_recordings":
                var query = ""
                if name == "search_recordings" {
                    guard let term = args["query"] as? String, !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          term.utf8.count <= 4096 else { throw Failure.params("Provide a nonempty query up to 4096 bytes.") }
                    query = term
                }
                let listing = try store.listWithWarnings()
                let matches = query.isEmpty ? listing.documents : listing.documents.filter { $0.matches(query) }
                payload = try Self.page(matches, key: "recordings", args: args, transform: Self.metadata)
                    .merging(Self.warningMetadata(listing.warnings)) { $1 }
            case "get_recording", "get_summary", "get_audio", "get_transcript":
                guard let rawID = (args["recording_id"] ?? args["id"]) as? String, let id = UUID(uuidString: rawID) else {
                    throw Failure.params("Provide a valid recording_id.")
                }
                let doc = try store.load(id: id)
                payload = try recordingPayload(doc, tool: name, args: args, language: language)
            default: throw Failure.params("Unknown tool.")
            }
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
            return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]], "isError": false]
        } catch let error as Failure {
            throw error
        } catch {
            return ["content": [["type": "text", "text": "Could not read the requested recording data."]], "isError": true]
        }
    }

    private static func metadata(_ document: RecordingDocument) -> Object {
        let date = ISO8601DateFormatter()
        var result: Object = ["id": document.id.uuidString, "title": brief(document.title), "status": document.status.rawValue,
                              "createdAt": date.string(from: document.createdAt), "updatedAt": date.string(from: document.updatedAt),
                              "duration": document.duration, "isFavorite": document.isFavorite,
                              "tags": document.tags.prefix(16).map { brief($0, 96) }, "tagCount": document.tags.count]
        result["categoryID"] = document.categoryID?.uuidString
        result["pendingLocalFinalizationFrom"] = document.pendingLocalFinalizationFrom
        if let issue = document.localFinalizationIssue {
            result["localFinalizationIssue"] = ["kind": issue.kind.rawValue, "message": brief(issue.message, 384)]
        }
        return result
    }

    private func recordingPayload(_ doc: RecordingDocument, tool: String, args: Object, language: InterfaceLanguage) throws -> Object {
        switch tool {
        case "get_recording":
            var info = Self.metadata(doc)
            info["language"] = Self.brief(doc.language)
            info["modelID"] = Self.brief(doc.modelID)
            info["audioCount"] = doc.audioFiles.count
            info["segmentCount"] = doc.segments.count
            info["attachmentCount"] = doc.attachments.count
            info["notes"] = Self.brief(doc.notes, Self.textPageBytes)
            info["notesTruncated"] = doc.notes.utf8.count > Self.textPageBytes
            info["summaryURI"] = Self.uri(doc.id, "summary")
            info["transcriptURI"] = Self.uri(doc.id, "transcript")
            return info
        case "get_summary":
            let start = try Self.index(Self.cursor(args)[...])
            let part = try Self.chunk(doc.summary, offset: start, maximum: Self.textPageBytes)
            var page: Object = ["summary": part.text]
            page["nextCursor"] = part.next.map(String.init)
            return page
        case "get_audio":
            return try Self.page(doc.audioFiles, key: "audioFiles", args: args) { asset in
                let url = try store.audioURL(recordingID: doc.id, asset: asset)
                return ["id": asset.id.uuidString, "path": url.path, "relativePath": asset.relativePath,
                        "source": asset.source.rawValue, "duration": asset.duration, "mimeType": Self.mime(asset),
                        "uri": Self.uri(doc.id, "audio/\(asset.id)")]
            }
        default:
            return try transcriptPage(doc, args: args, language: language)
        }
    }

    private func transcriptPage(_ doc: RecordingDocument, args: Object, language: InterfaceLanguage) throws -> Object {
        let view = args["view"] ?? "display"
        let segments: [TranscriptSegment]
        switch view as? String {
        case "display": segments = doc.displaySegments
        case "all": segments = doc.segments
        case let name? where TranscriptOrigin(rawValue: name) != nil:
            segments = doc.segments.filter { $0.origin.rawValue == name }
        default: throw Failure.params("Unknown transcript view.")
        }
        let labels = view as? String == "display" ? TranscriptSpeakerLabels(segments: segments) : nil
        let cursor = try Self.cursor(args).split(separator: ".", omittingEmptySubsequences: false)
        guard cursor.count == 1 || cursor.count == 2 else { throw Failure.params("Invalid transcript cursor.") }
        var index = try Self.index(cursor[0])
        var offset = cursor.count == 2 ? try Self.index(cursor[1]) : 0
        guard index < segments.count || (index == segments.count && offset == 0) else {
            throw Failure.params("Cursor is past the end of the transcript.")
        }
        let limit = try Self.limit(args)
        var budget = Self.textPageBytes
        var entries: [Object] = []
        while index < segments.count, entries.count < limit, budget >= 4 {
            let segment = segments[index]
            let chunk = try Self.chunk(segment.text, offset: offset, maximum: budget)
            var entry: Object = ["id": segment.id.uuidString, "start": segment.start, "end": segment.end,
                                 "text": chunk.text, "textByteOffset": offset, "origin": segment.origin.rawValue, "isFinal": segment.isFinal]
            entry["speakerID"] = segment.speakerID.map { Self.brief($0) }
            entry["speakerName"] = segment.speakerName.map { Self.brief($0) }
            entry["speakerNameIsUserEdited"] = segment.speakerNameIsUserEdited
            entry["displaySpeaker"] = labels?.name(for: segment, language: language).map { Self.brief($0) }
            entry["revisionID"] = segment.revisionID?.uuidString
            entry["parentSegmentID"] = segment.parentSegmentID?.uuidString
            entries.append(entry)
            budget -= chunk.text.utf8.count
            if let next = chunk.next { offset = next; break }
            index += 1
            offset = 0
        }
        var result: Object = ["segments": entries, "view": view, "segmentCount": segments.count,
                              "incomplete": doc.status == .recording || doc.pendingLocalFinalizationFrom != nil]
        result["pendingLocalFinalizationFrom"] = doc.pendingLocalFinalizationFrom
        if let issue = doc.localFinalizationIssue {
            result["localFinalizationIssue"] = ["kind": issue.kind.rawValue, "message": Self.brief(issue.message, 384)]
        }
        if !doc.transcriptionWarnings.isEmpty { result["warnings"] = doc.transcriptionWarnings.prefix(8).map { Self.brief($0, 384) } }
        if index < segments.count { result["nextCursor"] = "\(index).\(offset)" }
        return result
    }
}
