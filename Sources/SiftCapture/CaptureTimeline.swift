import Foundation

/// Input timestamps stay on the host clock. File, preview and caption offsets count only active periods.
struct CaptureTimeline {
    struct Period {
        let start: Double
        let offset: Double
        var end: Double?
    }

    private(set) var periods: [Period] = []
    private(set) var stopped = false

    mutating func start(at host: Double) {
        periods = [Period(start: host, offset: 0)]
        stopped = false
    }

    func elapsed(at host: Double) -> Double {
        guard let last = periods.last else { return 0 }
        return last.offset + max(0, (last.end ?? host) - last.start)
    }

    mutating func setPaused(_ paused: Bool, at host: Double) {
        guard !stopped, let last = periods.last else { return }
        if paused, last.end == nil {
            periods[periods.count - 1].end = max(host, last.start)
        } else if !paused, let end = last.end {
            periods.append(Period(start: max(host, end), offset: elapsed(at: host)))
        }
    }

    mutating func stop(at host: Double) {
        setPaused(true, at: host)
        stopped = true
    }

    /// Normally a callback overlaps only the most recent period. A delayed buffer can cross several boundaries.
    func overlapping(_ start: Double, _ end: Double) -> ArraySlice<Period> {
        guard end > start, let last = periods.last, end > periods[0].start,
              start < (last.end ?? .infinity) else { return [] }
        var first = periods.count - 1
        while first > 0, start < periods[first].start { first -= 1 }
        if let closed = periods[first].end, start >= closed { first += 1 }
        var limit = first
        while limit < periods.count, periods[limit].start < end { limit += 1 }
        return periods[first..<limit]
    }
}
