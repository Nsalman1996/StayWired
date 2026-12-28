import AVFoundation

/// Decodes the phone's music and plays it, holding a little back to cover gaps in the link.
@MainActor final class OpusPlayer {
    private static let framesPerPacket: AVAudioFrameCount = 960
    private static let startAt = 14, dropAt = 45

    private let engine = AVAudioEngine(), player = AVAudioPlayerNode()
    private let output = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private let input: AVAudioFormat
    private let converter: AVAudioConverter
    private var queued = 0
    private(set) var packets = 0, gaps = 0, dropped = 0, peak: Float = 0
    var volume: Float = 0 { didSet { player.volume = volume } }

    init?() {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: Self.framesPerPacket, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        guard let input = AVAudioFormat(streamDescription: &description), let converter = AVAudioConverter(from: input, to: output) else { return nil }
        self.input = input
        self.converter = converter
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: output)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // The engine stops when the earphones are plugged in or out.
            MainActor.assumeIsolated { self?.restart() }
        }
    }

    func start() throws {
        engine.prepare()
        try engine.start()
        player.volume = volume
    }

    func stop() {
        player.stop()
        engine.stop()
        queued = 0
    }

    func play(_ packet: Data) {
        guard engine.isRunning else { return }
        packets += 1
        guard queued < Self.dropAt else { dropped += 1; return }
        let compressed = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.copyBytes(to: compressed.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
        compressed.byteLength = UInt32(packet.count)
        compressed.packetCount = 1
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        guard let pcm = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: Self.framesPerPacket) else { return }
        var given = false
        converter.convert(to: pcm, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : compressed
        }
        guard pcm.frameLength > 0, let samples = pcm.floatChannelData?[0] else { return }
        for i in stride(from: 0, to: Int(pcm.frameLength), by: 16) { peak = max(peak, abs(samples[i])) }
        queued += 1
        player.scheduleBuffer(pcm, completionCallbackType: .dataConsumed) { [weak self] _ in
            DispatchQueue.main.async { self?.consumed() }
        }
        if !player.isPlaying, queued >= Self.startAt { player.play() }
    }

    func takeStats() -> String {
        defer { packets = 0; gaps = 0; dropped = 0; peak = 0 }
        return "packets \(packets), gaps \(gaps), dropped \(dropped), waiting \(queued), loudest \(String(format: "%.3f", peak))"
    }

    private func consumed() {
        guard queued > 0 else { return }
        queued -= 1
        if queued == 0, player.isPlaying {
            gaps += 1
            player.pause()
        }
    }

    private func restart() {
        player.stop()
        queued = 0
        try? start()
    }
}
