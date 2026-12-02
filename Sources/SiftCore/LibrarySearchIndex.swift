import CSQLite
import Foundation

public struct SearchIndexHit: Identifiable, Equatable, Sendable {
    public var id: UUID { recordingID }
    public let recordingID: UUID
    public let title: String
    public let snippet: String
    public let matchField: String
    public let time: Double?

    public init(recordingID: UUID, title: String, snippet: String, matchField: String, time: Double? = nil) {
        self.recordingID = recordingID
        self.title = title
        self.snippet = snippet
        self.matchField = matchField
        self.time = time
    }
}

public struct SearchIndexStatistics: Equatable, Sendable {
    public let docCount: Int
    public let byteCount: Int64
    public let builtAt: Date?
    public let isReady: Bool

    public init(docCount: Int, byteCount: Int64, builtAt: Date?, isReady: Bool) {
        self.docCount = docCount
        self.byteCount = byteCount
        self.builtAt = builtAt
        self.isReady = isReady
    }
}

/// A derived index beneath the library root. Reads and incremental writes never create an index.
public actor LibrarySearchIndex {
    private let rootURL: URL
    private static let applicationID: Int64 = 0x53465449 // SFTI
    private static let schemaVersion: Int64 = 3
    private static let supportsFTSSecureDelete = sqlite3_libversion_number() >= 3_042_000
    private static let rebuildFTS = "INSERT INTO passages(passages) VALUES('rebuild')"

    public init(rootURL: URL) {
        self.rootURL = rootURL.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(rootURL.lastPathComponent, isDirectory: true)
    }

    public func rebuild(documents: [RecordingDocument], progress: @Sendable (Int, Int) -> Void = { _, _ in }) async throws {
        try Task.checkCancellation()
        _ = try SearchIndexDirectory.use(rootURL: rootURL, create: true, writing: true) { directory in
            let existed = try directory.bytes(of: SearchIndexDirectory.filename) != nil
            do {
                guard let db = try directory.connect(create: true) else { throw SearchIndexError.incompatible }
                let ready = try Self.isReady(db)
                if ready { try Self.prepareForUpdates(db) } else { try db.requireDeleteJournal() }
                try db.transaction {
                    if ready { try db.execute("DELETE FROM passages; DELETE FROM fields; DELETE FROM docs; DELETE FROM metadata;") }
                    else { try db.execute(Self.schema); try Self.enableFTSSecureDelete(db) }
                    let writer = try SearchIndexWriter(db)
                    progress(0, documents.count)
                    for (index, document) in documents.enumerated() {
                        try Task.checkCancellation()
                        try writer.insert(document)
                        progress(index + 1, documents.count)
                    }
                    let metadata = try SearchStatement(db, "INSERT INTO metadata(built) VALUES (?)")
                    sqlite3_bind_double(metadata.handle, 1, Date().timeIntervalSince1970)
                    try metadata.run()
                    if ready { try Self.finishDeletions(db) }
                    try db.execute("PRAGMA user_version=\(Self.schemaVersion)")
                    try Task.checkCancellation()
                }
            } catch {
                if !existed { try? directory.clear() }
                throw error
            }
        }
    }

    public func upsert(_ document: RecordingDocument) throws {
        _ = try SearchIndexDirectory.use(rootURL: rootURL, create: false, writing: true) { directory in
            guard let db = try directory.connect(), try Self.isReady(db) else { return }
            try Self.prepareForUpdates(db)
            try db.transaction {
                let version = try SearchStatement(db, "SELECT updated FROM docs WHERE id=?")
                try version.text(document.id.uuidString, at: 1)
                if try version.next(), sqlite3_column_double(version.handle, 0) > document.updatedAt.timeIntervalSince1970 { return }
                let removed = try Self.delete(document.id, from: db)
                try SearchIndexWriter(db).insert(document)
                if removed { try Self.finishDeletions(db) }
            }
        }
    }

    public func remove(id: UUID) throws {
        _ = try SearchIndexDirectory.use(rootURL: rootURL, create: false, writing: true) { directory in
            guard let db = try directory.connect(), try Self.isReady(db) else { return }
            try Self.prepareForUpdates(db)
            try db.transaction {
                if try Self.delete(id, from: db) { try Self.finishDeletions(db) }
            }
        }
    }

    /// Compare the authoritative startup snapshot with stored modification dates. A complete
    /// rebuild is unnecessary when only a few recordings changed while the app was closed.
    @discardableResult
    public func synchronize(documents: [RecordingDocument]) throws -> Bool {
        try SearchIndexDirectory.use(rootURL: rootURL, create: false, writing: true) { directory in
            guard let db = try directory.connect(), try Self.isReady(db) else { return false }
            try Self.prepareForUpdates(db)
            let refreshAllFields = try db.scalar("PRAGMA user_version") < Self.schemaVersion
            let versions = try SearchStatement(db, "SELECT id, updated FROM docs")
            var remaining: [UUID: Double] = [:]
            while try versions.next() {
                guard let id = UUID(uuidString: versions.string(0)) else { throw SearchIndexError.incompatible }
                remaining[id] = sqlite3_column_double(versions.handle, 1)
            }
            var changed: [RecordingDocument] = []
            var seen = Set<UUID>()
            for doc in documents {
                try Task.checkCancellation()
                guard seen.insert(doc.id).inserted else { throw LibraryError.invalidDocument }
                let priorDate = remaining.removeValue(forKey: doc.id)
                if refreshAllFields || priorDate != doc.updatedAt.timeIntervalSince1970 { changed.append(doc) }
            }
            guard refreshAllFields || !changed.isEmpty || !remaining.isEmpty else { return false }
            try db.transaction {
                let writer = try SearchIndexWriter(db)
                var removed = false
                for id in remaining.keys {
                    try Task.checkCancellation()
                    if try Self.delete(id, from: db) { removed = true }
                }
                for doc in changed {
                    if try Self.delete(doc.id, from: db) { removed = true }
                    try writer.insert(doc)
                }
                if removed { try Self.finishDeletions(db) }
                if refreshAllFields { try db.execute("PRAGMA user_version=\(Self.schemaVersion)") }
                try Task.checkCancellation()
            }
            return true
        } ?? false
    }

    /// Literal query terms must match the same field or transcript segment. A title match ranks first.
    public func search(_ query: String, limit: Int = 30) throws -> [SearchIndexHit] {
        guard limit > 0, let terms = SearchIndexText.query(query) else { return [] }
        try Task.checkCancellation()
        return try SearchIndexDirectory.use(rootURL: rootURL, create: false, writing: false) { directory in
            guard let db = try directory.connect(), try Self.isReady(db) else { return [] }
            let statement = try SearchStatement(db, Self.lookup)
            try statement.text(terms.expression, at: 1)
            sqlite3_bind_int(statement.handle, 2, Int32(min(limit, 100)))
            var hits: [SearchIndexHit] = []
            while try statement.next() {
                try Task.checkCancellation()
                guard let id = UUID(uuidString: statement.string(0)) else { throw SearchIndexError.incompatible }
                let time = sqlite3_column_type(statement.handle, 4) == SQLITE_NULL ? nil : sqlite3_column_double(statement.handle, 4)
                hits.append(SearchIndexHit(recordingID: id, title: statement.string(1), snippet: SearchIndexText.snippet(statement.string(2), terms: terms.words),
                                           matchField: statement.string(3), time: time))
            }
            return hits
        } ?? []
    }

    /// Tests one in-memory field or segment with the same tokenizer and literal prefix rules as the index.
    public nonisolated static func matches(_ text: String, query: String) -> Bool {
        matcher(for: query)(text)
    }

    /// Prepare once when checking several draft or live passages for the same query.
    public nonisolated static func matcher(for query: String) -> @Sendable (String) -> Bool {
        guard let terms = SearchIndexText.query(query), let tokenizer = SearchIndexTokenizer.shared else { return { _ in false } }
        let phrases = terms.words.compactMap { tokenizer.words(SearchIndexText.tokens($0)) }
        guard phrases.count == terms.words.count, phrases.allSatisfy({ !$0.isEmpty }) else { return { _ in false } }
        return { text in
            guard let passage = tokenizer.words(SearchIndexText.tokens(text)) else { return false }
            return phrases.allSatisfy { phrase in
                guard let last = phrase.last, phrase.count <= passage.count else { return false }
                return (0...(passage.count - phrase.count)).contains { start in
                    let prefixEnd = start + phrase.count - 1
                    return passage[prefixEnd].hasPrefix(last)
                        && passage[start..<prefixEnd].elementsEqual(phrase.dropLast())
                }
            }
        }
    }

    public func statistics() throws -> SearchIndexStatistics {
        let empty = SearchIndexStatistics(docCount: 0, byteCount: 0, builtAt: nil, isReady: false)
        return try SearchIndexDirectory.use(rootURL: rootURL, create: false, writing: false) { directory in
            guard let db = try directory.connect(), try Self.isReady(db) else { return empty }
            let metadata = try SearchStatement(db, "SELECT built, (SELECT count(*) FROM docs) FROM metadata")
            guard try metadata.next() else { throw SearchIndexError.incompatible }
            return SearchIndexStatistics(docCount: Int(sqlite3_column_int64(metadata.handle, 1)), byteCount: try directory.totalBytes(),
                                         builtAt: Date(timeIntervalSince1970: sqlite3_column_double(metadata.handle, 0)), isReady: true)
        } ?? empty
    }

    public func clear() throws {
        _ = try SearchIndexDirectory.use(rootURL: rootURL, create: false, writing: true) { directory in try directory.clear() }
    }

    private static func isReady(_ db: SearchIndexDatabase) throws -> Bool {
        let app = try db.scalar("PRAGMA application_id")
        if app == 0, try db.scalar("SELECT count(*) FROM sqlite_master") == 0 { return false }
        guard app == applicationID, try (1...schemaVersion).contains(db.scalar("PRAGMA user_version")) else { throw SearchIndexError.incompatible }
        return true
    }

    private static func enableFTSSecureDelete(_ db: SearchIndexDatabase) throws {
        if supportsFTSSecureDelete,
           try db.scalar("SELECT count(*) FROM passages_config WHERE k='secure-delete' AND v=1") == 0 {
            try db.execute("INSERT INTO passages(passages,rank) VALUES('secure-delete',1)")
        }
    }

    private static func prepareForUpdates(_ db: SearchIndexDatabase) throws {
        try db.requireDeleteJournal()
        try enableFTSSecureDelete(db)
        if try db.scalar("PRAGMA user_version") == 1 {
            // The original schema could retain FTS tombstones and uncleared B-tree pages.
            // Mark it scrubbed only after both operations succeed. Version 2 still needs
            // synchronization with authoritative documents to index their preserved edits.
            try db.execute(rebuildFTS)
            try db.execute("VACUUM")
            try db.execute("PRAGMA user_version=2")
        }
    }

    private static func finishDeletions(_ db: SearchIndexDatabase) throws {
        // Older FTS5 engines have no per-row secure deletion. Purge their posting lists
        // once per destructive transaction while core secure_delete clears released pages.
        if !supportsFTSSecureDelete { try db.execute(rebuildFTS) }
    }

    private static func delete(_ id: UUID, from db: SearchIndexDatabase) throws -> Bool {
        for sql in ["DELETE FROM passages WHERE rowid IN (SELECT rowid FROM fields WHERE doc=?)", "DELETE FROM fields WHERE doc=?", "DELETE FROM docs WHERE id=?"] {
            let statement = try SearchStatement(db, sql)
            try statement.text(id.uuidString, at: 1)
            try statement.run()
        }
        return sqlite3_changes(db.handle) > 0
    }

    private static let schema = """
        PRAGMA application_id=\(applicationID);
        PRAGMA user_version=\(schemaVersion);
        CREATE TABLE docs(id TEXT PRIMARY KEY, title TEXT NOT NULL, updated REAL NOT NULL);
        CREATE TABLE fields(doc TEXT NOT NULL, kind TEXT NOT NULL, body TEXT NOT NULL, start REAL);
        CREATE INDEX fields_doc ON fields(doc);
        CREATE VIRTUAL TABLE passages USING fts5(tokens, tokenize='unicode61 remove_diacritics 2', prefix='2 3');
        CREATE TABLE metadata(built REAL NOT NULL);
        """

    private static let lookup = """
        WITH matches AS (
            SELECT f.rowid AS fieldID, f.doc, passages.rank AS score,
                   CASE f.kind WHEN 'title' THEN 0 ELSE 1 END AS priority
            FROM passages JOIN fields f ON f.rowid=passages.rowid WHERE passages MATCH ?
        ), ranked AS (
            SELECT *, row_number() OVER (PARTITION BY doc ORDER BY priority, score, fieldID) AS occurrence FROM matches
        )
        SELECT d.id, d.title, f.body, f.kind, f.start FROM ranked
        JOIN docs d ON d.id=ranked.doc JOIN fields f ON f.rowid=ranked.fieldID
        WHERE occurrence=1 ORDER BY ranked.priority, ranked.score, d.updated DESC, d.id LIMIT ?
        """
}

private final class SearchIndexWriter {
    private let db: SearchIndexDatabase
    private let document: SearchStatement
    private let field: SearchStatement
    private let passage: SearchStatement

    init(_ db: SearchIndexDatabase) throws {
        self.db = db
        document = try SearchStatement(db, "INSERT INTO docs(id,title,updated) VALUES(?,?,?)")
        field = try SearchStatement(db, "INSERT INTO fields(doc,kind,body,start) VALUES(?,?,?,?)")
        passage = try SearchStatement(db, "INSERT INTO passages(rowid,tokens) VALUES(?,?)")
    }

    func insert(_ value: RecordingDocument) throws {
        let id = value.id.uuidString
        try document.text(id, at: 1)
        try document.text(value.title, at: 2)
        sqlite3_bind_double(document.handle, 3, value.updatedAt.timeIntervalSince1970)
        try document.run()
        try insert(value.title, kind: "title", id: id)
        try insert(value.notes, kind: "notes", id: id)
        try insert(value.summary, kind: "summary", id: id)
        for tag in value.tags { try insert(tag, kind: "tags", id: id) }
        for segment in value.displaySegments { try insert(segment.text, kind: "transcript", id: id, start: segment.start) }
        if value.segments.contains(where: { $0.origin == .edited }) {
            for edit in value.unmatchedEdits { try insert(edit.text, kind: "transcript", id: id, start: edit.start) }
        }
    }

    private func insert(_ body: String, kind: String, id: String, start: Double? = nil) throws {
        guard !body.isEmpty else { return }
        try Task.checkCancellation()
        try field.text(id, at: 1)
        try field.text(kind, at: 2)
        try field.text(body, at: 3)
        if let start, start.isFinite { sqlite3_bind_double(field.handle, 4, start) }
        try field.run()
        sqlite3_bind_int64(passage.handle, 1, sqlite3_last_insert_rowid(db.handle))
        try passage.text(SearchIndexText.tokens(body), at: 2)
        try passage.run()
    }
}

private enum SearchIndexText {
    /// FTS5's Unicode tokenizer treats an entire Korean phrase without spaces as one word.
    /// Index Hangul syllables individually so a single syllable or an inflected interior phrase is findable.
    static func tokens(_ text: String) -> String {
        var result = ""
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if (0xAC00...0xD7A3).contains(scalar.value) {
                result.append(" "); result.unicodeScalars.append(scalar); result.append(" ")
            } else { result.unicodeScalars.append(scalar) }
        }
        return result
    }

    static func query(_ text: String) -> (expression: String, words: [String])? {
        guard text.utf8.count <= 2_048 else { return nil }
        let words = text.precomposedStringWithCanonicalMapping.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !words.isEmpty, words.count <= 32 else { return nil }
        let expression = words.map { "\"" + tokens($0).trimmingCharacters(in: .whitespaces) + "\"*" }.joined(separator: " AND ")
        return (expression, words)
    }

    static func snippet(_ body: String, terms: [String]) -> String {
        let anchor = terms.lazy.compactMap { body.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive])?.lowerBound }.first ?? body.startIndex
        let start = body.index(anchor, offsetBy: -36, limitedBy: body.startIndex) ?? body.startIndex
        let end = body.index(start, offsetBy: 160, limitedBy: body.endIndex) ?? body.endIndex
        let excerpt = body[start..<end].split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return (start == body.startIndex ? "" : "…") + excerpt + (end == body.endIndex ? "" : "…")
    }
}
