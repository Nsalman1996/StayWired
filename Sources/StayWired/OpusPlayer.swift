import AVFoundation
import StayWiredCore

/// Decodes the phone's music and plays it, holding a little back to cover stalls in the link.
@MainActor final class OpusPlayer {
    private static let packetFrames = 960
    /// In packets of 20 ms. Starts safe, so the first song is smooth, then shrinks slowly while the link is steady.
    private static let firstReserve = 40, smallestReserve = 20, largestReserve = 125
    /// After a pause or a skip, sound returns with this little in reserve, because the listener is waiting for it.
    private static let quickStart = 25
    private static let reserveKey = "bluetoothBundledReserve"

    private let engine = AVAudioEngine()
    private let output = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private let input: AVAudioFormat
    private let converter: AVAudioConverter
    private let buffer: JitterBuffer
    private let source: AVAudioSourceNode
    private var trimmer: DelayTrimmer
    private var held: [[Float]]?
    private(set) var packets = 0
    private var gaps = 0, dropped = 0, trimmed = 0, peak: Float = 0
    private var lastPacketAt = Date.distantPast, longestWait = 0.0
    var volume: Float = 0 { didSet { engine.mainMixerNode.outputVolume = volume } }

    init?() {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(Self.packetFrames), mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        guard let input = AVAudioFormat(streamDescription: &description), let converter = AVAudioConverter(from: input, to: output) else { return nil }
        self.input = input
        self.converter = converter
        // What this phone needed last time, so there is nothing to learn again.
        let saved = UserDefaults.standard.integer(forKey: Self.reserveKey)
        trimmer = DelayTrimmer(reserve: saved == 0 ? Self.firstReserve : saved, smallest: Self.smallestReserve, largest: Self.largestReserve, step: 25, calm: 3000)
        let buffer = JitterBuffer(channels: 2, capacity: 48000 * 6, fillTo: trimmer.reserve * Self.packetFrames)
        self.buffer = buffer
        source = AVAudioSourceNode(format: output) { _, _, frames, list in
            let outputs = UnsafeMutableAudioBufferListPointer(list).compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
            buffer.read(into: outputs, frames: Int(frames))
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: output)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // The engine stops when the earphones are plugged in or out.
            MainActor.assumeIsolated {
                log.notice("bluetooth: audio device changed")
                try? self?.start()
            }
        }
    }

    func start() throws {
        engine.prepare()
        try engine.start()
        engine.mainMixerNode.outputVolume = volume
    }

    func stop() {
        engine.stop()
        UserDefaults.standard.set(trimmer.reserve, forKey: Self.reserveKey)
    }

    /// The phone's volume right now.
    func setPhoneVolume(_ gain: Float) { buffer.setGain(gain) }

    /// The listener paused, skipped or sought, so what is waiting should not be heard.
    func interrupt() {
        held = nil
        buffer.clear(refill: min(Self.quickStart, trimmer.reserve) * Self.packetFrames)
    }

    /// `capturedAt` is the volume already in the sound. It is taken out here and the current one is applied when played.
    func play(_ packet: Data, capturedAt: Float = 1) {
        guard engine.isRunning, var sound = decode(packet) else { return }
        if capturedAt < 1 {
            let undo = capturedAt > 0 ? 1 / capturedAt : 0
            sound = sound.map { $0.map { min(1, max(-1, $0 * undo)) } }
        }
        packets += 1
        let now = Date(), wait = now.timeIntervalSince(lastPacketAt)
        lastPacketAt = now
        if wait < 5 { longestWait = max(longestWait, wait) }
        let new = buffer.takeGaps()
        if new > 0 {
            gaps += new
            trimmer.gap()
            buffer.setFill(trimmer.reserve * Self.packetFrames)
        }
        let loudest = sound[0].reduce(0) { max($0, abs($1)) }, isSilent = loudest < 0.001
        peak = max(peak, loudest)
        if let first = held {
            held = nil
            let joined = zip(first, sound).map { $0 + $1 }, short = TimeSquash.shorten(joined)
            trimmed += joined[0].count - short[0].count
            dropped += buffer.write(short)
        } else if trimmer.shouldTrim(waiting: buffer.waiting / Self.packetFrames, isSilent: isSilent) {
            // Silence can simply be left out. Music is shortened by a few hundredths of a second.
            if isSilent { trimmed += sound[0].count } else { held = sound }
        } else {
            dropped += buffer.write(sound)
        }
    }

    func takeStats() -> String {
        defer { packets = 0; gaps = 0; dropped = 0; peak = 0; trimmed = 0; longestWait = 0 }
        UserDefaults.standard.set(trimmer.reserve, forKey: Self.reserveKey)
        return "packets \(packets), gaps \(gaps), dropped \(dropped / 48) ms, waiting \(buffer.waiting / 48) ms, reserve \(trimmer.reserve * 20) ms, trimmed \(trimmed / 48) ms, longest stall \(Int(longestWait * 1000)) ms, loudest \(String(format: "%.3f", peak))"
    }

    private func decode(_ packet: Data) -> [[Float]]? {
        let compressed = AVAudioCompressedBuffer(format: input, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.copyBytes(to: compressed.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
        compressed.byteLength = UInt32(packet.count)
        compressed.packetCount = 1
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        guard let pcm = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(Self.packetFrames)) else { return nil }
        var given = false
        converter.convert(to: pcm, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : compressed
        }
        guard pcm.frameLength > 0, let samples = pcm.floatChannelData else { return nil }
        return (0..<2).map { Array(UnsafeBufferPointer(start: samples[$0], count: Int(pcm.frameLength))) }
    }
}
