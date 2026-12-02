import Foundation
import SiftCore
import WhisperKit

/// Load only the pinned tokenizer files. WhisperKit's default loader can fall back
/// to the Hub after a parse error; a damaged local installation must surface an error.
private final class LocalWhisperTokenizer: WhisperTokenizer {
    private let base: TokenizerWrapper
    let specialTokens: SpecialTokens
    let allLanguageTokens: Set<Int>

    init(folder: URL) async throws {
        let tokenizer = try await AutoTokenizerWrapper.from(modelFolder: folder)
        func token(_ candidates: String...) throws -> Int {
            for candidate in candidates {
                let literal = "<|\(candidate)|>"
                if let id = tokenizer.convertTokenToId(literal), tokenizer.convertIdToToken(id) == literal { return id }
            }
            throw LocalSpeechError.invalidModel
        }
        let end = try token("endoftext")
        guard let space = tokenizer.encode(text: " ", addSpecialTokens: false).first else { throw LocalSpeechError.invalidModel }
        specialTokens = try SpecialTokens(endToken: end, englishToken: token("en"), noSpeechToken: token("nospeech", "nocaptions"),
            noTimestampsToken: token("notimestamps"), specialTokenBegin: end, startOfPreviousToken: token("startofprev"),
            startOfTranscriptToken: token("startoftranscript"), timeTokenBegin: token("0.00"),
            transcribeToken: token("transcribe"), translateToken: token("translate"), whitespaceToken: space)
        allLanguageTokens = Set(Constants.languages.values.compactMap { tokenizer.convertTokenToId("<|\($0)|>") }.filter { $0 > end })
        base = tokenizer
    }

    func encode(text: String) -> [Int] { base.encode(text: text, addSpecialTokens: false) }
    func decode(tokens: [Int]) -> String { base.decode(tokens: tokens) }
    func convertTokenToId(_ token: String) -> Int? { base.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { base.convertIdToToken(id) }

    func splitToWordTokens(tokenIds: [Int]) -> (words: [String], wordTokens: [[Int]]) {
        // Word alignment needs complete UTF-8 characters especially for Korean byte pieces.
        var groups: [[Int]] = []
        var pending: [Int] = []
        for id in tokenIds {
            pending.append(id)
            let piece = base.decode(tokens: pending)
            if piece.contains("\u{fffd}") { continue }
            if groups.isEmpty || piece.first?.isWhitespace == true || id >= specialTokens.specialTokenBegin {
                groups.append(pending)
            } else {
                groups[groups.count - 1] += pending
            }
            pending.removeAll(keepingCapacity: true)
        }
        if !pending.isEmpty { groups.append(pending) }
        return (groups.map { base.decode(tokens: $0) }, groups)
    }
}

actor LocalWhisperRuntime {
    private let kit: WhisperKit
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(folder: URL) async throws {
        let tokenizer = try await LocalWhisperTokenizer(folder: folder.appendingPathComponent("tokenizer"))
        let configuration = WhisperKitConfig(modelFolder: folder.path, tokenizerFolder: folder.appendingPathComponent("tokenizer"),
                                             verbose: false, logLevel: .none, prewarm: false, load: false, download: false)
        let instance = try await WhisperKit(configuration)
        instance.tokenizer = tokenizer
        instance.textDecoder.isModelMultilingual = true
        try await instance.loadModels()
        kit = instance
    }

    func decode(_ samples: [Float], language: String?, context: String) async throws -> [TranscriptSegment] {
        let decoded = try await segments(samples, language: language, context: context, alignWords: false)
        let checked = try await Self.checkShortTail(decoded, duration: Float(samples.count) / 16_000) {
            try await self.segments(samples, language: language, context: context, alignWords: true)
        }
        return checked.map { segment in
            TranscriptSegment(start: Double(segment.start), end: Double(segment.end),
                              text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines), origin: .final)
        }
    }

    /// Keep the original unless a second, word-aligned pass reproduces the entire prefix alone.
    static func checkShortTail(_ decoded: [TranscriptionSegment], duration: Float,
                               align: () async throws -> [TranscriptionSegment]) async throws -> [TranscriptionSegment] {
        guard decoded.count >= 2, let tail = decoded.last else { return decoded }
        let preceding = decoded[decoded.count - 2]
        guard preceding.end - preceding.start >= 3, tail.end - tail.start <= 0.85,
              abs(tail.start - preceding.end) <= 0.12, duration - tail.end <= 1 else { return decoded }
        let aligned = try? await align()
        try Task.checkCancellation()
        guard let aligned, !aligned.isEmpty, aligned.allSatisfy({ $0.words?.isEmpty == false }) else { return decoded }
        let prefix = decoded.dropLast().map(\.text).joined().filter { !$0.isWhitespace }
        let supported = aligned.map(\.text).joined().filter { !$0.isWhitespace }
        return supported == prefix ? Array(decoded.dropLast()) : decoded
    }

    func alignedFileSpan(_ samples: [Float], language: String?, context: String, offset: Double,
                                 alignWords: Bool) async throws -> [LocalFilePiece] {
        let result = try await segments(samples, language: language, context: context, alignWords: alignWords)
        let duration = Double(samples.count) / 16_000
        return result.flatMap { segment -> [LocalFilePiece] in
            let group = UUID()
            if let words = segment.words, !words.isEmpty,
               words.allSatisfy({ $0.start.isFinite && $0.end.isFinite && $0.end >= $0.start }),
               words.map(\.word).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                    == segment.text.trimmingCharacters(in: .whitespacesAndNewlines) {
                return words.map { word in
                    LocalFilePiece(group: group, start: offset + min(duration, max(0, Double(word.start))),
                                   end: offset + min(duration, max(0, Double(word.end))), text: word.word)
                }
            }
            return [LocalFilePiece(group: group, start: offset + Double(segment.start),
                                   end: offset + Double(segment.end), text: segment.text)]
        }
    }

    /// Actor isolation alone doesn't serialize async Core ML calls across suspension points.
    private func segments(_ samples: [Float], language: String?, context: String,
                          alignWords: Bool) async throws -> [TranscriptionSegment] {
        guard samples.contains(where: { abs($0) > 0.000001 }) else { return [] }
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            busy = true
        }
        defer {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        let reference = context.prefix(512).trimmingCharacters(in: .whitespacesAndNewlines)
        var hint: [Int]?
        if !reference.isEmpty, let tokenizer = kit.tokenizer {
            // Only the caller's opt-in terminology is used, as a short spelling hint.
            hint = Array(tokenizer.encode(text: " “\(reference)”").filter { $0 < tokenizer.specialTokens.specialTokenBegin }.prefix(40))
        }
        let options = DecodingOptions(verbose: false, task: .transcribe, language: language,
            temperature: 0, temperatureFallbackCount: 1, usePrefillPrompt: true, detectLanguage: language == nil,
            skipSpecialTokens: true, withoutTimestamps: false, wordTimestamps: alignWords,
            promptTokens: hint, suppressBlank: true, concurrentWorkerCount: 1)
        let results: [TranscriptionResult] = try await kit.transcribe(audioArray: samples, decodeOptions: options, callback: { _ in
            Task.isCancelled ? false : nil
        })
        try Task.checkCancellation()
        let duration = Float(samples.count) / 16_000
        return results.flatMap(\.segments).compactMap { segment in
            guard segment.start.isFinite, segment.end.isFinite,
                  !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var row = segment
            row.start = min(duration, max(0, row.start))
            row.end = min(duration, max(row.start, row.end))
            return row.end > row.start ? row : nil
        }
    }
}
