import Foundation

extension MCPRequestHandler {
    func listResources(_ params: Object, allowAudio: Bool = true) throws -> Object {
        let start = try Self.index(Self.cursor(params)[...])
        let limit = try Self.limit(params)
        let listing = try store.listWithWarnings()
        var position = 0
        var page: [Object] = []
        func response(next: Int? = nil) -> Object {
            var result: Object = ["resources": page]
            result["nextCursor"] = next.map(String.init)
            if !listing.warnings.isEmpty { result["_meta"] = Self.warningMetadata(listing.warnings) }
            return result
        }
        for doc in listing.documents {
            let count = 2 + (allowAudio ? doc.audioFiles.count : 0)
            if position + count <= start { position += count; continue }
            let title = Self.brief(doc.title)
            for slot in max(0, start - position)..<count {
                if page.count == limit { return response(next: start + page.count) }
                switch slot {
                case 0:
                    page.append(["uri": Self.uri(doc.id, "summary"), "name": "\(title) — Summary", "mimeType": "text/plain"])
                case 1:
                    page.append(["uri": Self.uri(doc.id, "transcript"), "name": "\(title) — Transcript", "mimeType": "text/plain"])
                default:
                    let asset = doc.audioFiles[slot - 2]
                    page.append(["uri": Self.uri(doc.id, "audio/\(asset.id)"), "name": "\(title) — \(Self.brief(asset.relativePath))",
                                 "mimeType": Self.mime(asset)])
                }
            }
            position += count
        }
        guard start <= position else { throw Failure.params("Cursor is past the end of the resource list.") }
        return response()
    }

    func readResource(_ params: Object, allowAudio: Bool = true, language: InterfaceLanguage) throws -> Object {
        let prefix = "sift://recordings/"
        guard let uri = params["uri"] as? String, uri.hasPrefix(prefix), uri.utf8.count <= 256 else {
            throw Failure.params("Expected a sift://recordings resource URI.")
        }
        let parts = uri.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, let id = Self.uuid(parts[0]) else {
            throw Failure.params("Invalid recording resource URI.")
        }
        let content: Object
        do {
            if parts.count == 3, parts[1] == "audio", let assetID = Self.uuid(parts[2]) {
                guard allowAudio else { throw Failure(code: -32003, message: "Original audio access is disabled in Sift Settings.") }
                let (bytes, asset) = try store.readAudio(recordingID: id, assetID: assetID, maximum: Self.maximumAudioBytes)
                content = ["uri": uri, "mimeType": Self.mime(asset), "blob": bytes.base64EncodedString()]
            } else {
                guard parts.count == 2, parts[1] == "summary" || parts[1] == "transcript" else {
                    throw Failure.params("Unknown recording resource kind.")
                }
                let doc = try store.load(id: id)
                let text: String
                if parts[1] == "summary" {
                    guard doc.summary.utf8.count <= Self.resourceTextBytes else { throw LibraryError.fileTooLarge }
                    text = doc.summary
                } else {
                    guard let transcript = doc.exportTranscript(maximumBytes: Self.resourceTextBytes, language: language) else { throw LibraryError.fileTooLarge }
                    text = transcript
                }
                content = ["uri": uri, "mimeType": "text/plain", "text": text]
            }
        } catch LibraryError.fileTooLarge {
            let hint: String
            switch parts[1] {
            case "audio": hint = "Audio exceeds 2 MiB. Use get_audio to obtain the original local path."
            case "summary": hint = "Summary exceeds 64 KiB. Use paginated get_summary."
            default: hint = "Transcript exceeds 64 KiB. Use paginated get_transcript."
            }
            throw Failure(code: -32000, message: hint)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.resource("Recording resource is unavailable.")
        }
        return ["contents": [content]]
    }

    private static func uuid(_ raw: Substring) -> UUID? {
        guard raw.utf8.count == 36 else { return nil }
        return UUID(uuidString: String(raw))
    }
}
