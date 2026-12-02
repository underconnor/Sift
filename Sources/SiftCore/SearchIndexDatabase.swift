import CSQLite
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum SearchIndexError: LocalizedError {
    case sqlite(Int32), incompatible

    var errorDescription: String? {
        switch self {
        case .sqlite(let code): return "검색 색인에 접근하지 못했습니다 (SQLite \(code))."
        case .incompatible: return "검색 색인 형식을 읽지 못했습니다. 색인을 지운 뒤 다시 생성하세요."
        }
    }
}

/// SQLite owns its journals. Keep its fixed filenames inside a private, no-follow directory,
/// and reject links before opening a connection or deleting a derived file.
struct SearchIndexDirectory {
    static let folder = "SearchIndex"
    static let filename = "library.sqlite3"
    private static let files = [filename, filename + "-journal", filename + "-wal", filename + "-shm"]
    let fd: Int32
    let url: URL

    static func use<T>(rootURL: URL, create: Bool, writing: Bool, _ operation: (Self) throws -> T) throws -> T? {
        let root: LibraryDirectory
        do {
            root = try LibraryDirectory.openRoot(rootURL, create: create)
            if create { _ = try root.child(folder, create: true) }
        } catch let error as POSIXError where error.code == .ENOENT && !create { return nil }
        let url = rootURL.appendingPathComponent(folder, isDirectory: true)
        let fd = open(url.path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT, !create { return nil }
            throw LibraryDirectory.systemError()
        }
        defer { close(fd) }
        while flock(fd, writing ? LOCK_EX : LOCK_SH) != 0 {
            if errno != EINTR { throw LibraryDirectory.systemError() }
        }
        var opened = stat()
        guard fstat(fd, &opened) == 0, let named = try root.info(folder),
              named.st_dev == opened.st_dev, named.st_ino == opened.st_ino else { throw LibraryError.unsafePath }
        // Foundation preserves the /var spelling for macOS temporary directories. SQLite's
        // NOFOLLOW also checks ancestors, so pass the physical path of the verified directory.
        guard let physical = realpath(url.path, nil) else { throw LibraryDirectory.systemError() }
        defer { free(physical) }
        var physicalInfo = stat()
        guard lstat(physical, &physicalInfo) == 0, physicalInfo.st_dev == opened.st_dev,
              physicalInfo.st_ino == opened.st_ino else { throw LibraryError.unsafePath }
        let location = Self(fd: fd, url: URL(fileURLWithPath: String(cString: physical), isDirectory: true))
        for file in files { _ = try location.bytes(of: file) }
        return try operation(location)
    }

    func bytes(of name: String) throws -> Int64? {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw LibraryDirectory.systemError()
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw LibraryError.unsafePath }
        return Int64(info.st_size)
    }

    func totalBytes() throws -> Int64 { try Self.files.reduce(0) { try $0 + (bytes(of: $1) ?? 0) } }

    func clear() throws {
        for file in Self.files {
            if unlinkat(fd, file, 0) != 0, errno != ENOENT { throw LibraryDirectory.systemError() }
        }
    }

    func connect(create: Bool = false) throws -> SearchIndexDatabase? {
        if try bytes(of: Self.filename) == nil {
            guard create else { return nil }
            try clear()
            let file = openat(fd, Self.filename, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard file >= 0 else { throw LibraryDirectory.systemError() }
            close(file)
        }
        return try SearchIndexDatabase(path: url.appendingPathComponent(Self.filename).path)
    }
}

final class SearchIndexDatabase {
    let handle: OpaquePointer

    init(path: String) throws {
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
        guard status == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw SearchIndexError.sqlite(status)
        }
        self.handle = handle
        sqlite3_busy_timeout(handle, 2_000)
        sqlite3_progress_handler(handle, 2_000, { _ in
            withUnsafeCurrentTask { $0?.isCancelled == true ? 1 : 0 }
        }, nil)
        try execute("PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA secure_delete=ON;")
    }

    deinit { sqlite3_close(handle) }

    func requireDeleteJournal() throws {
        let statement = try SearchStatement(self, "PRAGMA journal_mode=DELETE")
        guard try statement.next(), statement.string(0) == "delete" else { throw SearchIndexError.sqlite(SQLITE_BUSY) }
    }

    func execute(_ sql: String) throws {
        let status = sqlite3_exec(handle, sql, nil, nil, nil)
        if status == SQLITE_INTERRUPT, Task.isCancelled { throw CancellationError() }
        guard status == SQLITE_OK else { throw SearchIndexError.sqlite(status) }
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do { try body(); try execute("COMMIT") }
        catch { try? execute("ROLLBACK"); throw error }
    }

    func scalar(_ sql: String) throws -> Int64 {
        let query = try SearchStatement(self, sql)
        guard try query.next() else { throw SearchIndexError.incompatible }
        return sqlite3_column_int64(query.handle, 0)
    }
}

final class SearchStatement {
    let handle: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ db: SearchIndexDatabase, _ sql: String) throws {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(db.handle, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else { throw SearchIndexError.sqlite(status) }
        handle = statement
    }

    deinit { sqlite3_finalize(handle) }

    func text(_ value: String, at position: Int32) throws {
        let status = value.utf8CString.withUnsafeBufferPointer { bytes in
            sqlite3_bind_text64(handle, position, bytes.baseAddress, UInt64(bytes.count - 1), Self.transient, UInt8(SQLITE_UTF8))
        }
        guard status == SQLITE_OK else { throw SearchIndexError.sqlite(status) }
    }

    func next() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case SQLITE_INTERRUPT where Task.isCancelled: throw CancellationError()
        case let error: throw SearchIndexError.sqlite(error)
        }
    }

    func run() throws {
        _ = try next()
        sqlite3_reset(handle)
        sqlite3_clear_bindings(handle)
    }

    func string(_ index: Int32) -> String {
        guard let bytes = sqlite3_column_text(handle, index) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(handle, index))), as: UTF8.self)
    }
}
