import Darwin
import Foundation

struct LocalModelStaging {
    private static let prefix = ".sift-asr-partial-"
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    private let root: Int32
    private let name: String
    let url: URL

    init(in directory: URL) throws {
        let fd = open(directory.path, Self.directoryFlags)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            while flock(fd, LOCK_SH) != 0 {
                if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            name = Self.prefix + UUID().uuidString
            guard mkdirat(fd, name, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            close(fd)
            throw error
        }
        root = fd
        url = directory.appendingPathComponent(name)
    }

    func finish() {
        Self.removeDirectory(name, in: root)
        close(root)
    }

    /// Every current installer holds a shared lock on this model root until publication or cleanup.
    /// Older .partial-UUID directories have no ownership lock and may belong to another Sift version.
    static func cleanAbandoned(in directory: URL) {
        let fd = open(directory.path, directoryFlags)
        guard fd >= 0 else { return }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, let entries = fdopendir(fd) else {
            close(fd)
            return
        }
        defer { closedir(entries) }
        while let entry = readdir(entries) {
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard name.hasPrefix(prefix) else { continue }
            let suffix = String(name.dropFirst(prefix.count))
            guard UUID(uuidString: suffix)?.uuidString == suffix else { continue }
            removeDirectory(name, in: fd)
        }
    }

    private static func removeDirectory(_ name: String, in root: Int32) {
        var rootInfo = stat(), expected = stat()
        guard fstat(root, &rootInfo) == 0, fstatat(root, name, &expected, AT_SYMLINK_NOFOLLOW) == 0,
              expected.st_mode & S_IFMT == S_IFDIR, expected.st_dev == rootInfo.st_dev else { return }
        name.withCString { removeDirectory($0, in: root, expected: expected) }
    }

    private static func removeDirectory(_ name: UnsafePointer<CChar>, in parent: Int32, expected: stat) {
        let fd = openat(parent, name, directoryFlags)
        guard fd >= 0 else { return }
        var opened = stat()
        guard fstat(fd, &opened) == 0, opened.st_dev == expected.st_dev, opened.st_ino == expected.st_ino,
              let entries = fdopendir(fd) else {
            close(fd)
            return
        }
        defer { closedir(entries) }
        while let entry = readdir(entries) {
            withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                // Keep the original filename bytes, including names that cannot be decoded as UTF-8.
                guard let child = bytes.bindMemory(to: CChar.self).baseAddress,
                      strcmp(child, ".") != 0, strcmp(child, "..") != 0 else { return }
                var info = stat()
                guard fstatat(fd, child, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == opened.st_dev else { return }
                if info.st_mode & S_IFMT == S_IFDIR { removeDirectory(child, in: fd, expected: info) }
                else { _ = unlinkat(fd, child, 0) }
            }
        }
        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == opened.st_dev, current.st_ino == opened.st_ino else { return }
        // A skipped mount, unreadable entry or concurrent addition leaves the directory for a later attempt.
        _ = unlinkat(parent, name, AT_REMOVEDIR)
    }
}
