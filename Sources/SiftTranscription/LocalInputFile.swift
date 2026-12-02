import Darwin
import Foundation

/// Keep the validated descriptor alive while the consumer reads it.
struct LocalInputFile {
    let handle: FileHandle
    let size: off_t

    static func accepts(_ url: URL) -> Bool {
        let host = url.host ?? ""
        return url.isFileURL && (host.isEmpty || host.lowercased() == "localhost")
            && !url.path(percentEncoded: false).utf8.contains(0)
    }

    init?(url: URL) {
        guard Self.accepts(url) else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            return nil
        }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        size = info.st_size
    }
}
