import Darwin
import Foundation

enum SummaryStaging {
    private static let prefix = ".sift-summary-"
    private static let suffix = ".download"
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    /// Each install opens its own file description so concurrent instances share ownership
    /// across processes. The kernel releases that ownership when a process exits.
    static func withStage<T>(in directory: URL, perform: (URL) async throws -> T) async throws -> T {
        let fd = open(directory.path, directoryFlags)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        while flock(fd, LOCK_SH) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        let name = prefix + UUID().uuidString + suffix
        defer { removeRegularStage(name, directory: fd) }
        return try await perform(directory.appendingPathComponent(name))
    }

    static func cleanAbandoned(in directory: URL) {
        let fd = open(directory.path, directoryFlags)
        guard fd >= 0 else { return }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, let stream = fdopendir(fd) else {
            close(fd)
            return
        }
        defer { closedir(stream) }
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            // Older .UUID.download files may belong to a running version that takes no lock.
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { continue }
            let candidate = String(name.dropFirst(prefix.count).dropLast(suffix.count))
            guard UUID(uuidString: candidate)?.uuidString == candidate else { continue }
            removeRegularStage(name, directory: fd)
        }
    }

    private static func removeRegularStage(_ name: String, directory fd: Int32) {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else { return }
        _ = unlinkat(fd, name, 0)
    }
}
