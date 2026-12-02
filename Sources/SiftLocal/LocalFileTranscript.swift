import Foundation
import SiftCore

/// An aligned word, or one whole segment when the decoder supplies no word alignment.
struct LocalFilePiece {
    let group: UUID
    let start: Double
    let end: Double
    let text: String

    var midpoint: Double { (start + end) / 2 }
    var spelling: String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
}

struct LocalFileTranscript {
    private var confirmed: [TranscriptSegment] = []
    private var pending: [LocalFilePiece] = []
    private var previousEnd: Double?

    static func transcribe(
        _ url: URL, startTime: Double, useSpeechDetection: Bool = true,
        decode: (_ samples: [Float], _ start: Double, _ alignWords: Bool) async throws -> [LocalFilePiece]
    ) async throws -> [TranscriptSegment] {
        let activity = useSpeechDetection ? try LocalSpeechActivity() : nil
        var transcript = LocalFileTranscript()
        try await LocalAudioFile.read(url, startTime: startTime) { samples, offset in
            let align = samples.count == LocalAudioFile.windowFrames || offset < (transcript.previousEnd ?? offset)
            var pieces: [LocalFilePiece] = []
            for range in LocalAudioFile.speechRanges(in: samples) {
                try Task.checkCancellation()
                let audio = range == samples.indices ? samples : Array(samples[range])
                let regions = try await activity?.regions(in: audio) ?? [audio.indices]
                for region in regions {
                    let speech = region == audio.indices ? audio : Array(audio[region])
                    let start = offset + Double(range.lowerBound + region.lowerBound) / 16_000
                    pieces += try await decode(speech, start, align)
                }
            }
            transcript.append(pieces, start: offset, end: offset + Double(samples.count) / 16_000)
        }
        return transcript.finish()
    }

    /// Keep one window's words for reconciliation. The rest is stored as finished segments.
    mutating func append(_ words: [LocalFilePiece], start: Double, end: Double) {
        defer { previousEnd = end }
        guard let previousEnd, previousEnd > start else {
            confirmed += Self.rows(pending)
            pending = words
            return
        }
        let old = pending.indices.filter { pending[$0].midpoint >= start && pending[$0].midpoint <= previousEnd }
        let new = words.indices.filter { words[$0].midpoint >= start && words[$0].midpoint <= previousEnd }
        guard !old.isEmpty, !new.isEmpty else {
            confirmed += Self.rows(pending)
            pending = words
            return
        }

        // Use the same spoken word near the overlap center to cut both hypotheses.
        // This tolerates timestamp drift and avoids selecting partial words at either edge.
        let center = (start + previousEnd) / 2
        var anchor: (old: Int, new: Int, score: Double)?
        for i in old {
            let spelling = pending[i].spelling
            guard !spelling.isEmpty else { continue }
            for j in new where words[j].spelling == spelling {
                let drift = abs(pending[i].midpoint - words[j].midpoint)
                guard drift <= 0.75 else { continue }
                let score = abs((pending[i].midpoint + words[j].midpoint) / 2 - center) + drift
                if score < anchor?.score ?? .infinity { anchor = (i, j, score) }
            }
        }
        if let anchor {
            confirmed += Self.rows(pending[...anchor.old])
            pending = Array(words.dropFirst(anchor.new + 1))
        } else {
            confirmed += Self.rows(pending.prefix { $0.midpoint < center })
            pending = Array(words.drop { $0.midpoint < center })
        }
    }

    func finish() -> [TranscriptSegment] { confirmed + Self.rows(pending) }

    private static func rows(_ words: some Collection<LocalFilePiece>) -> [TranscriptSegment] {
        var result: [TranscriptSegment] = []
        for word in words {
            if result.last?.id == word.group {
                result[result.count - 1].text += word.text
                result[result.count - 1].end = max(result[result.count - 1].end, word.end)
            } else {
                result.append(TranscriptSegment(id: word.group, start: word.start, end: word.end,
                                                text: word.text, origin: .final))
            }
        }
        for i in result.indices { result[i].text = result[i].text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return result
    }
}
