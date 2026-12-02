import Foundation
import SiftCore

/// A session-relative interval. Positive numbers are anonymous clusters in this analysis;
/// zero marks model-detected activity without a usable speaker embedding.
public struct SpeakerInterval: Codable, Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let speaker: Int

    public init(start: Double, end: Double, speaker: Int) {
        self.start = start
        self.end = end
        self.speaker = speaker
    }

    var isValid: Bool { start.isFinite && end.isFinite && start >= 0 && end > start && speaker >= 0 }
}

public enum SpeakerTimeline {
    /// Annotates only unlabelled originals supported by a single speaker for at least
    /// 75% of the segment. Any observed second or uncertain voice leaves it unlabelled.
    /// Kept in SiftSpeakers so that SiftCore never depends on the inference runtime.
    public static func attributing(_ segments: [TranscriptSegment], intervals: [SpeakerInterval]) -> [TranscriptSegment] {
        let spans = exclusiveSpans(intervals)
        let runID = UUID().uuidString
        return segments.map { original in
            guard original.origin != .edited, original.speakerID == nil, original.speakerName == nil,
                  let number = matchingSpeaker(start: original.start, end: original.end, spans: spans) else { return original }
            var segment = original
            segment.speakerID = "local-\(runID)-\(number)"
            segment.speakerName = "화자 \(number)"
            return segment
        }
    }

    // Split at all activity boundaries. Simultaneous voices and uncertain embeddings
    // become zero; overlapping detections of the same voice contribute coverage once.
    private static func exclusiveSpans(_ intervals: [SpeakerInterval]) -> [SpeakerInterval] {
        struct Event { let time: Double; let speaker: Int; let delta: Int }
        var events = [Event]()
        for interval in intervals where interval.isValid {
            events.append(Event(time: interval.start, speaker: interval.speaker, delta: 1))
            events.append(Event(time: interval.end, speaker: interval.speaker, delta: -1))
        }
        events.sort { $0.time < $1.time }
        var active = [Int: Int]()
        var previous: Double = 0
        var spans = [SpeakerInterval]()
        for event in events {
            if event.time > previous, !active.isEmpty {
                let speaker = active.count == 1 ? active.keys.first! : 0
                spans.append(.init(start: previous, end: event.time, speaker: speaker))
            }
            active[event.speaker, default: 0] += event.delta
            if active[event.speaker] == 0 { active[event.speaker] = nil }
            previous = event.time
        }
        return spans
    }

    private static func matchingSpeaker(start: Double, end: Double, spans: [SpeakerInterval]) -> Int? {
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
        var lo = 0, hi = spans.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if spans[mid].end <= start { lo = mid + 1 } else { hi = mid }
        }
        var candidate: Int?
        var covered = 0.0
        for span in spans[lo...] {
            if span.start >= end { break }
            guard span.speaker > 0, candidate == nil || candidate == span.speaker else { return nil }
            candidate = span.speaker
            covered += min(end, span.end) - max(start, span.start)
        }
        return covered >= max(0.15, 0.75 * (end - start)) ? candidate : nil
    }
}
