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
        let stage = openat(root, name, directoryFlags)
        guard stage >= 0 else { return }
        defer { close(stage) }
        var rootInfo = stat(), stageInfo = stat(), namedInfo = stat()
        guard fstat(root, &rootInfo) == 0, fstat(stage, &stageInfo) == 0, rootInfo.st_dev == stageInfo.st_dev else { return }
        // Darwin's physical traversal unlinks nested links and stops at mount boundaries.
        guard removefileat(stage, ".", nil, UInt32(REMOVEFILE_RECURSIVE | REMOVEFILE_KEEP_PARENT)) == 0,
              fstatat(root, name, &namedInfo, AT_SYMLINK_NOFOLLOW) == 0,
              namedInfo.st_dev == stageInfo.st_dev, namedInfo.st_ino == stageInfo.st_ino else { return }
        _ = unlinkat(root, name, AT_REMOVEDIR)
    }
}
