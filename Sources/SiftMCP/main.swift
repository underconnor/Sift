import Foundation
import SiftCore
import Darwin

signal(SIGPIPE, SIG_IGN)

// MCP stdio is newline-delimited UTF-8 JSON. stdout is protocol-only.
let arguments = CommandLine.arguments
if arguments.contains("--help") {
    print("Usage: sift-mcp [--library /absolute/path]\nDefault: ~/Library/Application Support/Sift. Read-only MCP over stdio.")
    exit(0)
}
do {
    var root = ProcessInfo.processInfo.environment["SIFT_LIBRARY_PATH"].map { URL(fileURLWithPath: $0) }
    if let index = arguments.firstIndex(of: "--library") {
        guard arguments.indices.contains(index + 1), arguments[index + 1].hasPrefix("/") else {
            FileHandle.standardError.write(Data("--library requires an absolute path\n".utf8))
            exit(2)
        }
        root = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }
    let handler = MCPRequestHandler(store: try LibraryStore(rootURL: root))
    let output = FileHandle.standardOutput
    var line = Data()
    var discardOversizedLine = false
    var buffer = [UInt8](repeating: 0, count: 8192)
    func respond(_ data: Data) throws {
        if let response = handler.handle(data) {
            try output.write(contentsOf: response)
            try output.write(contentsOf: Data([10]))
        }
    }
    while true {
        let count = Darwin.read(STDIN_FILENO, &buffer, buffer.count)
        if count == 0 { break }
        if count < 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        for byte in buffer.prefix(count) {
            if byte == 10 {
                if discardOversizedLine {
                    try output.write(contentsOf: Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"Request exceeds 1 MiB.\"}}\n".utf8))
                } else if !line.isEmpty { try respond(line) }
                line.removeAll(keepingCapacity: true)
                discardOversizedLine = false
            } else if !discardOversizedLine {
                if line.count >= MCPRequestHandler.maximumRequestBytes {
                    line.removeAll(keepingCapacity: true)
                    discardOversizedLine = true
                } else { line.append(byte) }
            }
        }
    }
    if !line.isEmpty, !discardOversizedLine { try respond(line) }
} catch {
    FileHandle.standardError.write(Data("Sift MCP could not open the library or process stdio.\n".utf8))
    exit(1)
}
