@preconcurrency import AVFoundation
import Network

/// Hears what a Timeshift Player on this Mac is playing out. The Player shares its audio on
/// 127.0.0.1:8762: a 16-byte header ("TSAU", version, sample rate, channel count as little-endian
/// UInt32s), then interleaved little-endian Int32 samples while it plays.
/// Reconnects on its own if the Player isn't open yet or is restarted.
nonisolated final class TimeshiftAudioCapture: @unchecked Sendable {
    static let port: UInt16 = 8762
    /// The Player sends SDI channels 1–8.
    static let channelCount = 8

    private let queue = DispatchQueue(label: "livecaptions.timeshift-audio")
    private var connection: NWConnection?
    private var running = false
    private var converter: AVAudioConverter?
    private var monoFormat: AVAudioFormat?
    private var targetFormat: AVAudioFormat?
    private var channel = -1          // 0-based, or -1 to mix all channels
    private var gain: Float = 1
    private var buffer = Data()
    private var streamChannels = 0    // from the header; 0 until it arrives
    private var connected = false

    var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?
    var onStatus: (@Sendable (String) -> Void)?
    var monitor: MonitorPlayer?

    func setGain(_ value: Float) { gain = value }

    func start(channel: Int, gain: Float, targetFormat: AVAudioFormat) throws {
        stop()
        self.channel = channel
        self.gain = gain
        self.targetFormat = targetFormat
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: mono, to: targetFormat) else { throw DeckLinkCaptureError.formatFailed }
        monoFormat = mono
        converter = conv
        queue.sync { running = true }
        queue.async { self.connect() }
    }

    func stop() {
        queue.sync {
            running = false
            connection?.cancel()
            connection = nil
            connected = false
        }
    }

    // MARK: Private (queue)

    private func connect() {
        guard running else { return }
        buffer = Data()
        streamChannels = 0
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Self.port)!, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.connected = true
                self.onStatus?("Connected to Timeshift Player")
                self.receive(on: connection)
            case .waiting, .failed:
                self.retry(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func retry(_ old: NWConnection) {
        guard running, connection === old else { return }
        old.cancel()
        connection = nil
        if connected { onStatus?("Timeshift Player stopped sharing audio. Waiting for it…") }
        else { onStatus?("Waiting for Timeshift Player on this Mac. Open it and turn on Settings → Companion → Live Captions.") }
        connected = false
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.connect() }
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, self.connection === connection else { return }
            if let data, !data.isEmpty { self.consume(data) }
            if isComplete || error != nil {
                self.retry(connection)
            } else {
                self.receive(on: connection)
            }
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        if streamChannels == 0 {
            guard buffer.count >= 16 else { return }
            let header = [UInt8](buffer.prefix(16))
            let word: (Int) -> UInt32 = { offset in
                UInt32(header[offset]) | UInt32(header[offset + 1]) << 8 | UInt32(header[offset + 2]) << 16 | UInt32(header[offset + 3]) << 24
            }
            guard header[0..<4] == [0x54, 0x53, 0x41, 0x55], word(8) == 48_000, (1...64).contains(word(12)) else {
                onStatus?("Something other than Timeshift Player is using port \(Self.port).")
                connection?.cancel()
                return
            }
            streamChannels = Int(word(12))
            buffer.removeFirst(16)
        }
        let frameBytes = streamChannels * 4
        let frames = buffer.count / frameBytes
        guard frames > 0 else { return }
        let byteCount = frames * frameBytes
        let chunk = buffer.prefix(byteCount)
        buffer.removeFirst(byteCount)
        // Copy into an Int32 array (network data isn't guaranteed to be 4-byte aligned).
        var samples = [Int32](repeating: 0, count: frames * streamChannels)
        _ = samples.withUnsafeMutableBytes { chunk.copyBytes(to: $0) }
        samples.withUnsafeBufferPointer { process($0, frames: frames, channels: streamChannels) }
    }

    /// Same conversion as the DeckLink input: one channel (or a mix) to mono, then to the speech format.
    private func process(_ audio: UnsafeBufferPointer<Int32>, frames: Int, channels: Int) {
        guard let mono = monoFormat, let converter, let target = targetFormat,
              let monoBuf = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(frames)),
              let dst = monoBuf.floatChannelData?[0] else { return }
        monoBuf.frameLength = AVAudioFrameCount(frames)

        let scale = gain / 2_147_483_648
        var sumSquares: Float = 0
        if channel >= 0 && channel < channels {
            for i in 0..<frames {
                let v = max(-1, min(1, Float(Int32(littleEndian: audio[i * channels + channel])) * scale))
                dst[i] = v
                sumSquares += v * v
            }
        } else {
            let mixScale = scale / Float(channels)
            for i in 0..<frames {
                var acc: Float = 0
                let base = i * channels
                for c in 0..<channels { acc += Float(Int32(littleEndian: audio[base + c])) }
                let v = max(-1, min(1, acc * mixScale))
                dst[i] = v
                sumSquares += v * v
            }
        }
        onLevel?(sqrt(sumSquares / Float(frames)))
        monitor?.push(dst, count: frames, sampleRate: mono.sampleRate)

        let capacity = AVAudioFrameCount(Double(frames) * target.sampleRate / mono.sampleRate) + 64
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
