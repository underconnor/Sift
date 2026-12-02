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
    private let decode: Decode
    private let activity: LocalSpeechActivity?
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

    init(activity: LocalSpeechActivity? = nil, decode: @escaping Decode) {
        self.activity = activity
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
        if sinceDecode > 0 { previous = try await hypothesis() }
        let result = previous.map { row in var row = row; row.isFinal = true; return row }
        start += Double(buffer.count) / Double(rate)
        buffer.removeAll(keepingCapacity: true)
        previous = []
        sinceDecode = 0
        return result
    }

    private func hypothesis() async throws -> [TranscriptSegment] {
        inactiveFrames = 0
        guard buffer.contains(where: { abs($0) > 0.000001 }) else {
            inactiveFrames = buffer.count
            return []
        }
        let regions = try await activity?.regions(in: buffer) ?? [buffer.indices]
        guard !regions.isEmpty else {
            // Keep half a classifier window so speech beginning at a chunk edge can reappear.
            inactiveFrames = max(0, buffer.count - rate / 2)
            return []
        }
        var rows: [TranscriptSegment] = []
        for region in regions {
            let samples = region == buffer.indices ? buffer : Array(buffer[region])
            rows += try await decodeRows(samples, offset: start + Double(region.lowerBound) / Double(rate))
        }
        return rows
    }

    private func decodeRows(_ samples: [Float], offset: Double) async throws -> [TranscriptSegment] {
        let duration = Double(samples.count) / Double(rate)
        return try await decode(samples).compactMap { row in
            let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, row.start.isFinite, row.end.isFinite, row.end > 0, row.start < duration else { return nil }
            let from = offset + max(0, row.start)
            let to = offset + min(row.end, duration)
            guard to > from else { return nil }
            return TranscriptSegment(start: from, end: to, text: text, isFinal: false, origin: .live)
        }
    }

    private func revise(forceWindow: Bool) async throws -> [TranscriptSegment] {
        var rows = try await hypothesis()
        let end = start + Double(buffer.count) / Double(rate)
        var stableCount = 0
        for i in rows.indices {
            if i < previous.count, rows[i].text == previous[i].text, abs(rows[i].start - previous[i].start) < 0.7 {
                rows[i].id = previous[i].id
                if i == stableCount, rows[i].end <= end - 1.2, abs(rows[i].end - previous[i].end) < 0.7 {
                    stableCount += 1
                }
            }
        }
        // At a hard window boundary commit a complete segment and carry its unconfirmed
        // suffix. If one long segment fills the window, its text is retained in full.
        if forceWindow && stableCount == 0 {
            stableCount = rows.prefix { $0.end <= end - 1 }.count
            if stableCount == 0 { stableCount = rows.count }
        }
        var committed = Array(rows.prefix(stableCount))
        for i in committed.indices { committed[i].isFinal = true }
        previous = Array(rows.dropFirst(stableCount))
        sinceDecode = 0
        if let cut = committed.last?.end {
            let frames = min(buffer.count, max(1, Int(((cut - start) * Double(rate)).rounded(.up))))
            buffer.removeFirst(frames)
            start += Double(frames) / Double(rate)
        } else if inactiveFrames > 0 {
            buffer.removeFirst(inactiveFrames)
            start += Double(inactiveFrames) / Double(rate)
        } else if forceWindow {
            start = end
            buffer.removeAll(keepingCapacity: true)
        }
        return committed
    }
}

