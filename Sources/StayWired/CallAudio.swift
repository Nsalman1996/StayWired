import AVFoundation

/// Plays the caller and captures the microphone, both as 16 kHz mono 16-bit PCM. Nothing is stored.
final class CallAudio {
    private static let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private static let playback = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    private static let maxQueuedFrames = 16000 / 4

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let lock = NSLock()
    private var queuedFrames = 0
    private var isStarted = false
    private var leftover = Data()
    private var callerPeak: Int16 = 0
    private var voicePeak: Int16 = 0

    func start(send: @escaping (Data) -> Void) throws {
        guard !isStarted else { return }
        isStarted = true
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.playback)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, let converter = AVAudioConverter(from: format, to: Self.wire) else {
            throw CoreAudioError(what: "Opening the microphone", status: -1)
        }
        input.installTap(onBus: 0, bufferSize: 960, format: format) { [weak self] buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / format.sampleRate) + 32
            guard let self, let out = AVAudioPCMBuffer(pcmFormat: Self.wire, frameCapacity: capacity) else { return }
            var used = false
            converter.convert(to: out, error: nil) { _, status in
                status.pointee = used ? .noDataNow : .haveData
                defer { used = true }
                return used ? nil : buffer
            }
            guard out.frameLength > 0, let samples = out.int16ChannelData?[0] else { return }
            let count = Int(out.frameLength)
            self.note(&self.voicePeak, UnsafeBufferPointer(start: samples, count: count))
            send(Data(bytes: samples, count: count * 2))
        }
        engine.prepare()
        try engine.start()
        player.play()
    }

    func play(_ data: Data) {
        guard engine.isRunning else { return }
        leftover.append(data)
        let frames = leftover.count / 2
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: Self.playback, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        leftover.withUnsafeBytes { raw in
            let samples = (0..<frames).map { raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self) }
            samples.withUnsafeBufferPointer { note(&callerPeak, $0) }
            for (i, sample) in samples.enumerated() { buffer.floatChannelData![0][i] = Float(sample) / 32768 }
        }
        leftover = Data(leftover.dropFirst(frames * 2))
        lock.lock()
        // Dropping late audio keeps the conversation from drifting behind.
        let accept = queuedFrames < Self.maxQueuedFrames
        if accept { queuedFrames += frames }
        lock.unlock()
        guard accept else { return }
        player.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.queuedFrames -= frames
            self.lock.unlock()
        }
    }

    func stop() {
        guard isStarted else { return }
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
    }

    /// Loudest sample each way since the last read, to tell a silent side from a working one.
    func takePeaks() -> (caller: Int16, voice: Int16) {
        lock.lock()
        defer { callerPeak = 0; voicePeak = 0; lock.unlock() }
        return (callerPeak, voicePeak)
    }

    private func note(_ peak: inout Int16, _ samples: UnsafeBufferPointer<Int16>) {
        let loudest = samples.reduce(Int16(0)) { max($0, $1 == .min ? .max : abs($1)) }
        lock.lock()
        peak = max(peak, loudest)
        lock.unlock()
    }
}
