@preconcurrency import AVFoundation

/// Plays the audio being captioned (after channel selection and gain) on the Mac's current sound
/// output, so an operator can listen on headphones. Fed from the capture threads.
nonisolated final class MonitorPlayer: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private let rate: Double = 48_000
    private let capacity = 48_000                  // one second of audio
    private var ring: [Float]
    private var readIndex = 0
    private var writeIndex = 0
    private var available = 0
    private var enabled = false
    private var resamplePosition: Double = 0      // for sources that aren't 48 kHz
    private var lastSample: Float = 0
    private var configurationObserver: NSObjectProtocol?

    init() {
        ring = [Float](repeating: 0, count: capacity)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            let count = Int(frameCount)
            guard let self else {
                for buffer in buffers { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
                return noErr
            }
            self.lock.lock()
            for i in 0..<count {
                var sample: Float = 0
                if self.available > 0 {
                    sample = self.ring[self.readIndex]
                    self.readIndex = (self.readIndex + 1) % self.capacity
                    self.available -= 1
                }
                for buffer in buffers {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[i] = sample
                }
            }
            self.lock.unlock()
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        // Follow the Mac's sound output if it changes (headphones plugged in, etc.).
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, self.lock.withLock({ self.enabled }) else { return }
            try? self.engine.start()
        }
    }

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        engine.stop()
    }

    /// 0…1
    func setVolume(_ value: Float) { engine.mainMixerNode.outputVolume = max(0, min(1, value)) }

    func setEnabled(_ value: Bool) {
        lock.withLock {
            enabled = value
            available = 0
            readIndex = writeIndex
        }
        if value {
            if !engine.isRunning { try? engine.start() }
        } else if engine.isRunning {
            engine.stop()          // release the sound output when nobody's listening
        }
    }

    /// Adds mono samples (−1…1) at `sampleRate`.
    func push(_ samples: UnsafePointer<Float>, count: Int, sampleRate: Double) {
        guard count > 0, sampleRate > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        guard enabled else { return }

        func write(_ value: Float) {
            ring[writeIndex] = value
            writeIndex = (writeIndex + 1) % capacity
            if available < capacity { available += 1 } else { readIndex = (readIndex + 1) % capacity }
        }

        if sampleRate == rate {
            for i in 0..<count { write(samples[i]) }
        } else {
            // Simple linear resampling; fine for monitoring.
            let step = sampleRate / rate
            var position = resamplePosition
            while position < Double(count) {
                let index = Int(position)
                let fraction = Float(position - Double(index))
                let a = index == 0 ? lastSample : samples[index - 1]
                let b = samples[index]
                write(a + (b - a) * fraction)
                position += step
            }
            resamplePosition = position - Double(count)
            lastSample = samples[count - 1]
        }

        // Keep the monitor close to live: never more than ~150 ms queued.
        let maxQueued = 7_200
        if available > maxQueued {
            readIndex = (readIndex + available - maxQueued) % capacity
            available = maxQueued
        }
    }
}
