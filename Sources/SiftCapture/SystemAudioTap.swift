import AVFoundation
import CoreAudio
import Foundation

/// HAL owns the callback's samples only until it returns. One serial producer acquires buffers
/// in ring order. The serial capture queue releases them in that same order after writing.
final class TapPCMReceiver: @unchecked Sendable {
    private let buffers: [AVAudioPCMBuffer]
    private let slots: DispatchSemaphore
    private let pipeline: CaptureAudioIO
    private let capacity: UInt32
    private let sampleRate: Double
    private let bytesPerFrame: UInt32
    private let channelsPerBuffer: UInt32
    private let planeCount: Int
    private var nextSlot = 0
    private var accepting: Bool

    init(format: AVAudioFormat, capacity nominal: UInt32, variableMaximum: UInt32 = 0,
         slotCount: Int = 24, initiallyAccepting: Bool = true, pipeline: CaptureAudioIO) throws {
        let capacity = max(nominal, variableMaximum)
        try format.requireWritablePCM()
        guard (1...65_536).contains(capacity), (1...24).contains(slotCount) else {
            throw CaptureFailure("시스템 오디오 입력 버퍼 크기를 지원하지 않습니다.")
        }
        self.capacity = capacity
        self.accepting = initiallyAccepting
        self.pipeline = pipeline
        sampleRate = format.sampleRate
        bytesPerFrame = format.streamDescription.pointee.mBytesPerFrame
        channelsPerBuffer = format.isInterleaved ? format.channelCount : 1
        planeCount = format.isInterleaved ? 1 : Int(format.channelCount)
        slots = DispatchSemaphore(value: slotCount)
        buffers = try (0..<slotCount).map { _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                throw CaptureFailure("시스템 오디오 입력 버퍼를 만들 수 없습니다.")
            }
            return buffer
        }
    }

    func receive(_ list: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp) {
        guard accepting else { return }
        let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let first = input.first, first.mDataByteSize > 0 else { return }
        let bytes = first.mDataByteSize
        guard bytesPerFrame > 0, bytes.isMultiple(of: bytesPerFrame), input.count == planeCount else {
            return fail("시스템 오디오 채널 형식이 변경되어 녹음을 중단했습니다.")
        }
        let frames = bytes / bytesPerFrame
        guard frames <= capacity, input.allSatisfy({ $0.mNumberChannels == channelsPerBuffer && $0.mDataByteSize == bytes && $0.mData != nil }) else {
            return fail("시스템 오디오 입력 버퍼의 형식이나 크기가 변경되어 녹음을 중단했습니다.")
        }
        let duration = Double(frames) / sampleRate
        let host = time.mFlags.contains(.hostTimeValid)
            ? AVAudioTime.seconds(forHostTime: time.mHostTime)
            : CaptureAudioIO.hostTime - duration
        guard pipeline.acceptsPacket(at: host, duration: duration) else { return }
        guard slots.wait(timeout: .now()) == .success else {
            return fail("시스템 오디오 입력을 저장하는 속도가 부족해 녹음을 중단했습니다. 앞부분은 보존됩니다.")
        }
        let buffer = buffers[nextSlot]
        nextSlot = (nextSlot + 1) % buffers.count
        buffer.frameLength = frames
        let output = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        for i in input.indices {
            memcpy(output[i].mData!, input[i].mData!, Int(bytes))
        }
        pipeline.queue.async { [slots, pipeline] in
            defer { slots.signal() }
            pipeline.acceptTap(buffer, host: host)
        }
    }

    /// Called on the same serial queue as receive. An incomplete HAL start never delivers PCM.
    func startDelivery() { accepting = true }
    func stopDelivery() { accepting = false }

    private func fail(_ message: String) {
        accepting = false
        pipeline.queue.async { [pipeline] in pipeline.fail(message) }
    }
}

/// Each successful acquisition registers its matching release. A failed operation retains the
/// resource and the objects it depends on. Access is confined to the tap's control queue.
struct TapCleanup {
    private var actions: [(name: String, release: () -> OSStatus)] = []

    mutating func own(_ name: String, release: @escaping () -> OSStatus) {
        actions.append((name, release))
    }

    mutating func release() -> String? {
        while let action = actions.last {
            let status = action.release()
            // A disconnected or reset HAL can have removed this object already.
            guard status == noErr || status == kAudioHardwareBadObjectError || status == kAudioHardwareBadDeviceError else {
                return "\(action.name) 실패 (OSStatus \(status))."
            }
            actions.removeLast()
        }
        return nil
    }
}

protocol SystemTapHardware: AnyObject, Sendable {
    @available(macOS 14.4, *)
    func create(_ pipeline: CaptureAudioIO, check: () throws -> Void) throws
    func tearDown() -> String?
}

final class SystemAudioTap: Sendable {
    private let calls: AudioDeviceCall
    private let hardware: any SystemTapHardware
    private let startupTimeout: DispatchTimeInterval

    init(hardware: (any SystemTapHardware)? = nil, startupTimeout: DispatchTimeInterval = .seconds(15)) {
        let calls = AudioDeviceCall(label: "Sift.capture.system-tap-control",
                                    busyMessage: "이전 시스템 오디오 요청이 아직 macOS에서 응답하지 않았습니다. 잠시 후 다시 시도해 주세요.")
        self.calls = calls
        self.hardware = hardware ?? CoreAudioTapHardware(control: calls.queue)
        self.startupTimeout = startupTimeout
    }

    deinit {
        calls.queue.async { [hardware] in _ = hardware.tearDown() }
    }

    @available(macOS 14.4, *)
    func start(_ pipeline: CaptureAudioIO) async throws {
        try await calls.perform(timeout: startupTimeout,
                                message: "시스템 오디오 입력 준비 시간이 초과되었습니다. 시스템 설정에서 오디오 녹음 권한을 확인한 후 다시 시도해 주세요.") { [hardware] check in
            try hardware.create(pipeline, check: check)
        } rollbackIfLate: { [hardware] in
            _ = hardware.tearDown()
        }
    }

    func stop() async -> String? {
        do {
            try await calls.perform(timeout: .seconds(3), message: "macOS가 시스템 오디오 해제 요청에 응답하지 않았습니다.", cancellable: false) { [hardware] _ in
                for attempt in 1...3 {
                    guard let error = hardware.tearDown() else { return }
                    if attempt == 3 { throw CaptureFailure(error) }
                    Thread.sleep(forTimeInterval: 0.075)
                }
            } rollbackIfLate: { [hardware] in _ = hardware.tearDown() }
            return nil
        } catch { return error.localizedDescription }
    }
}

/// HAL lifecycle and property notifications run on control. Audio is copied on ioQueue.
private final class CoreAudioTapHardware: SystemTapHardware, @unchecked Sendable {
    private let control: DispatchQueue
    private let ioQueue = DispatchQueue(label: "Sift.capture.system-tap-input", qos: .userInteractive)
    private var cleanup = TapCleanup()
    private var receiver: TapPCMReceiver?

    init(control: DispatchQueue) { self.control = control }

    @available(macOS 14.4, *)
    func create(_ pipeline: CaptureAudioIO, check: () throws -> Void) throws {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var pid = getpid()
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var processKey = Self.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        try Self.check(AudioObjectGetPropertyData(system, &processKey, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process),
                       "Sift 오디오 프로세스 확인")
        guard process != kAudioObjectUnknown else { throw CaptureFailure("Sift의 재생 소리를 제외할 수 없습니다.") }
        try check()
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [process])
        description.name = "Sift System Audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateProcessTap(description, &tap), "시스템 오디오 입력 생성", access: true)

        cleanup.own("오디오 탭 해제") { [tap] in AudioHardwareDestroyProcessTap(tap) }
        try check()
        let device: [String: Any] = [
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceNameKey: "Sift System Audio",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
            // Waiting for a process to play would delay mixed capture during initial silence.
            kAudioAggregateDeviceTapAutoStartKey: false
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateAggregateDevice(device as CFDictionary, &aggregate), "시스템 오디오 장치 생성", access: true)
        cleanup.own("오디오 장치 해제") { [aggregate] in AudioHardwareDestroyAggregateDevice(aggregate) }
        try check()
        let stream = try inputStream(aggregate)
        let format = try Self.streamFormat(stream)
        let bufferSize = try Self.property(aggregate, selector: kAudioDevicePropertyBufferFrameSize, initial: UInt32(0))
        var variableKey = Self.address(kAudioDevicePropertyUsesVariableBufferFrameSizes)
        let maximum = AudioObjectHasProperty(aggregate, &variableKey)
            ? try Self.property(aggregate, selector: variableKey.mSelector, initial: UInt32(0)) : 0
        let receiver = try TapPCMReceiver(format: format, capacity: max(4096, bufferSize),
                                          variableMaximum: maximum, initiallyAccepting: false, pipeline: pipeline)
        self.receiver = receiver
        try check()
        var ioProc: AudioDeviceIOProcID?
        try Self.check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, ioQueue) { _, input, inputTime, _, _ in
            receiver.receive(input, at: inputTime.pointee)
        }, "시스템 오디오 수신기 등록", access: true)
        guard let ioProc else { throw CaptureFailure("시스템 오디오 수신기를 등록할 수 없습니다.") }
        cleanup.own("오디오 수신기 해제") { [aggregate] in AudioDeviceDestroyIOProcID(aggregate, ioProc) }
        try check()
        // Stop explicitly if the HAL loses the aggregate or changes the format underneath the writer.
        let id = aggregate
        try observe(id, selector: kAudioDevicePropertyDeviceIsAlive) { [weak self] in
            guard self?.receiver != nil else { return }
            if (try? Self.property(id, selector: kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0))) != 1 {
                pipeline.queue.async { pipeline.fail("시스템 오디오 장치 연결이 끊어졌습니다.") }
            }
        }
        try observe(stream, selector: kAudioStreamPropertyVirtualFormat) { [weak self] in
            guard self?.receiver != nil else { return }
            if (try? Self.streamFormat(stream)) != format {
                pipeline.queue.async { pipeline.fail("시스템 오디오 장치 형식이 변경되어 녹음을 중단했습니다.") }
            }
        }
        try check()
        try Self.check(AudioDeviceStart(aggregate, ioProc), "시스템 오디오 녹음 시작", access: true)
        cleanup.own("시스템 오디오 녹음 중지") { [aggregate] in AudioDeviceStop(aggregate, ioProc) }
        try check()
        ioQueue.sync { receiver.startDelivery() }
    }

    private func inputStream(_ aggregate: AudioObjectID) throws -> AudioObjectID {
        var key = Self.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        try Self.check(AudioObjectGetPropertyDataSize(aggregate, &key, 0, nil, &size), "시스템 오디오 입력 스트림 확인")
        guard size == MemoryLayout<AudioObjectID>.size else {
            throw CaptureFailure("시스템 오디오 장치에서 단일 입력 스트림을 찾을 수 없습니다.")
        }
        var stream = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioObjectGetPropertyData(aggregate, &key, 0, nil, &size, &stream), "시스템 오디오 입력 스트림 조회")
        return stream
    }

    private static func streamFormat(_ id: AudioObjectID) throws -> AVAudioFormat {
        var format = try property(id, selector: kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
        guard format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate > 0, format.mChannelsPerFrame == 2,
              let audioFormat = AVAudioFormat(streamDescription: &format) else {
            throw CaptureFailure("시스템 오디오 장치에서 스테레오 PCM을 받을 수 없습니다.")
        }
        return audioFormat
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func property<T>(_ id: AudioObjectID, selector: AudioObjectPropertySelector, initial: T) throws -> T {
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        var key = address(selector)
        let status = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(id, &key, 0, nil, &size, bytes.baseAddress!)
        }
        try check(status, "시스템 오디오 장치 속성 조회")
        guard size == MemoryLayout<T>.size else { throw CaptureFailure("시스템 오디오 장치 속성의 크기가 잘못되었습니다.") }
        return value
    }

    private func observe(_ id: AudioObjectID, selector: AudioObjectPropertySelector,
                         onChange: @escaping @Sendable () -> Void) throws {
        var key = Self.address(selector)
        let listener: AudioObjectPropertyListenerBlock = { _, _ in onChange() }
        try Self.check(AudioObjectAddPropertyListenerBlock(id, &key, control, listener), "시스템 오디오 변경 감시")
        cleanup.own("장치 변경 감시 해제") { [control, key] in
            var address = key
            return AudioObjectRemovePropertyListenerBlock(id, &address, control, listener)
        }
    }

    func tearDown() -> String? {
        if let receiver {
            ioQueue.sync { receiver.stopDelivery() }
            self.receiver = nil
        }
        return cleanup.release()
    }

    private static func check(_ status: OSStatus, _ action: String, access: Bool = false) throws {
        guard status == noErr else {
            let permission = access ? " 시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 녹음에서 ‘시스템 오디오 녹음만’에 Sift를 허용해 주세요." : ""
            throw CaptureFailure("\(action) 실패 (OSStatus \(status)).\(permission)")
        }
    }
}
