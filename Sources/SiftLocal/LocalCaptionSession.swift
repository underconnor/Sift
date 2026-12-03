import Foundation
import SiftCore

public struct LocalCaptionUpdate: Sendable {
    /// Append these once, then replace this track's provisional rows with the new snapshot.
    public let confirmed: [TranscriptSegment]
    public let provisional: [TranscriptSegment]
    /// Recording time through which this track has committed speech or silence.
    public let confirmedThrough: Double?

    public init(confirmed: [TranscriptSegment], provisional: [TranscriptSegment], confirmedThrough: Double? = nil) {
        self.confirmed = confirmed
        self.provisional = provisional
        self.confirmedThrough = confirmedThrough
    }
}

public actor LocalCaptionSession {
    typealias Decode = @Sendable ([Float]) async throws -> [TranscriptSegment]
    typealias SpeechRegions = ([Float]) async throws -> [Range<Int>]
    private let decode: Decode
    private let speechRegions: SpeechRegions
    private let rate = 16_000
    private let capacity = 16 * 16_000
    private let stride = 2 * 16_000
    private var buffer: [Float] = []
    private var start: Double = 0
    private var nextTime: Double?
    private var sinceDecode = 0
    private var previous: [TranscriptSegment] = []
    private var closed = false
    private var processing = false
    private var inactiveFrames = 0
    private var reviewedRemainderFrames = 0
    private var decodedRemainderFrames = 0

    init(activity: LocalSpeechActivity, decode: @escaping Decode) {
        self.init(speechRegions: activity.regions(in:), decode: decode)
    }

    init(speechRegions: @escaping SpeechRegions = { [$0.indices] }, decode: @escaping Decode) {
        self.speechRegions = speechRegions
        self.decode = decode
    }

    public func append(samples: [Float], startTime: Double) async throws -> LocalCaptionUpdate? {
        guard !closed else { throw LocalSpeechError.closed }
        guard !processing else { throw LocalSpeechError.busy }
        guard startTime.isFinite, startTime >= 0, samples.allSatisfy(\.isFinite) else { throw LocalSpeechError.invalidAudio }
        guard !samples.isEmpty else { return nil }
        processing = true
        defer { processing = false }
        try Task.checkCancellation()
        var confirmed: [TranscriptSegment] = []
        var updated = false
        var first = 0
        if let expected = nextTime {
            let difference = startTime - expected
            if difference > 0.04 {
                confirmed += try await flush()
                start = startTime
                updated = true
            } else if difference < 0 {
                first = Int(min(Double(samples.count), (-difference * Double(rate)).rounded()))
            } else {
                let padding = Int((difference * Double(rate)).rounded())
                if padding > 0 {
                    // Flush before inserting padding when near the rolling limit.
                    if buffer.count + padding > capacity { confirmed += try await flush(); start = expected; updated = true }
                    buffer += repeatElement(0, count: padding)
                    sinceDecode += padding
                }
            }
        } else {
            start = startTime
        }
        guard first < samples.count else { return nil }
        while first < samples.count {
            try Task.checkCancellation()
            let n = min(capacity - buffer.count, samples.count - first)
            buffer.append(contentsOf: samples[first..<first + n])
            sinceDecode += n
            first += n
            let full = buffer.count == capacity
            if full || (sinceDecode >= stride && first == samples.count) {
                confirmed += try await revise(forceWindow: full)
                updated = true
            }
        }
        nextTime = start + Double(buffer.count) / Double(rate)
        return updated ? LocalCaptionUpdate(confirmed: confirmed, provisional: previous, confirmedThrough: start) : nil
    }

    public func finish() async throws -> LocalCaptionUpdate {
        if closed { return LocalCaptionUpdate(confirmed: [], provisional: [], confirmedThrough: nextTime) }
        guard !processing else { throw LocalSpeechError.busy }
        processing = true
        defer { processing = false }
        let tail = try await flush()
        closed = true
        return LocalCaptionUpdate(confirmed: tail, provisional: [], confirmedThrough: nextTime)
    }

    private func flush() async throws -> [TranscriptSegment] {
        if sinceDecode > 0 { previous = try await hypothesis().rows }
        let result = previous.map { row in var row = row; row.isFinal = true; return row }
        start += Double(buffer.count) / Double(rate)
        buffer.removeAll(keepingCapacity: true)
        previous = []
        sinceDecode = 0
        reviewedRemainderFrames = 0
        decodedRemainderFrames = 0
        return result
    }

    private func hypothesis() async throws -> (rows: [TranscriptSegment], retainedIDs: Set<UUID>, decodedRanges: [Range<Int>]) {
        inactiveFrames = 0
        let audible = buffer.contains { abs($0) > 0.000001 }
        let regions = audible ? try await speechRegions(buffer) : []
        // A region touching the last confirmed word can still contain its final phoneme.
        // Re-decoding just that remnant after a silent append loses the original context.
        let ordinary = regions.filter { $0.lowerBound > 0 || $0.upperBound > reviewedRemainderFrames }
        var recovered: [Range<Int>] = []
        if let head = regions.first, head.lowerBound == 0, head.upperBound <= reviewedRemainderFrames,
           head.upperBound > decodedRemainderFrames {
            // The new classifier grid now admits audio that was present before
            // the cut, but never sent to Whisper. Check that suffix on its own.
            let suffix = Array(buffer[decodedRemainderFrames..<head.upperBound])
            let detected = try await speechRegions(suffix)
            recovered = detected.map { (decodedRemainderFrames + $0.lowerBound)..<(decodedRemainderFrames + $0.upperBound) }
        }
        let pending = decodeRanges(covering: recovered + ordinary)
        // Re-centering the classifier after a cut can remove a region it previously
        // admitted. Only a decoder pass covering a provisional row can revise its text.
        let retained = previous.filter { row in
            !pending.contains { region in
                start + Double(region.lowerBound) / Double(rate) < row.end &&
                start + Double(region.upperBound) / Double(rate) > row.start
            }
        }
        guard !pending.isEmpty || !retained.isEmpty else {
            // Keep half a classifier window so speech beginning at a chunk edge can reappear.
            inactiveFrames = audible ? max(0, buffer.count - rate / 2) : buffer.count
            return ([], [], [])
        }
        var rows: [TranscriptSegment] = []
        for region in pending {
            let samples = region == buffer.indices ? buffer : Array(buffer[region])
            let pad = region.count < rate && recovered.contains(where: { $0.overlaps(region) }) ? rate / 2 : 0
            rows += try await decodeRows(samples, offset: start + Double(region.lowerBound) / Double(rate), padding: pad)
        }
        rows += retained
        rows.sort { $0.start < $1.start }
        return (rows, Set(retained.map(\.id)), pending)
    }

    /// Re-decode the whole available utterance if a classifier window touches just
    /// its edge. Merge overlapping intervals so the same PCM is decoded only once.
    private func decodeRanges(covering admitted: [Range<Int>]) -> [Range<Int>] {
        guard !admitted.isEmpty, !previous.isEmpty else { return admitted }
        var spans = admitted.map { (frames: $0, detected: true) }
        for row in previous {
            let lower = max(0, Int(((row.start - start) * Double(rate)).rounded(.down)))
            let upper = min(buffer.count, Int(((row.end - start) * Double(rate)).rounded(.up)))
            if lower < upper { spans.append((lower..<upper, false)) }
        }
        spans.sort { $0.frames.lowerBound < $1.frames.lowerBound }
        var merged: [(frames: Range<Int>, detected: Bool)] = []
        for span in spans {
            if let last = merged.last, last.frames.overlaps(span.frames) {
                merged[merged.count - 1] = (last.frames.lowerBound..<max(last.frames.upperBound, span.frames.upperBound),
                                            last.detected || span.detected)
            } else {
                merged.append(span)
            }
        }
        return merged.compactMap { $0.detected ? $0.frames : nil }
    }

    private func decodeRows(_ samples: [Float], offset: Double, padding: Int) async throws -> [TranscriptSegment] {
        let duration = Double(samples.count) / Double(rate)
        let silence = [Float](repeating: 0, count: padding)
        let input = padding == 0 ? samples : silence + samples + silence
        let paddingTime = Double(padding) / Double(rate)
        let inputDuration = Double(input.count) / Double(rate)
        let decoded = try await decode(input)
        return decoded.compactMap { row in
            let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, row.start.isFinite, row.end.isFinite, row.end > row.start,
                  row.end > 0, row.start < inputDuration else { return nil }
            var from = offset + max(0, row.start - paddingTime)
            var to = offset + min(duration, row.end - paddingTime)
            if to <= from {
                // A lone answer can be timed entirely in a pad. The detected
                // utterance is the only real interval available for its text.
                guard padding > 0, decoded.count == 1 else { return nil }
                from = offset
                to = offset + duration
            }
            return TranscriptSegment(start: from, end: to, text: text, isFinal: false, origin: .live)
        }
    }

    private func revise(forceWindow: Bool) async throws -> [TranscriptSegment] {
        let hypothesis = try await hypothesis()
        var rows = hypothesis.rows
        let end = start + Double(buffer.count) / Double(rate)
        var stableCount = 0
        for i in rows.indices where !hypothesis.retainedIDs.contains(rows[i].id) {
            if i < previous.count, !hypothesis.retainedIDs.contains(previous[i].id),
               rows[i].text == previous[i].text, abs(rows[i].start - previous[i].start) < 0.7 {
                rows[i].id = previous[i].id
                if i == stableCount, rows[i].end <= end - 1.2, abs(rows[i].end - previous[i].end) < 0.7 {
                    stableCount += 1
                }
            }
        }
        // A commit can trim PCM only between non-overlapping groups. A tentative
        // row can start before the end time of a preceding, stable row.
        var boundaries: [Int] = []
        var groupEnd = start
        for i in rows.indices {
            groupEnd = max(groupEnd, rows[i].end)
            if i + 1 == rows.count || groupEnd <= rows[i + 1].start { boundaries.append(i + 1) }
        }
        stableCount = boundaries.last { $0 <= stableCount } ?? 0
        let hasAgreedPrefix = stableCount > 0
        // At a hard window boundary commit a complete segment and carry its unconfirmed
        // suffix. If one long segment fills the window, its text is retained in full.
        if forceWindow && stableCount == 0 {
            let preferred = rows.prefix { $0.end <= end - 1 }.count
            stableCount = preferred == 0 ? rows.count : boundaries.first { $0 >= preferred } ?? rows.count
        }
        var committed = Array(rows.prefix(stableCount))
        for i in committed.indices { committed[i].isFinal = true }
        previous = Array(rows.dropFirst(stableCount))
        sinceDecode = 0
        if let cut = committed.lazy.map(\.end).max() {
            let frames = min(buffer.count, max(1, Int(((cut - start) * Double(rate)).rounded(.up))))
            buffer.removeFirst(frames)
            start += Double(frames) / Double(rate)
            // A separate reply may already be provisional when the question commits.
            // Review its audio again, while suppressing the earlier word ending.
            let pendingStart = previous.lazy.map(\.start).min()
            let beforePending = pendingStart.map { Int((($0 - start) * Double(rate)).rounded(.down)) } ?? buffer.count
            reviewedRemainderFrames = hasAgreedPrefix ? min(buffer.count, max(0, beforePending)) : 0
            let cutRange = hypothesis.decodedRanges.first { $0.lowerBound < frames && $0.upperBound >= frames }
            decodedRemainderFrames = max(0, (cutRange?.upperBound ?? frames) - frames)
        } else if inactiveFrames > 0 {
            buffer.removeFirst(inactiveFrames)
            start += Double(inactiveFrames) / Double(rate)
            reviewedRemainderFrames = max(0, reviewedRemainderFrames - inactiveFrames)
            decodedRemainderFrames = max(0, decodedRemainderFrames - inactiveFrames)
        } else if forceWindow {
            start = end
            buffer.removeAll(keepingCapacity: true)
            reviewedRemainderFrames = 0
            decodedRemainderFrames = 0
        }
        return committed
    }
}
