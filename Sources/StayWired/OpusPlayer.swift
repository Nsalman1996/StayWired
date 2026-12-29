import AVFoundation
import StayWiredCore

/// Decodes the phone's music and plays it, holding a little back to cover gaps in the link.
@MainActor final class OpusPlayer {
    private static let framesPerPacket: AVAudioFrameCount = 960
    /// In packets of 20 ms. The reserve grows on a link that stalls and shrinks again when it is steady.
    private static let reserve = 9, largestReserve = 36, dropAt = 90

    private let engine = AVAudioEngine(), player = AVAudioPlayerNode()
    private let output = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private let input: AVAudioFormat
    private let converter: AVAudioConverter
    private var queuedFrames = 0
    private var queued: Int { queuedFrames / Int(Self.framesPerPacket) }
    private var trimmer = DelayTrimmer(target: reserve, largest: largestReserve)
    private var held: AVAudioPCMBuffer?
    private var trimmed = 0
    private var dryAt: Date?, lastPacketAt = Date.distantPast, longestWait = 0.0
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
        reset()
    }

    func play(_ packet: Data) {
        guard engine.isRunning else { return }
        packets += 1
        let now = Date()
        longestWait = max(longestWait, now.timeIntervalSince(lastPacketAt) < 5 ? now.timeIntervalSince(lastPacketAt) : 0)
        lastPacketAt = now
        if let dry = dryAt {
            dryAt = nil
            if now.timeIntervalSince(dry) < 1.5 {
                gaps += 1
                trimmer.gap()
            }
        }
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
        if let first = held {
            held = nil
            schedule(shortened(first, pcm))
        } else if player.isPlaying, trimmer.shouldTrim(waiting: queued) {
            held = pcm
        } else {
            schedule(pcm)
        }
        if !player.isPlaying, queued >= trimmer.target + 5 { player.play() }
    }

    private func schedule(_ pcm: AVAudioPCMBuffer) {
        let frames = Int(pcm.frameLength)
        queuedFrames += frames
        player.scheduleBuffer(pcm, completionCallbackType: .dataConsumed) { [weak self] _ in
            DispatchQueue.main.async { self?.consumed(frames) }
        }
    }

    private func shortened(_ first: AVAudioPCMBuffer, _ second: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        let joined = (0..<2).map { channel in
            [first, second].flatMap { Array(UnsafeBufferPointer(start: $0.floatChannelData![channel], count: Int($0.frameLength))) }
        }
        let short = TimeSquash.shorten(joined)
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(short[0].count)) else { return second }
        out.frameLength = AVAudioFrameCount(short[0].count)
        for channel in 0..<2 { short[channel].withUnsafeBufferPointer { out.floatChannelData![channel].update(from: $0.baseAddress!, count: $0.count) } }
        trimmed += joined[0].count - short[0].count
        return out
    }

    private func reset() {
        queuedFrames = 0
        held = nil
    }

    func takeStats() -> String {
        defer { packets = 0; gaps = 0; dropped = 0; peak = 0; trimmed = 0; longestWait = 0 }
        return "packets \(packets), gaps \(gaps), dropped \(dropped), waiting \(queuedFrames / 48) ms, reserve \(trimmer.target * 20) ms, trimmed \(trimmed / 48) ms, longest stall \(Int(longestWait * 1000)) ms, loudest \(String(format: "%.3f", peak))"
    }

    private func consumed(_ frames: Int) {
        guard queuedFrames > 0 else { return }
        queuedFrames = max(0, queuedFrames - frames)
        if queuedFrames == 0, player.isPlaying {
            // Music that simply stopped is not a gap, so it counts only if more arrives soon.
            dryAt = Date()
            player.pause()
        }
    }

    private func restart() {
        player.stop()
        reset()
        try? start()
    }
}
