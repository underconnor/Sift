import Foundation

public final class LibraryStore: Sendable {
    public let rootURL: URL
    private static let manifest = "recording.json"
    private static let metadataLimit = 128 * 1024 * 1024

    /// Opening a library for browsing never creates or updates files.
    public init(rootURL: URL? = nil) throws {
        let target: URL
        if let rootURL {
            target = rootURL
        } else {
            target = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: false).appendingPathComponent("Sift")
        }
        guard target.isFileURL, !target.path.contains("\0"), !target.lastPathComponent.isEmpty,
              target.lastPathComponent != "/", target.lastPathComponent != ".", target.lastPathComponent != ".."
        else { throw LibraryError.unsafePath }
        // Canonicalize the trusted parent (e.g. macOS /var -> /private/var), never the library entry itself.
        self.rootURL = target.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(target.lastPathComponent, isDirectory: true)
        _ = try existingRoot()
    }

    private func existingRoot() throws -> LibraryDirectory? {
        do { return try LibraryDirectory.openRoot(rootURL, create: false) }
        catch let error as POSIXError where error.code == .ENOENT { return nil }
    }

    public func list() throws -> [RecordingDocument] {
        try listWithWarnings().documents
    }

    /// A damaged manifest stays on disk for recovery while healthy recordings remain visible.
    public func listWithWarnings() throws -> (documents: [RecordingDocument], warnings: [String]) {
        guard let root = try existingRoot() else { return ([], []) }
        return try root.withLock(exclusive: false) {
            guard try root.info("recordings") != nil else { return ([], []) }
            let recordings = try root.child("recordings")
            var documents: [RecordingDocument] = []
            var warnings: [String] = []
            for name in try recordings.names() {
                guard let id = UUID(uuidString: name) else { continue }
                do {
                    let directory = try recordings.child(name)
                    guard try directory.info(Self.manifest) != nil else { continue } // capture in progress
                    documents.append(try readDocument(id, in: directory))
                } catch {
                    warnings.append("Could not read recording \(id.uuidString): \(error.localizedDescription)")
                }
            }
            documents.sort {
                if $0.createdAt == $1.createdAt { return $0.id.uuidString < $1.id.uuidString }
                return $0.createdAt > $1.createdAt
            }
            return (documents, warnings.sorted())
        }
    }

    public func load(id: UUID) throws -> RecordingDocument {
        guard let root = try existingRoot() else { throw LibraryError.missingRecording }
        return try root.withLock(exclusive: false) {
            try readDocument(id, in: recording(id, root: root))
        }
    }

    public func save(_ document: RecordingDocument) throws {
        let root = try LibraryDirectory.openRoot(rootURL, create: true)
        try root.withLock(exclusive: true) {
            try write(document, in: recording(document.id, root: root, create: true))
        }
    }

    /// Atomically edits the latest persisted snapshot. The closure must not reenter the store.
    @discardableResult
    public func update(id: UUID, _ change: (inout RecordingDocument) throws -> Void) throws -> RecordingDocument {
        guard let root = try existingRoot() else { throw LibraryError.missingRecording }
        return try root.withLock(exclusive: true) {
            let directory = try recording(id, root: root)
            var document = try readDocument(id, in: directory)
            try change(&document)
            guard document.id == id else { throw LibraryError.invalidDocument }
            document.updatedAt = Date()
            try write(document, in: directory)
            return document
        }
    }

    public func delete(id: UUID) throws {
        guard let root = try existingRoot() else { throw LibraryError.missingRecording }
        try root.withLock(exclusive: true) {
            try root.child("recordings").deleteRecording(id.uuidString)
        }
    }

    public func directory(for id: UUID) throws -> URL {
        let root = try LibraryDirectory.openRoot(rootURL, create: true)
        return try root.withLock(exclusive: true) {
            _ = try recording(id, root: root, create: true)
            return directoryURL(id)
        }
    }

    public func audioURL(recordingID: UUID, asset: AudioAsset) throws -> URL {
        try assetURL(recordingID: recordingID, relativePath: asset.relativePath)
    }

    public func attachmentURL(recordingID: UUID, attachment: ReferenceAttachment) throws -> URL {
        try assetURL(recordingID: recordingID, relativePath: attachment.relativePath)
    }

    /// Discovers unfinished capture outputs without promoting them to playable assets.
    /// The app can inspect format and duration before registering a candidate.
    public func captureRecoveryCandidates(id: UUID) throws -> [AudioAsset] {
        guard let root = try existingRoot() else { throw LibraryError.missingRecording }
        return try root.withLock(exclusive: false) {
            let directory = try recording(id, root: root)
            let registered = Set(try readDocument(id, in: directory).audioFiles.map(\.relativePath))
            var candidates: [AudioAsset] = []
            for name in try directory.names().sorted() where !registered.contains(name) {
                let filename = name as NSString
                let stem = filename.deletingPathExtension.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                guard let first = stem.first, let source = AudioSource(rawValue: String(first)), source != .imported,
                      (source == .mixed ? ["m4a"] : ["caf", "wav"]).contains(filename.pathExtension),
                      stem.count == 1 || (stem[1].utf8.count == 36 && UUID(uuidString: String(stem[1])) != nil),
                      try directory.isNonemptyFile(name) else { continue }
                candidates.append(AudioAsset(relativePath: name, source: source))
            }
            return candidates
        }
    }

    private func assetURL(recordingID: UUID, relativePath: String) throws -> URL {
        let components = try Self.components(relativePath)
        guard let root = try existingRoot() else { throw LibraryError.missingRecording }
        return try root.withLock(exclusive: false) {
            try recording(recordingID, root: root).checkAsset(components)
            return directoryURL(recordingID).appendingPathComponent(relativePath)
        }
    }

    /// Re-resolve the asset ID against the manifest and open its file through no-follow descriptors.
    /// MCP calls this only for an explicitly requested audio resource.
    func readAudio(recordingID: UUID, assetID: UUID, maximum: Int) throws -> (Data, AudioAsset) {
        guard let root = try existingRoot() else { throw LibraryError.missingRecording }
        return try root.withLock(exclusive: false) {
            var directory = try recording(recordingID, root: root)
            let document = try readDocument(recordingID, in: directory)
            guard let asset = document.audioFiles.first(where: { $0.id == assetID }) else {
                throw LibraryError.invalidDocument
            }
            let parts = try Self.components(asset.relativePath)
            for part in parts.dropLast() { directory = try directory.child(part) }
            return (try directory.read(parts[parts.count - 1], maximum: maximum), asset)
        }
    }

    public func categories() throws -> [RecordingCategory] {
        guard let root = try existingRoot() else { return [] }
        return try root.withLock(exclusive: false) { try readCategories(in: root) }
    }

    public struct CategoriesChanged: LocalizedError {
        public var errorDescription: String? { "The categories have changed. Reload the library and try again." }
    }

    /// Verify the existing file, and optionally the caller's snapshot, before replacing it.
    public func saveCategories(_ categories: [RecordingCategory], expectedCurrent: [RecordingCategory]? = nil) throws {
        let payload = try Self.encode(Self.orderedCategories(categories))
        let expected = try expectedCurrent.map(Self.orderedCategories)
        let root = try LibraryDirectory.openRoot(rootURL, create: true)
        try root.withLock(exclusive: true) {
            let previous = try readCategories(in: root)
            if let expected, expected != previous { throw CategoriesChanged() }
            try root.replace("categories.json", with: payload)
        }
    }

    private func readCategories(in root: LibraryDirectory) throws -> [RecordingCategory] {
        guard try root.info("categories.json") != nil else { return [] }
        let data = try root.read("categories.json", maximum: Self.metadataLimit)
        return try Self.orderedCategories(Self.decoder().decode([RecordingCategory].self, from: data))
    }

    private static func orderedCategories(_ categories: [RecordingCategory]) throws -> [RecordingCategory] {
        guard Set(categories.map(\.id)).count == categories.count else { throw LibraryError.invalidDocument }
        return CategoryTree(categories).ordered
    }

    public func search(_ query: String) throws -> [RecordingDocument] {
        try list().filter { $0.matches(query) }
    }

    /// Foundation's default Date representation is seconds since 2001-01-01 UTC, including fractions.
    public static func encoder() -> JSONEncoder { JSONEncoder() }
    public static func decoder() -> JSONDecoder { JSONDecoder() }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let data = try encoder().encode(value)
        guard data.count <= metadataLimit else { throw LibraryError.fileTooLarge }
        return data
    }

    private func write(_ document: RecordingDocument, in directory: LibraryDirectory) throws {
        try validate(document, id: document.id, checkingFilesIn: directory)
        try directory.replace(Self.manifest, with: Self.encode(document))
    }

    private func readDocument(_ id: UUID, in directory: LibraryDirectory) throws -> RecordingDocument {
        let document = try Self.decoder().decode(RecordingDocument.self, from: directory.read(Self.manifest, maximum: Self.metadataLimit))
        try validate(document, id: id)
        return document
    }

    private func validate(_ document: RecordingDocument, id: UUID, checkingFilesIn directory: LibraryDirectory? = nil) throws {
        guard document.id == id, Set(document.audioFiles.map(\.id)).count == document.audioFiles.count,
              Set(document.attachments.map(\.id)).count == document.attachments.count,
              Set(document.segments.map(\.id)).count == document.segments.count
        else { throw LibraryError.invalidDocument }
        for path in document.audioFiles.map(\.relativePath) + document.attachments.map(\.relativePath) {
            let components = try Self.components(path)
            try directory?.checkAsset(components)
        }
    }

    private func directoryURL(_ id: UUID) -> URL {
        rootURL.appendingPathComponent("recordings", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func recording(_ id: UUID, root: LibraryDirectory, create: Bool = false) throws -> LibraryDirectory {
        try root.child("recordings", create: create).child(id.uuidString, create: create)
    }

    private static func components(_ path: String) throws -> [String] {
        let pieces = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !pieces.isEmpty, path.utf8.count < Int(PATH_MAX), !path.contains("\\"), !path.contains("\0"),
              pieces.allSatisfy({ !$0.isEmpty && $0.utf8.count <= Int(NAME_MAX) && !$0.hasPrefix(".") && $0.lowercased() != manifest })
        else { throw LibraryError.unsafePath }
        return pieces
    }
}
