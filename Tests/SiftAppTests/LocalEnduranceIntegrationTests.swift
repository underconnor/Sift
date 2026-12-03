@preconcurrency import AVFoundation
import CryptoKit
import Darwin
import Foundation
import os
import SiftCore
import XCTest
@testable import SiftApp
@testable import SiftCapture

/// Device-free wall-clock trial. scripts/endurance-run.py supplies public fixture paths and a fresh library.
@MainActor
final class LocalEnduranceIntegrationTests: XCTestCase {
    func testWallClockPublicPCM() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["SIFT_ENDURANCE_OPT_IN"] == "1" else { throw XCTSkip("Opt in with scripts/endurance-run.py") }
        func required(_ key: String) throws -> String { try XCTUnwrap(env["SIFT_ENDURANCE_" + key]) }
        let mode = try required("MODE"), seconds = try XCTUnwrap(Int(required("SECONDS")))
        let interval = try XCTUnwrap(Int(required("INTERVAL")))
        guard ["captions", "recording-only"].contains(mode), (1...86400).contains(seconds), (1...600).contains(interval) else {
            throw CaptureFailure("Invalid endurance mode, duration or sample interval")
        }
        let captions = mode == "captions", modelID = try required("MODEL")
        let run = URL(fileURLWithPath: try required("OUTPUT"), isDirectory: true)
        let library = run.appendingPathComponent("library", isDirectory: true)
        // Opening an existing store could read or modify unrelated documents. The launcher creates the run directory only.
        guard !FileManager.default.fileExists(atPath: library.path) else { throw CaptureFailure("Expected a fresh test library") }
        let store = try LibraryStore(rootURL: library)
        if captions {
            let source = URL(fileURLWithPath: try required("MODELS"), isDirectory: true).appendingPathComponent(modelID)
            let destination = library.appendingPathComponent("Models", isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            // Link only the one preinstalled model. Staging cleanup stays inside the disposable Models directory.
            try FileManager.default.createSymbolicLink(at: destination.appendingPathComponent(modelID), withDestinationURL: source)
        }
        let schedule = try SpeechSchedule(korean: URL(fileURLWithPath: required("KO")), english: URL(fileURLWithPath: required("EN")))
        let capture = CaptureController(), workspace = WorkspaceModel(library: store, capture: capture, captureAttention: { _ in },
            providerKeyLoader: { _ in throw CaptureFailure("Unexpected cloud credential access") })
        var preferences = workspace.preferences
        preferences.captureSource = .mixed
        preferences.language = .mixed
        preferences.modelSelection = .manual(id: modelID)
        preferences.diarizationEnabled = false
        preferences.autoSummary = false
        workspace.preferences = preferences
        let limits = EnduranceLimits()
        let heartbeatSeconds = min(interval, limits.maximumHeartbeatSeconds)
        let log = try EnduranceLog(run: run, limits: limits)
        try log.event("setup", ["mode": mode, "input": "paced_fixture_pcm_two_tracks", "requested_s": seconds,
            "heartbeat_s": heartbeatSeconds, "requested_heartbeat_s": interval,
            "validation_profile": "m5-fleurs-v2", "acceptance": try JSONSerialization.jsonObject(with: JSONEncoder().encode(limits)), "sample_rate": rate, "packet_frames": packetFrames, "model_id": captions ? modelID : NSNull() as Any,
            "korean_sha256": schedule.koHash, "english_sha256": schedule.enHash, "ko_frames": schedule.ko.count,
            "en_frames": schedule.en.count, "cycle_frames": schedule.period, "between_clips_s": 1, "after_english_s": 3])
        if captions {
            await workspace.localAI.refresh(modelID: modelID, summaryModel: .balanced, prewarm: true)
            guard workspace.localAI.isReady(modelID: modelID) else { throw CaptureFailure(workspace.localAI.status) }
        }
        var document = RecordingDocument(title: "Public PCM endurance")
        document.status = .recording; document.language = "auto"; document.modelID = modelID
        let id = document.id
        try store.save(document)
        workspace.documents = [document]; workspace.selection = id; workspace.recordingID = id
        let directory = try store.directory(for: id)
        let state = OSAllocatedUnfairLock(initialState: FeedMetrics())
        let observation = CaptionMetrics()
        var callback: LocalPCMFeed.Handler?
        if captions {
            let consumer = workspace.localAI.begin(id: id, modelID: modelID, language: "auto", source: .mixed) { rows in
                observation.record(rows, elapsed: CaptureAudioIO.hostTime - observation.epoch)
                // The normal workspace elapsed subscription commits the current live buffer approximately every four seconds.
                workspace.patch(id: id, persist: false) { $0.segments = rows }
            }
            callback = { chunk in
                consumer(chunk)
                state.withLock { $0.delivered(chunk) }
            }
        }
        let io = CaptureAudioIO(directory: directory, source: .mixed, onLevel: { _ in },
            onFailure: { message in state.withLock { $0.errors.append(message) } }, onPCMChunk: callback,
            onPCMError: { message in state.withLock { $0.errors.append(message) } },
            onPCMLag: { lagging in if lagging { state.withLock { $0.lagEpisodes += 1 } } })
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Sift PCM endurance trial")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let epoch = try capture.arm(io)
        observation.epoch = epoch
        let wallStart = Date()
        try log.event("recording_start", ["capture_host_s": epoch, "recording_id": id.uuidString])
        @discardableResult func sample(_ stage: String) throws -> Int64 {
            let elapsed = CaptureAudioIO.hostTime - epoch
            let feed = state.withLock { $0 }
            let checkpoint = try store.load(id: id).duration
            let duringFeed = stage == "recording_sample" || stage == "feed_complete"
            if duringFeed {
                XCTAssertLessThanOrEqual(elapsed - checkpoint, limits.maxCheckpointLagSeconds, "Checkpoint stalled at \(elapsed)s")
                XCTAssertLessThanOrEqual(feed.maxLate, limits.maxPacketLatenessSeconds)
                XCTAssertTrue(feed.errors.isEmpty, feed.errors.joined(separator: ", "))
                if captions {
                    XCTAssertEqual(feed.lagEpisodes, limits.allowedLagEpisodes)
                    XCTAssertLessThanOrEqual(observation.maxArrivalLag, limits.maxAdvancingCaptionArrivalLagSeconds)
                    if elapsed >= limits.maxFirstCaptionSeconds {
                        XCTAssertLessThanOrEqual(observation.first ?? .infinity, limits.maxFirstCaptionSeconds, "First caption missed deadline")
                    }
                    if elapsed >= limits.captionStallCheckStartsSeconds {
                        XCTAssertLessThanOrEqual(elapsed - observation.visibleEnd, limits.maxLatestCaptionAgeSeconds, "Caption stalled at \(elapsed)s")
                    }
                }
            }
            var reading: [String: Any] = ["capture_elapsed_s": elapsed, "submitted_frames_per_source": feed.submitted,
                "max_packet_lateness_s": feed.maxLate, "lag_episodes": feed.lagEpisodes, "capture_pcm_errors": feed.errors,
                "checkpoint_duration_s": checkpoint, "checkpoint_lag_s": elapsed - checkpoint]
            for source in [AudioSource.microphone, .system] {
                let label = source.rawValue
                let url = directory.appendingPathComponent(label + ".caf")
                reading[label + "_visible_caf_frames"] = (try? AVAudioFile(forReading: url).length) as Any? ?? NSNull()
                if captions {
                    let returned = feed.returned[source, default: 0]
                    if duringFeed {
                        XCTAssertEqual(feed.discontinuous[source, default: 0], 0, label)
                        XCTAssertLessThanOrEqual(Double(feed.maxBacklog[source, default: 0]) / Double(rate), limits.maxReaderBacklogSeconds, label)
                        if elapsed >= limits.maxReaderBacklogSeconds || stage == "feed_complete" { XCTAssertGreaterThan(returned, 0, label) }
                        if stage == "feed_complete" {
                            XCTAssertLessThanOrEqual(Double(feed.submitted - returned) / Double(rate), limits.maxFinalUndeliveredSeconds, label)
                        }
                    }
                    reading[label + "_reader_returned_frames"] = returned
                    reading[label + "_reader_gap_or_overlap_frames"] = feed.discontinuous[source, default: 0]
                    reading[label + "_max_observed_submitted_minus_returned_s"] = Double(feed.maxBacklog[source, default: 0]) / Double(rate)
                    reading[label + "_submitted_minus_returned_s"] = Double(feed.submitted - feed.returned[source, default: 0]) / Double(rate)
                }
            }
            if captions {
                reading.merge(observation.metrics) { _, new in new }
                reading["latest_caption_age_s"] = elapsed - observation.visibleEnd
            }
            return try log.event(stage, reading)
        }
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(heartbeatSeconds))
                try sample(observation.phase)
            }
        }
        let warmRSS: Task<Int64, Error>? = seconds >= limits.rssGrowthMinimumRunSeconds ? Task { @MainActor in
            let remaining = max(0, epoch + Double(limits.rssWarmupSeconds) - CaptureAudioIO.hostTime)
            try await Task.sleep(for: .seconds(remaining))
            return try log.event("rss_warm_reference", ["capture_elapsed_s": CaptureAudioIO.hostTime - epoch])
        } : nil
        defer { heartbeat.cancel(); warmRSS?.cancel() }
        try await Task.detached(priority: .userInitiated) {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
            for offset in stride(from: 0, to: seconds * rate, by: packetFrames) {
                let count = min(packetFrames, seconds * rate - offset)
                let packetTime = epoch + Double(offset) / Double(rate)
                let due = packetTime + Double(count) / Double(rate)
                let wait = due - CaptureAudioIO.hostTime
                if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
                let mic = try schedule.packet(.microphone, start: offset, count: count, format: format)
                let system = try schedule.packet(.system, start: offset, count: count, format: format)
                io.acceptMicrophone(mic, time: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: packetTime)))
                io.queue.async { io.acceptTap(system, host: packetTime) }
                let late = max(0, CaptureAudioIO.hostTime - due)
                state.withLock { metrics in
                    metrics.submitted += count
                    metrics.maxLate = max(metrics.maxLate, late)
                    if captions {
                        for source in [AudioSource.microphone, .system] {
                            metrics.maxBacklog[source] = max(metrics.maxBacklog[source, default: 0], metrics.submitted - metrics.returned[source, default: 0])
                        }
                    }
                }
            }
        }.value
        let feedWall = Date().timeIntervalSince(wallStart)
        let feedHost = CaptureAudioIO.hostTime - epoch
        let endRSS = try sample("feed_complete")
        if let warmRSS {
            let baseline = try await warmRSS.value
            let growth = endRSS - baseline
            try log.event("rss_growth", ["warm_rss_bytes": baseline, "feed_end_rss_bytes": endRSS, "growth_bytes": growth])
            XCTAssertLessThanOrEqual(growth, limits.maxPostwarmRSSGrowthBytes)
        }
        try log.event("feed_timing", ["feed_wall_s": feedWall, "feed_host_s": feedHost, "wall_minus_host_s": feedWall - feedHost])
        observation.phase = "stopping_sample"
        await workspace.stopRecording()
        let stopped = try store.load(id: id)
        let tailStart = stopped.pendingLocalFinalizationFrom
        try log.event("originals_committed", ["stop_and_save_s": CaptureAudioIO.hostTime - epoch - feedHost,
            "document_duration_s": stopped.duration, "pending_from_s": tailStart as Any? ?? NSNull(), "assets": stopped.audioFiles.count])
        XCTAssertEqual(stopped.status, .ready, stopped.lastError ?? "")
        XCTAssertEqual(stopped.audioFiles.filter { $0.source == .microphone || $0.source == .system }.count, 2)
        XCTAssertGreaterThanOrEqual(feedHost, Double(seconds) - 0.001)
        XCTAssertGreaterThanOrEqual(feedWall, Double(seconds) - 0.01)
        XCTAssertLessThanOrEqual(feedHost - Double(seconds), limits.maxFeedOverrunSeconds)
        XCTAssertLessThanOrEqual(abs(feedWall - feedHost), limits.maxClockDivergenceSeconds,
                                 "Sleep or a wall-clock change invalidates uninterrupted-session evidence")
        let feed = state.withLock { $0 }
        XCTAssertEqual(feed.submitted, seconds * rate)
        XCTAssertTrue(feed.errors.isEmpty, feed.errors.joined(separator: ", "))
        if captions {
            XCTAssertEqual(feed.lagEpisodes, limits.allowedLagEpisodes)
            XCTAssertNotNil(tailStart)
            XCTAssertTrue(feed.discontinuous.values.allSatisfy { $0 == 0 })
            observation.phase = "finalization_sample"
            let start = CaptureAudioIO.hostTime
            workspace.resumeLocalFinalization(id: id)
            await workspace.localTasks[id]?.value
            let saved = try store.load(id: id)
            let final = saved.activeFinalSegments
            let text = final.map(\.text).joined(separator: " ")
            let ko = text.range(of: "[가-힣]", options: .regularExpression) != nil
            let en = text.range(of: "[A-Za-z]{2,}", options: .regularExpression) != nil
            let finalizationSeconds = CaptureAudioIO.hostTime - start
            XCTAssertLessThanOrEqual(finalizationSeconds, limits.maxFinalizationSeconds)
            try log.event("finalization_complete", ["duration_s": finalizationSeconds, "final_rows": final.count,
                "has_hangul": ko, "has_latin_word": en, "pending_from_s": saved.pendingLocalFinalizationFrom as Any? ?? NSNull(),
                "issue": saved.localFinalizationIssue?.message as Any? ?? NSNull(), "warnings": saved.transcriptionWarnings])
            XCTAssertNil(saved.pendingLocalFinalizationFrom, saved.localFinalizationIssue?.message ?? "")
            XCTAssertTrue(saved.transcriptionWarnings.isEmpty, saved.transcriptionWarnings.joined(separator: ", "))
            XCTAssertFalse(final.isEmpty)
            XCTAssertLessThanOrEqual(observation.first ?? .infinity, limits.maxFirstCaptionSeconds)
            if seconds * rate >= schedule.period { XCTAssertTrue(ko && en, "Expected Korean and English text in the stored final revision") }
        }
        heartbeat.cancel()
        do { try await heartbeat.value } catch is CancellationError { }
        for asset in stopped.audioFiles where asset.source == .microphone || asset.source == .system {
            let file = try AVAudioFile(forReading: store.audioURL(recordingID: id, asset: asset), commonFormat: .pcmFormatFloat32, interleaved: false)
            let audit = try schedule.audit(file, source: asset.source, expected: seconds * rate)
            try log.event("original_verified", ["source": asset.source.rawValue, "caf_frames": file.length,
                "caf_duration_s": Double(file.length) / file.processingFormat.sampleRate, "manifest_duration_s": asset.duration,
                "expected_frames": seconds * rate, "missing_frames": audit.missing, "mismatching_frames": audit.mismatch,
                "trailing_frames": audit.extra, "nonzero_trailing_frames": audit.nonzeroExtra,
                "scheduled_pcm_sha256": audit.expectedHash, "original_payload_sha256": audit.actualHash])
            XCTAssertEqual(audit.expectedHash, audit.actualHash)
            XCTAssertEqual(audit.missing, 0); XCTAssertEqual(audit.mismatch, 0); XCTAssertEqual(audit.nonzeroExtra, 0)
            XCTAssertEqual(asset.duration, Double(file.length) / Double(rate), accuracy: 0.0001)
        }
        try log.event("audit_complete", ["capture_kind": "paced_fixture_pcm_two_tracks"])
    }
}

private let rate = 16_000, packetFrames = 4_000

private struct SpeechSchedule: Sendable {
    let ko: [Float], en: [Float]
    let koHash: String, enHash: String
    var englishStart: Int { ko.count + rate }
    var period: Int { englishStart + en.count + 3 * rate }

    init(korean: URL, english: URL) throws {
        func clip(_ url: URL) throws -> ([Float], String) {
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            guard file.processingFormat.sampleRate == Double(rate), file.processingFormat.channelCount == 1,
                  (1...Int64(rate * 600)).contains(file.length) else { throw CaptureFailure("Expected 16 kHz mono fixture, at most 10 minutes") }
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length)))
            try file.read(into: buffer)
            let frames = Array(UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData?[0]), count: Int(buffer.frameLength)))
            guard frames.count == file.length, frames.allSatisfy(\.isFinite), frames.contains(where: { $0 != 0 }) else {
                throw CaptureFailure("Empty, incomplete, or non-finite speech fixture")
            }
            let digest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
            return (frames, digest)
        }
        (ko, koHash) = try clip(korean); (en, enHash) = try clip(english)
    }

    func packet(_ source: AudioSource, start: Int, count: Int, format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(count)))
        buffer.frameLength = UInt32(count)
        let dest = buffer.floatChannelData![0]
        dest.initialize(repeating: 0, count: count)
        let speech = source == .microphone ? ko : en
        let onset = source == .microphone ? 0 : englishStart
        var index = 0
        while index < count {
            let position = (start + index) % period
            let length = min(count - index, period - position)
            let first = max(position, onset), last = min(position + length, onset + speech.count)
            if first < last {
                speech.withUnsafeBufferPointer { samples in
                    dest.advanced(by: index + first - position).update(from: samples.baseAddress!.advanced(by: first - onset), count: last - first)
                }
            }
            index += length
        }
        return buffer
    }

    struct Audit {
        var missing = 0, mismatch = 0, extra = 0, nonzeroExtra = 0
        var expectedHash = "", actualHash = ""
    }
    func audit(_ file: AVAudioFile, source: AudioSource, expected: Int) throws -> Audit {
        guard file.processingFormat.sampleRate == Double(rate), file.processingFormat.channelCount == 1 else { throw CaptureFailure("Unexpected original format") }
        let block = 16_384
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(block)))
        var result = Audit(missing: max(0, expected - Int(file.length)), extra: max(0, Int(file.length) - expected))
        var scheduledHash = SHA256(), payloadHash = SHA256()
        var offset = 0
        while offset < file.length {
            try file.read(into: buffer, frameCount: UInt32(min(block, Int(file.length) - offset)))
            let length = Int(buffer.frameLength)
            guard length > 0 else { throw CaptureFailure("Premature EOF reading original") }
            let captured = buffer.floatChannelData![0]
            let count = max(0, min(length, expected - offset))
            if count > 0 {
                let reference = try packet(source, start: offset, count: count, format: file.processingFormat)
                let samples = reference.floatChannelData![0]
                let bytes = count * MemoryLayout<Float>.size
                scheduledHash.update(bufferPointer: UnsafeRawBufferPointer(start: samples, count: bytes))
                payloadHash.update(bufferPointer: UnsafeRawBufferPointer(start: captured, count: bytes))
                if memcmp(captured, samples, bytes) != 0 {
                    for i in 0..<count where captured[i].bitPattern != samples[i].bitPattern { result.mismatch += 1 }
                }
            }
            for i in count..<length where captured[i] != 0 { result.nonzeroExtra += 1 }
            offset += length
        }
        // Missing samples belong in the reference digest even when the original was truncated.
        while offset < expected {
            let count = min(block, expected - offset)
            let reference = try packet(source, start: offset, count: count, format: file.processingFormat)
            scheduledHash.update(bufferPointer: UnsafeRawBufferPointer(start: reference.floatChannelData![0], count: count * MemoryLayout<Float>.size))
            offset += count
        }
        result.expectedHash = scheduledHash.finalize().map { String(format: "%02x", $0) }.joined()
        result.actualHash = payloadHash.finalize().map { String(format: "%02x", $0) }.joined()
        return result
    }
}

private struct FeedMetrics {
    var submitted = 0, maxLate = 0.0, lagEpisodes = 0
    var returned: [AudioSource: Int] = [:], discontinuous: [AudioSource: Int] = [:]
    var maxBacklog: [AudioSource: Int] = [:]
    var errors: [String] = []
    mutating func delivered(_ chunk: CapturedAudioChunk) {
        let start = Int((chunk.start * Double(rate)).rounded())
        discontinuous[chunk.source, default: 0] += abs(start - returned[chunk.source, default: 0])
        returned[chunk.source] = start + chunk.samples.count
    }
}

@MainActor
private final class CaptionMetrics {
    var phase = "recording_sample"
    var epoch = 0.0, updates = 0, rows = 0, latestEnd = 0.0, latestArrivalLag = 0.0, maxArrivalLag = 0.0
    var first: Double?
    var visibleEnd = 0.0
    func record(_ values: [TranscriptSegment], elapsed: Double) {
        updates += 1; rows = values.count
        visibleEnd = values.lazy.map(\.end).max() ?? 0
        guard !values.isEmpty else { return }
        if first == nil { first = elapsed }
        if visibleEnd > latestEnd {
            latestEnd = visibleEnd
            latestArrivalLag = elapsed - visibleEnd
            maxArrivalLag = max(maxArrivalLag, latestArrivalLag)
        }
    }
    var metrics: [String: Any] {
        ["caption_publications": updates, "visible_rows": rows, "first_visible_wall_s": first as Any? ?? NSNull(),
         "latest_visible_end_s": visibleEnd, "latest_advancing_caption_end_s": latestEnd, "last_advancing_caption_arrival_minus_end_s": first == nil ? NSNull() as Any : latestArrivalLag,
         "max_advancing_caption_arrival_minus_end_s": first == nil ? NSNull() as Any : maxArrivalLag]
    }
}

// Pre-registered M5 Pro / public FLEURS acceptance limits for this trial.
private struct EnduranceLimits: Encodable {
    let maximumHeartbeatSeconds = 5
    let maxFeedOverrunSeconds = 2.0
    let maxClockDivergenceSeconds = 1.0
    let maxPacketLatenessSeconds = 1.0
    let allowedLagEpisodes = 0
    let maxReaderBacklogSeconds = 8.0
    let maxFinalUndeliveredSeconds = 2.0
    let maxFirstCaptionSeconds = 10.0
    let maxAdvancingCaptionArrivalLagSeconds = 12.0
    let captionStallCheckStartsSeconds = 20.0
    let maxLatestCaptionAgeSeconds = 20.0
    let maxCheckpointLagSeconds = 6.0
    let maxFinalizationSeconds = 30.0
    let maxProcessPeakRSSBytes: Int64 = 4 * 1024 * 1024 * 1024
    let rssGrowthMinimumRunSeconds = 180
    let rssWarmupSeconds = 60
    let maxPostwarmRSSGrowthBytes: Int64 = 256 * 1024 * 1024
}

private final class EnduranceLog {
    let handle: FileHandle
    let limits: EnduranceLimits
    init(run: URL, limits: EnduranceLimits) throws {
        self.limits = limits
        let url = run.appendingPathComponent("events.jsonl")
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
    }
    deinit { try? handle.close() }
    @discardableResult func event(_ stage: String, _ values: [String: Any]) throws -> Int64 {
        var record = values
        record["event"] = stage; record["unix_s"] = Date().timeIntervalSince1970
        record["host_s"] = CaptureAudioIO.hostTime; record["pid"] = getpid()
        var usage = rusage(), task = proc_taskinfo()
        guard getrusage(RUSAGE_SELF, &usage) == 0,
              proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &task, Int32(MemoryLayout.size(ofValue: task))) == MemoryLayout.size(ofValue: task) else {
            throw CaptureFailure("Could not read benchmark process metrics")
        }
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        record["process_cpu_user_s"] = seconds(usage.ru_utime); record["process_cpu_system_s"] = seconds(usage.ru_stime)
        record["process_rss_bytes"] = task.pti_resident_size; record["process_max_rss_bytes"] = usage.ru_maxrss
        var bytes = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]); bytes.append(10)
        try handle.write(contentsOf: bytes)
        XCTAssertLessThanOrEqual(Int64(usage.ru_maxrss), limits.maxProcessPeakRSSBytes, stage)
        return Int64(task.pti_resident_size)
    }
}
