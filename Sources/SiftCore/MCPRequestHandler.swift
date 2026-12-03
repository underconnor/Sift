import Foundation
import CoreFoundation

/// Handles JSON-RPC messages independently of a transport. No method changes the library.
public struct MCPRequestHandler: Sendable {
    public static let maximumAudioBytes = 2 * 1024 * 1024
    public static let maximumRequestBytes = 1024 * 1024
    static let textPageBytes = 16 * 1024
    static let resourceTextBytes = 64 * 1024
    static let maximumPageSize = 50

    typealias Object = [String: Any]
    let store: LibraryStore

    public init(store: LibraryStore) { self.store = store }

    struct Failure: Error {
        let code: Int
        let message: String
        static func params(_ message: String) -> Self { .init(code: -32602, message: message) }
        static func resource(_ message: String) -> Self { .init(code: -32002, message: message) }
    }

    public func handle(_ message: Data) -> Data? {
        func encode(_ value: Any) -> Data? {
            try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
        }
        guard message.count <= Self.maximumRequestBytes else {
            return encode(errorReply(nil, code: -32600, message: "Request exceeds 1 MiB."))
        }
        guard let json = try? JSONSerialization.jsonObject(with: message, options: [.fragmentsAllowed]) else {
            return encode(errorReply(nil, code: -32700, message: "Invalid JSON."))
        }
        if let batch = json as? [Any] {
            guard !batch.isEmpty, batch.count <= 32 else {
                return encode(errorReply(nil, code: -32600, message: "Batch must contain 1–32 messages."))
            }
            var responses: [Data] = []
            var size = 0
            for item in batch {
                if (item as? Object)?["method"] as? String == "initialize" {
                    responses.append(encode(errorReply((item as? Object)?["id"], code: -32600, message: "Initialize in a separate request."))!)
                    continue
                }
                guard let reply = dispatch(item), var bytes = encode(reply) else { continue }
                if size + bytes.count > 4 * 1024 * 1024 {
                    bytes = encode(errorReply(reply["id"], code: -32000, message: "Batch output limit reached. Retry this request separately."))!
                }
                responses.append(bytes)
                size += bytes.count
            }
            guard !responses.isEmpty else { return nil }
            var output = Data([0x5b])
            for (index, bytes) in responses.enumerated() {
                if index > 0 { output.append(0x2c) }
                output.append(bytes)
            }
            output.append(0x5d)
            return output
        }
        return dispatch(json).flatMap(encode)
    }

    private func dispatch(_ value: Any) -> Object? {
        guard let request = value as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else {
            return errorReply(nil, code: -32600, message: "Invalid JSON-RPC request.")
        }
        guard let id = request["id"] else { return nil }
        let numeric = id as? NSNumber
        guard id is String || (numeric != nil && CFGetTypeID(numeric!) != CFBooleanGetTypeID()) else {
            return errorReply(nil, code: -32600, message: "Invalid request ID.")
        }
        do {
            let params = try Self.object(request["params"])
            let result: Object
            switch method {
            case "initialize":
                guard let version = params["protocolVersion"] as? String else { throw Failure.params("Missing protocolVersion.") }
                result = ["protocolVersion": version == "2024-11-05" ? version : "2025-03-26",
                          "capabilities": ["tools": Object(), "resources": Object()],
                          "serverInfo": ["name": "sift-mcp", "version": "1.0"]]
            case "ping": result = [:]
            case "tools/list":
                let policy = try accessPreferences()
                result = ["tools": policy.mcpEnabled ? Self.toolDefinitions.filter { policy.mcpAllowAudio || $0["name"] as? String != "get_audio" } : []]
            case "tools/call":
                let policy = try requireAccess()
                if !policy.mcpAllowAudio, params["name"] as? String == "get_audio" {
                    throw Failure(code: -32003, message: "Original audio access is disabled in Sift Settings.")
                }
                result = try callTool(params, language: policy.interfaceLanguage)
            case "resources/list":
                let policy = try accessPreferences()
                result = policy.mcpEnabled ? try listResources(params, allowAudio: policy.mcpAllowAudio) : ["resources": []]
            case "resources/read":
                let policy = try requireAccess()
                result = try readResource(params, allowAudio: policy.mcpAllowAudio, language: policy.interfaceLanguage)
            default: throw Failure(code: -32601, message: "Unknown method.")
            }
            return ["jsonrpc": "2.0", "id": id, "result": result]
        } catch let error as Failure {
            return errorReply(id, code: error.code, message: error.message)
        } catch {
            return errorReply(id, code: -32000, message: "Could not read the recording library.")
        }
    }

    private func accessPreferences() throws -> SiftPreferences {
        let result = try SiftPreferencesRepository(rootURL: store.rootURL).loadWithStatus()
        if result.status == .missing {
            throw Failure(code: -32003, message: "MCP access requires saved permission. Enable it in Sift Settings.")
        }
        guard result.status == .saved else {
            throw Failure(code: -32003, message: "MCP access settings could not be verified. Open Sift Settings to repair them.")
        }
        return result.preferences
    }

    private func requireAccess() throws -> SiftPreferences {
        let preferences = try accessPreferences()
        guard preferences.mcpEnabled else { throw Failure(code: -32003, message: "MCP access is disabled in Sift Settings.") }
        return preferences
    }

    private func errorReply(_ id: Any?, code: Int, message: String) -> Object {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }

    static func object(_ value: Any?) throws -> Object {
        guard let value else { return [:] }
        guard let result = value as? Object else { throw Failure.params("Expected an object.") }
        return result
    }

    static func index(_ value: Substring) throws -> Int {
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(value) else {
            throw Failure.params("Invalid page cursor.")
        }
        return n
    }

    static func cursor(_ arguments: Object) throws -> String {
        guard let cursor = arguments["cursor"] else { return "0" }
        guard let cursor = cursor as? String, cursor.utf8.count <= 64 else { throw Failure.params("Invalid page cursor.") }
        return cursor
    }

    static func limit(_ arguments: Object) throws -> Int {
        guard let value = arguments["limit"] else { return 20 }
        guard let limit = value as? Int, let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              (1...maximumPageSize).contains(limit) else { throw Failure.params("limit must be an integer from 1 to 50.") }
        return limit
    }

    static func page<T>(_ items: [T], key: String, args: Object, transform: (T) throws -> Object) throws -> Object {
        let start = try index(cursor(args)[...])
        let length = try limit(args)
        guard start <= items.count else { throw Failure.params("Cursor is past the end of the collection.") }
        let end = start + min(length, items.count - start)
        var result: Object = [key: try items[start..<end].map(transform)]
        if end < items.count { result["nextCursor"] = String(end) }
        return result
    }

    /// UTF-8 byte cursors keep consecutive pages lossless even for a single very long segment.
    static func chunk(_ text: String, offset: Int, maximum: Int) throws -> (text: String, next: Int?) {
        let bytes = text.utf8
        guard offset >= 0, offset <= bytes.count else { throw Failure.params("Invalid text cursor.") }
        let start = bytes.index(bytes.startIndex, offsetBy: offset)
        guard start == bytes.endIndex || bytes[start] & 0xc0 != 0x80 else { throw Failure.params("Invalid text cursor.") }
        var count = min(maximum, bytes.distance(from: start, to: bytes.endIndex))
        var end = bytes.index(start, offsetBy: count)
        while end < bytes.endIndex, bytes[end] & 0xc0 == 0x80 {
            bytes.formIndex(before: &end)
            count -= 1
        }
        return (String(decoding: bytes[start..<end], as: UTF8.self), end == bytes.endIndex ? nil : offset + count)
    }

    static func brief(_ text: String, _ maximum: Int = 256) -> String {
        (try? chunk(text, offset: 0, maximum: maximum).text) ?? ""
    }

    static func warningMetadata(_ warnings: [String]) -> Object {
        guard !warnings.isEmpty else { return [:] }
        return ["omittedRecordingCount": warnings.count, "warnings": warnings.prefix(3).map { brief($0, 384) }]
    }

    static func uri(_ id: UUID, _ kind: String) -> String { "sift://recordings/\(id.uuidString)/\(kind)" }

    static func mime(_ asset: AudioAsset) -> String {
        switch (asset.relativePath as NSString).pathExtension.lowercased() {
        case "wav", "wave": return "audio/wav"
        case "m4a", "mp4": return "audio/mp4"
        case "caf": return "audio/x-caf"
        case "aif", "aiff": return "audio/aiff"
        case "mp3": return "audio/mpeg"
        case "aac": return "audio/aac"
        case "flac": return "audio/flac"
        case "ogg", "opus": return "audio/ogg"
        default: return "application/octet-stream"
        }
    }
}
