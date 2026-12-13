import AVFoundation
import AudioToolbox

enum CaptureError: LocalizedError {
    case deviceSelectFailed(OSStatus)
    case noInput
    case formatFailed

    var errorDescription: String? {
        switch self {
        case .deviceSelectFailed(let s): return "Couldn't select that audio device (error \(s))."
        case .noInput: return "The selected device isn't providing any audio."
        case .formatFailed: return "Couldn't set up audio conversion."
        }
    }
}

/// Pulls audio from one channel (or a mix) of any Core Audio input device,
/// converts it to the format the speech engine wants, and hands buffers off.
/// Runs off the main actor: the tap callback fires on a real-time audio thread.
nonisolated final class AudioCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var monoFormat: AVAudioFormat?
    private var targetFormat: AVAudioFormat?
    private var channel = -1          // 0-based channel index, or -1 to mix all channels
    private var gain: Float = 1

    var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?
    var monitor: MonitorPlayer?

    func setGain(_ value: Float) { gain = value }

    func start(deviceID: AudioDeviceID?, channel: Int, gain: Float, targetFormat: AVAudioFormat) throws {
        stop()
        self.channel = channel
        self.gain = gain
        self.targetFormat = targetFormat

        inputInUse = true
        let input = engine.inputNode
        if let deviceID, let unit = input.audioUnit {
            var dev = deviceID
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                              kAudioUnitScope_Global, 0, &dev,
                                              UInt32(MemoryLayout<AudioDeviceID>.size))
            guard status == noErr else { throw CaptureError.deviceSelectFailed(status) }
        }

        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else { throw CaptureError.noInput }
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hwFormat.sampleRate,
                                       channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: mono, to: targetFormat) else { throw CaptureError.formatFailed }
        monoFormat = mono
        converter = conv

        input.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    /// Touching the input node makes macOS ask for microphone access, so stop() leaves it alone
    /// unless this capture was actually used (e.g. not when a DeckLink direct input was).
    private var inputInUse = false

    func stop() {
        guard inputInUse else { return }
        inputInUse = false
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        engine.reset()
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard let mono = monoFormat, let converter, let target = targetFormat,
              let src = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let chCount = Int(buffer.format.channelCount)
        guard frames > 0,
              let monoBuf = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(frames)),
              let dst = monoBuf.floatChannelData?[0] else { return }
        monoBuf.frameLength = AVAudioFrameCount(frames)

        // Pick one channel (typical for a mixer feed / Dante channel) or average them all.
        var sumSquares: Float = 0
        let g = gain
        if channel >= 0 && channel < chCount {
            let s = src[channel]
            for i in 0..<frames {
                let v = max(-1, min(1, s[i] * g))
                dst[i] = v
                sumSquares += v * v
            }
        } else {
            let scale = g / Float(chCount)
            for i in 0..<frames {
                var v: Float = 0
                for c in 0..<chCount { v += src[c][i] }
                v = max(-1, min(1, v * scale))
                dst[i] = v
                sumSquares += v * v
            }
        }
        onLevel?(sqrt(sumSquares / Float(frames)))
        monitor?.push(dst, count: frames, sampleRate: mono.sampleRate)

        // Resample / convert to the speech engine's preferred format.
        let capacity = AVAudioFrameCount(Double(frames) * target.sampleRate / mono.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return monoBuf
        }
        if status != .error, out.frameLength > 0 {
            onBuffer?(out)
        }
    }
}
