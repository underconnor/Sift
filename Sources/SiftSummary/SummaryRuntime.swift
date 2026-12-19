import Darwin
import Foundation
import SiftCore

enum SummaryText {
    /// Prefer complete lines, then split oversized lines on scalar boundaries without dropping text.
    static func chunks(_ text: String, maximumBytes: Int) -> [String] {
        precondition(maximumBytes >= 4)
        var pieces: [String] = []
        var current = ""
        var used = 0
        var lastLineBreak: String.Index?
        for scalar in text.unicodeScalars {
            let width = scalar.utf8.count
            if used + width > maximumBytes {
                if let split = lastLineBreak {
                    pieces.append(String(current[..<split]))
                    current = String(current[split...])
                    used = current.utf8.count
                } else {
                    pieces.append(current)
                    current = ""
                    used = 0
                }
                lastLineBreak = nil
                if used + width > maximumBytes {
                    pieces.append(current)
                    current = ""
                    used = 0
                }
            }
            current.unicodeScalars.append(scalar)
            used += width
            if scalar == "\n" { lastLineBreak = current.endIndex }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    private struct Answer: Decodable {
        struct Point: Decodable { let quote: String; let fact: String? }
        let title: String
        let points: [Point]
    }

    static func parse(_ output: String, source: String, useSourceExcerpts: Bool = false,
                      formatPoints: Bool = true, style: SummaryStyle = .standard) throws -> LocalSummaryResult {
        guard let first = output.firstIndex(of: "{"), let last = output.lastIndex(of: "}"), first < last,
              let result = try? JSONDecoder().decode(Answer.self, from: Data(output[first...last].utf8))
        else { throw LocalSummaryError.invalidOutput }
        let title = result.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 160 else { throw LocalSummaryError.invalidOutput }
        var facts: [String] = []
        for point in result.points {
            let quote = point.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !quote.isEmpty, source.contains(quote) else { continue }
            var fact = useSourceExcerpts ? quote : (point.fact ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fact.isEmpty else { continue }
            if !useSourceExcerpts {
                // Prefer the speaker's words when a paraphrase adds a number or an unspoken technical acronym.
                let acronyms = fact.matches(of: #/[A-Z]{2,}/#)
                if !numbers(in: fact).isSubset(of: numbers(in: quote))
                    || acronyms.contains(where: { !quote.localizedCaseInsensitiveContains(String($0.output)) }) {
                    fact = quote
                }
            }
            guard !facts.contains(fact) else { continue }
            facts.append(fact)
            if facts.count == style.maximumPoints { break }
        }
        guard !facts.isEmpty else { throw LocalSummaryError.invalidOutput }
        let lines = formatPoints && facts.count > 1 ? facts.map { "• " + $0 } : facts
        return LocalSummaryResult(title: title, summary: lines.joined(separator: "\n"))
    }

    private static func numbers(in text: String) -> Set<String> {
        Set(text.matches(of: #/[−+-]?[0-9]+(?:,[0-9]{3})*(?:\.[0-9]+)?/#).map {
            $0.output.replacingOccurrences(of: ",", with: "")
        })
    }
}

private final class RunningSummaryProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func launch(_ child: Process) throws {
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try child.run()
            process = child
        }
    }

    func clear() { lock.withLock { process = nil } }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { process.terminate() }
        }
    }
}

enum SummaryRuntime {
    private static func schema(useSourceExcerpts: Bool, style: SummaryStyle) -> String {
        let fields = useSourceExcerpts ? #""quote":{"type":"string"}"# : #""quote":{"type":"string"},"fact":{"type":"string"}"#
        let required = useSourceExcerpts ? #""quote""# : #""quote","fact""#
        return #"{"type":"object","properties":{"title":{"type":"string"},"points":{"type":"array","minItems":1,"maxItems":\#(style.maximumPoints),"items":{"type":"object","properties":{\#(fields)},"required":[\#(required)],"additionalProperties":false}}},"required":["title","points"],"additionalProperties":false}"#
    }

    static func run(executable: URL, model: URL, prompt: String, instructions: String, useSourceExcerpts: Bool = false,
                    style: SummaryStyle = .standard) async throws -> String {
        let state = RunningSummaryProcess()
        let result: String
        do {
            result = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(with: Result {
                            try execute(executable: executable, model: model, prompt: prompt, instructions: instructions,
                                        useSourceExcerpts: useSourceExcerpts, state: state, style: style)
                        })
                    }
                }
            } onCancel: { state.cancel() }
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
        return result
    }

    private static func execute(executable: URL, model: URL, prompt: String, instructions: String, useSourceExcerpts: Bool,
                                state: RunningSummaryProcess, style: SummaryStyle) throws -> String {
        let input = Pipe()
        let output = Pipe()
        let child = Process()
        child.executableURL = executable
        child.currentDirectoryURL = executable.deletingLastPathComponent()
        // No inherited HF credentials, proxy settings, logging paths or prompt-cache settings.
        child.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "TERM": "dumb"]
        let predictionLimit: Int
        switch style {
        case .concise: predictionLimit = 512
        case .standard: predictionLimit = 1024
        case .detailed: predictionLimit = 1536
        }
        child.arguments = ["--model", model.path, "--offline", "--jinja", "--conversation", "--single-turn",
                           "--reasoning", "off", "--no-display-prompt", "--simple-io", "--no-warmup",
                           "--ctx-size", "8192", "--predict", String(predictionLimit), "--temp", "0.2", "--seed", "42",
                           "--verbosity", "0", "--json-schema", schema(useSourceExcerpts: useSourceExcerpts, style: style), "--system-prompt", instructions,
                           "--file", "/dev/stdin"]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try state.launch(child)
        defer { state.clear() }
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        defer { try? writer.close(); try? reader.close() }
        do {
            // A helper which exits early must not deliver SIGPIPE to the app.
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            try writer.write(contentsOf: Data(prompt.utf8))
            try writer.close()
            var data = Data()
            while let part = try reader.read(upToCount: 8_192), !part.isEmpty {
                guard data.count + part.count <= 128 * 1024 else { throw LocalSummaryError.invalidOutput }
                data.append(part)
            }
            child.waitUntilExit()
            guard child.terminationStatus == 0 else { throw LocalSummaryError.inference(child.terminationStatus) }
            return String(decoding: data, as: UTF8.self)
        } catch {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
            throw error
        }
    }
}
