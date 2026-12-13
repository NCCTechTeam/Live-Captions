@preconcurrency import AVFoundation
import CoreVideo

enum DeckLinkCaptureError: LocalizedError {
    case openFailed, formatFailed
    var errorDescription: String? {
        switch self {
        case .openFailed: return "Couldn't open that DeckLink input. Is Blackmagic Desktop Video installed?"
        case .formatFailed: return "Couldn't set up audio conversion for the DeckLink."
        }
    }
}

/// Reads embedded SDI/HDMI audio straight from a DeckLink or UltraStudio through
/// Blackmagic's own API (the same way Timeshift does), instead of through macOS audio.
/// Callbacks arrive on a DeckLink thread.
nonisolated final class DeckLinkAudioCapture: NSObject, DLCaptureDelegate, @unchecked Sendable {
    private var capture: DLCapture?
    private var converter: AVAudioConverter?
    private var monoFormat: AVAudioFormat?
    private var targetFormat: AVAudioFormat?
    private var channel = -1          // 0-based, or -1 to mix all channels
    private var gain: Float = 1
    private var lastSignal: Bool?

    var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?
    var onStatus: (@Sendable (String) -> Void)?
    var monitor: MonitorPlayer?

    /// DeckLink audio capture takes 2, 8 or 16 channels.
    static func captureChannelCount(for maxChannels: Int) -> Int {
        maxChannels >= 16 ? 16 : (maxChannels >= 8 ? 8 : 2)
    }

    func setGain(_ value: Float) { gain = value }

    func start(identifier: String, channels: Int, channel: Int, gain: Float, targetFormat: AVAudioFormat) throws {
        stop()
        self.channel = channel
        self.gain = gain
        self.targetFormat = targetFormat
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: mono, to: targetFormat) else { throw DeckLinkCaptureError.formatFailed }
        monoFormat = mono
        converter = conv

        guard let cap = DLCapture(deviceIdentifier: identifier) else { throw DeckLinkCaptureError.openFailed }
        cap.delegate = self
        try cap.start(withAudioChannels: Self.captureChannelCount(for: channels))
        capture = cap
    }

    func stop() {
        capture?.stop()
        capture?.delegate = nil
        capture = nil
        lastSignal = nil
    }

    // MARK: DLCaptureDelegate

    func captureDidChangeFormat(_ format: DLVideoFormat) {
        onStatus?("DeckLink input: \(format.name)")
    }

    func captureDidReportError(_ message: String) {
        onStatus?(message)
    }

    func captureDidReceiveFrame(_ pixelBuffer: CVPixelBuffer, hasSignal: Bool, timecode: String?,
                                audio: UnsafePointer<Int32>?, audioSampleFrames: Int, audioChannels: Int) {
        if hasSignal != lastSignal {
            let previous = lastSignal
            lastSignal = hasSignal
            if !hasSignal {
                onStatus?("No video signal on this DeckLink input. Check the cable, and the input connector in Desktop Video Setup.")
            } else if previous == false {
                onStatus?("DeckLink signal restored")
            }
        }
        guard let audio, audioSampleFrames > 0, audioChannels > 0,
              let mono = monoFormat, let converter, let target = targetFormat,
              let monoBuf = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(audioSampleFrames)),
              let dst = monoBuf.floatChannelData?[0] else { return }
        monoBuf.frameLength = AVAudioFrameCount(audioSampleFrames)

        let scale = gain / 2_147_483_648
        var sumSquares: Float = 0
        if channel >= 0 && channel < audioChannels {
            for i in 0..<audioSampleFrames {
                let v = max(-1, min(1, Float(audio[i * audioChannels + channel]) * scale))
                dst[i] = v
                sumSquares += v * v
            }
        } else {
            let mixScale = scale / Float(audioChannels)
            for i in 0..<audioSampleFrames {
                var acc: Float = 0
                let base = i * audioChannels
                for c in 0..<audioChannels { acc += Float(audio[base + c]) }
                let v = max(-1, min(1, acc * mixScale))
                dst[i] = v
                sumSquares += v * v
            }
        }
        onLevel?(sqrt(sumSquares / Float(audioSampleFrames)))
        monitor?.push(dst, count: audioSampleFrames, sampleRate: mono.sampleRate)

        let capacity = AVAudioFrameCount(Double(audioSampleFrames) * target.sampleRate / mono.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied { inputStatus.pointee = .noDataNow; return nil }
            supplied = true
            inputStatus.pointee = .haveData
            return monoBuf
        }
        if status != .error, out.frameLength > 0 { onBuffer?(out) }
    }
}
