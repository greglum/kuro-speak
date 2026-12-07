@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

struct CapturedAudioBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

@MainActor
final class MacAudioCapture {
    struct CaptureSession {
        let format: AVAudioFormat
        let buffers: AsyncStream<CapturedAudioBuffer>
        let usedPreferredDevice: Bool
    }

    struct CaptureStopResult: Sendable, Equatable {
        let hadOverflow: Bool
        let wasActive: Bool
        let totalFrames: Int64
    }

    private var engine: AVAudioEngine?
    private var engineID: UUID?
    private var format: AVAudioFormat?
    private var configurationObserver: (any NSObjectProtocol)?
    private var sink: PCMStreamSink?

    var onInterruption: (@MainActor () -> Void)?
    var currentLevel: Float { sink?.latestLevel ?? 0 }
    var isActive: Bool { format != nil && engine?.isRunning == true }

    isolated deinit {
        cancel()
    }

    // Audio callbacks run off the main actor; keeping this nonisolated avoids a Swift 6 trap.
    private nonisolated func makeTapBlock(for sink: PCMStreamSink) -> AVAudioNodeTapBlock {
        { [sink] buffer, _ in
            sink.enqueue(buffer)
        }
    }

    func start(preferredDeviceUID: String? = nil) throws -> CaptureSession {
        cancel()

        let engine = AVAudioEngine()
        let id = UUID()
        let input = engine.inputNode

        var usedPreferredDevice = true
        if let preferredDeviceUID {
            if var deviceID = AudioInputDevices.audioDeviceID(forUID: preferredDeviceUID),
               let audioUnit = input.audioUnit {
                let status = AudioUnitSetProperty(
                    audioUnit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    0,
                    &deviceID,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
                if status != noErr {
                    usedPreferredDevice = false
                }
            } else {
                usedPreferredDevice = false
            }
        }

        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw DictationError.microphoneUnavailable
        }

        let (stream, continuation) = AsyncStream.makeStream(
            of: CapturedAudioBuffer.self,
            bufferingPolicy: .bufferingNewest(128)
        )
        let sessionSink = PCMStreamSink(continuation: continuation)

        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat, block: makeTapBlock(for: sessionSink))
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self, id] _ in
            Task { @MainActor [weak self] in
                self?.handleConfigurationChange(for: id)
            }
        }

        do {
            try engine.start()
            self.engine = engine
            self.engineID = id
            self.format = inputFormat
            self.sink = sessionSink
            return CaptureSession(format: inputFormat, buffers: stream, usedPreferredDevice: usedPreferredDevice)
        } catch {
            removeConfigurationObserver()
            input.removeTap(onBus: 0)
            engine.stop()
            _ = sessionSink.finish()
            self.sink = nil
            throw error
        }
    }

    func stop() -> CaptureStopResult {
        let wasActive = isActive
        tearDownEngine()
        let stats = sink?.finish() ?? (hadOverflow: false, totalFrames: 0)
        sink = nil
        return CaptureStopResult(hadOverflow: stats.hadOverflow, wasActive: wasActive, totalFrames: stats.totalFrames)
    }

    func cancel() {
        tearDownEngine()
        _ = sink?.finish()
        sink = nil
    }

    private func handleConfigurationChange(for id: UUID) {
        guard engineID == id, format != nil, engine?.isRunning != true else { return }
        onInterruption?()
    }

    private func tearDownEngine() {
        removeConfigurationObserver()
        engineID = nil
        guard let engine else { return }
        if format != nil {
            engine.inputNode.removeTap(onBus: 0)
        }
        engine.stop()
        self.engine = nil
        self.format = nil
    }

    private func removeConfigurationObserver() {
        guard let configurationObserver else { return }
        NotificationCenter.default.removeObserver(configurationObserver)
        self.configurationObserver = nil
    }
}

// The lock owns stream continuation, drop/frame counters, and RMS level across audio threads.
private final class PCMStreamSink: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<CapturedAudioBuffer>.Continuation?
    private var hadOverflow = false
    private var totalFrames: Int64 = 0
    private var _latestLevel: Float = 0

    var latestLevel: Float { lock.withLock { _latestLevel } }

    init(continuation: AsyncStream<CapturedAudioBuffer>.Continuation) {
        self.continuation = continuation
    }

    func finish() -> (hadOverflow: Bool, totalFrames: Int64) {
        lock.withLock {
            continuation?.finish()
            continuation = nil
            _latestLevel = 0
            let result = (hadOverflow: hadOverflow, totalFrames: totalFrames)
            hadOverflow = false
            totalFrames = 0
            return result
        }
    }

    func enqueue(_ buffer: AVAudioPCMBuffer) {
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0 else { return }
        guard let (copy, level) = Self.copyAndMeasure(buffer, frameCount: frameCount, channelCount: channelCount) else {
            return
        }
        lock.withLock {
            guard let continuation else { return }
            _latestLevel = level
            switch continuation.yield(CapturedAudioBuffer(buffer: copy)) {
            case .enqueued:
                totalFrames += Int64(frameCount)
            case .dropped(let old):
                hadOverflow = true
                totalFrames += Int64(frameCount) - Int64(old.buffer.frameLength)
            case .terminated:
                break
            @unknown default:
                break
            }
        }
    }

    private static func copyAndMeasure(
        _ source: AVAudioPCMBuffer,
        frameCount: Int,
        channelCount: Int
    ) -> (AVAudioPCMBuffer, Float)? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        copy.frameLength = source.frameLength
        let bufferCount = source.format.isInterleaved ? 1 : channelCount
        let samplesPerBuffer = source.format.isInterleaved ? frameCount * channelCount : frameCount
        let totalSamples = bufferCount * samplesPerBuffer
        guard totalSamples > 0 else { return nil }

        let sumSquares: Double
        if let src = source.floatChannelData, let dst = copy.floatChannelData {
            sumSquares = copyAndSum(src: src, dst: dst, bufferCount: bufferCount, samplesPerBuffer: samplesPerBuffer) {
                Double($0)
            }
        } else if let src = source.int16ChannelData, let dst = copy.int16ChannelData {
            sumSquares = copyAndSum(src: src, dst: dst, bufferCount: bufferCount, samplesPerBuffer: samplesPerBuffer) {
                Double($0) / 32768.0
            }
        } else if let src = source.int32ChannelData, let dst = copy.int32ChannelData {
            sumSquares = copyAndSum(src: src, dst: dst, bufferCount: bufferCount, samplesPerBuffer: samplesPerBuffer) {
                Double($0) / 2_147_483_648.0
            }
        } else {
            return nil
        }

        let rms = Float((sumSquares / Double(totalSamples)).squareRoot())
        let level = rms.isFinite ? min(max(rms, 0), 1) : 0
        return (copy, level)
    }

    private static func copyAndSum<Sample>(
        src: UnsafePointer<UnsafeMutablePointer<Sample>>,
        dst: UnsafePointer<UnsafeMutablePointer<Sample>>,
        bufferCount: Int,
        samplesPerBuffer: Int,
        normalize: (Sample) -> Double
    ) -> Double {
        var total = 0.0
        for bufferIndex in 0..<bufferCount {
            let srcBuf = src[bufferIndex]
            dst[bufferIndex].update(from: srcBuf, count: samplesPerBuffer)
            for sampleIndex in 0..<samplesPerBuffer {
                let value = normalize(srcBuf[sampleIndex])
                total += value * value
            }
        }
        return total
    }
}
