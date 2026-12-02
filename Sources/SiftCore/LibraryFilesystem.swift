import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum LibraryError: Error, LocalizedError {
    case unsafePath, invalidDocument, missingSegment, fileTooLarge, missingRecording

    public var errorDescription: String? {
        switch self {
        case .unsafePath: return "The recording contains an unsafe file path."
        case .invalidDocument: return "The recording metadata is inconsistent."
        case .missingSegment: return "The transcript segment no longer exists."
        case .fileTooLarge: return "The file exceeds the size limit for this operation."
        case .missingRecording: return "The requested recording does not exist."
        }
    }
}

/// All operations below an opened directory use descriptors. A misdirected or
/// concurrently replaced symlink is never followed while opening a stored file.
final class LibraryDirectory {
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    static func openRoot(_ url: URL, create: Bool) throws -> LibraryDirectory {
        if create {
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            if mkdir(url.path, 0o700) != 0, errno != EEXIST { throw systemError() }
        }
        return try opened(open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
    }

    func withLock<T>(exclusive: Bool, _ action: () throws -> T) throws -> T {
        while flock(fd, exclusive ? LOCK_EX : LOCK_SH) != 0 {
            if errno != EINTR { throw Self.systemError() }
        }
        defer { _ = flock(fd, LOCK_UN) }
        return try action()
    }

    func child(_ name: String, create: Bool = false) throws -> LibraryDirectory {
        if create, mkdirat(fd, name, 0o700) != 0, errno != EEXIST { throw Self.systemError() }
        return try Self.opened(openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC))
    }

    func names() throws -> [String] {
        let descriptor = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.systemError() }
        guard let stream = fdopendir(descriptor) else {
            let error = Self.systemError()
            close(descriptor)
            throw error
        }
        defer { closedir(stream) }
        var result: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw Self.systemError() }
                break
            }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if name != "." && name != ".." { result.append(name) }
        }
        return result
    }

    func info(_ name: String) throws -> stat? {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
        if errno == ENOENT { return nil }
        throw Self.systemError()
    }

    private static func regular(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFREG && info.st_nlink == 1
    }

    func isNonemptyFile(_ name: String) throws -> Bool {
        guard let info = try info(name) else { return false }
        return Self.regular(info) && info.st_size > 0
    }

    /// Missing components are allowed for capture destinations. Existing components must be safe.
    func checkAsset(_ pieces: [String]) throws {
        var parent = self
        for part in pieces.dropLast() {
            guard try parent.info(part) != nil else { return }
            parent = try parent.child(part)
        }
        if let name = pieces.last, let info = try parent.info(name), !Self.regular(info) {
            throw LibraryError.unsafePath
        }
    }

    func read(_ name: String, maximum: Int) throws -> Data {
        let descriptor = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.systemError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Self.systemError() }
        guard Self.regular(info) else { throw LibraryError.unsafePath }
        guard info.st_size <= maximum else { throw LibraryError.fileTooLarge }
        var data = Data()
        while let next = try handle.read(upToCount: min(65536, maximum - data.count + 1)), !next.isEmpty {
            data.append(next)
            if data.count > maximum { throw LibraryError.fileTooLarge }
        }
        return data
    }

    func replace(_ name: String, with data: Data) throws {
        if let existing = try info(name), !Self.regular(existing) { throw LibraryError.unsafePath }
        let temporary = ".write-\(UUID())"
        let descriptor = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.systemError() }
        defer { _ = unlinkat(fd, temporary, 0) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard renameat(fd, temporary, fd, name) == 0 else { throw Self.systemError() }
    }

    /// Hide the complete recording atomically before purging files. Retry continues
    /// cleanup if a permission failure or process exit interrupted the purge.
    func deleteRecording(_ name: String) throws {
        let pending = ".deleting-\(name)"
        let wasPending = try info(pending) != nil
        if wasPending { try removeDirectory(pending) }
        guard try info(name) != nil else {
            if wasPending { return }
            throw LibraryError.missingRecording
        }
        _ = try child(name)
        guard renameat(fd, name, fd, pending) == 0 else { throw Self.systemError() }
        try removeDirectory(pending)
    }

    private func removeDirectory(_ name: String) throws {
        let directory = try child(name)
        for item in try directory.names() {
            guard let info = try directory.info(item) else { continue }
            if (info.st_mode & S_IFMT) == S_IFDIR {
                try directory.removeDirectory(item)
            } else if unlinkat(directory.fd, item, 0) != 0 {
                throw Self.systemError()
            }
        }
        guard unlinkat(fd, name, AT_REMOVEDIR) == 0 else { throw Self.systemError() }
    }

    private static func opened(_ fd: Int32) throws -> LibraryDirectory {
        guard fd >= 0 else { throw systemError() }
        return LibraryDirectory(fd: fd)
    }

    static func systemError() -> Error {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
