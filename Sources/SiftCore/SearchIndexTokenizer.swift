import CSQLite
import Foundation

/// Borrow FTS5's built-in tokenizer and never open the library or submit a passage to SQL.
final class SearchIndexTokenizer: @unchecked Sendable {
    static let shared = SearchIndexTokenizer()
    private let database: OpaquePointer
    private let functions: fts5_tokenizer
    private let tokenizer: OpaquePointer
    private let lock = NSLock()

    private init?() {
        var handle: OpaquePointer?
        guard sqlite3_open(":memory:", &handle) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            return nil
        }
        var statement: OpaquePointer?
        var api: UnsafeMutablePointer<fts5_api>?
        let foundAPI = withUnsafeMutablePointer(to: &api) { output in
            "fts5_api_ptr".withCString { type in
                defer { sqlite3_finalize(statement) }
                return sqlite3_prepare_v2(handle, "SELECT fts5(?)", -1, &statement, nil) == SQLITE_OK
                    && sqlite3_bind_pointer(statement, 1, output, type, nil) == SQLITE_OK
                    && sqlite3_step(statement) == SQLITE_ROW
            }
        }
        var context: UnsafeMutableRawPointer?
        var functions = fts5_tokenizer()
        guard foundAPI, let api, api.pointee.xFindTokenizer(api, "unicode61", &context, &functions) == SQLITE_OK else {
            sqlite3_close(handle)
            return nil
        }
        var tokenizer: OpaquePointer?
        let status = "remove_diacritics".withCString { option in
            "2".withCString { value in
                var arguments: [UnsafePointer<CChar>?] = [option, value]
                return functions.xCreate(context, &arguments, 2, &tokenizer)
            }
        }
        guard status == SQLITE_OK, let tokenizer else {
            sqlite3_close(handle)
            return nil
        }
        database = handle
        self.functions = functions
        self.tokenizer = tokenizer
    }

    deinit {
        functions.xDelete(tokenizer)
        sqlite3_close(database)
    }

    func words(_ text: String) -> [String]? {
        guard let length = Int32(exactly: text.utf8.count) else { return nil }
        var words: [String] = []
        let status = withUnsafeMutablePointer(to: &words) { output in
            lock.withLock {
                text.withCString { bytes in
                    functions.xTokenize(tokenizer, output, FTS5_TOKENIZE_DOCUMENT, bytes, length) { context, _, token, count, _, _ in
                        guard let context, let token else { return SQLITE_ERROR }
                        let bytes = UnsafeRawBufferPointer(start: token, count: Int(count))
                        context.assumingMemoryBound(to: [String].self).pointee.append(String(decoding: bytes, as: UTF8.self))
                        return SQLITE_OK
                    }
                }
            }
        }
        return status == SQLITE_OK ? words : nil
    }
}
