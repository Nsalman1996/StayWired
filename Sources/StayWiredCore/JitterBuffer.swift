import Foundation

/// Holds sound between an uneven link and a steady audio device. One thread writes and the audio thread reads.
/// When it runs dry it fades out, and fades back in once the reserve is filled again.
public final class JitterBuffer: @unchecked Sendable {
    private static let fade = 240, audible: Float = 0.002

    private let lock = NSLock()
    private let capacity: Int
    private var storage: [[Float]]
    private var start = 0, count = 0
    private var isFilling = true, fadeInLeft = 0
    private var fillTo: Int
    private var recentPeak: Float = 0
    private var gapCount = 0, isStopping = false
    private var gain: Float = 1, wantedGain: Float = 1

    /// Sizes are in frames.
    public init(channels: Int, capacity: Int, fillTo: Int) {
        self.capacity = capacity
        self.fillTo = fillTo
        storage = Array(repeating: Array(repeating: 0, count: capacity), count: channels)
    }

    public var waiting: Int { lock.withLock { count } }

    /// How much to collect before sound starts, and again after it ran dry.
    public func setFill(_ frames: Int) { lock.withLock { fillTo = min(frames, capacity) } }

    /// Applies at once to everything still waiting, eased over a few milliseconds.
    public func setGain(_ value: Float) { lock.withLock { wantedGain = value } }

    /// Drops what is waiting, fading out over the next few milliseconds. Sound starts again after `refill` frames.
    public func clear(refill: Int) {
        lock.withLock {
            count = min(count, Self.fade)
            isStopping = count > 0 && !isFilling
            if isFilling { count = 0 }
            fillTo = min(refill, capacity)
        }
    }

    /// Times it ran dry in the middle of sound since the last call. Music that simply stopped does not count.
    public func takeGaps() -> Int {
        lock.withLock {
            defer { gapCount = 0 }
            return gapCount
        }
    }

    /// Returns how many frames did not fit.
    @discardableResult public func write(_ channels: [[Float]]) -> Int {
        lock.withLock {
            let frames = min(channels[0].count, capacity - count)
            for channel in storage.indices {
                for i in 0..<frames { storage[channel][(start + count + i) % capacity] = channels[channel][i] }
            }
            count += frames
            if isFilling, count >= fillTo {
                isFilling = false
                fadeInLeft = Self.fade
            }
            return channels[0].count - frames
        }
    }

    public func read(into outputs: [UnsafeMutablePointer<Float>], frames: Int) {
        lock.lock()
        defer { lock.unlock() }
        let ready = isFilling ? 0 : min(frames, count)
        let runsDry = !isFilling && count <= frames
        let fadeOut = min(ready, Self.fade)
        var peak: Float = 0
        let step = (wantedGain - gain) / Float(max(1, min(ready, 480)))
        for (channel, output) in outputs.enumerated() {
            for i in 0..<ready {
                var sample = storage[channel][(start + i) % capacity]
                if i < fadeInLeft { sample *= Float(Self.fade - fadeInLeft + i) / Float(Self.fade) }
                if runsDry, i >= ready - fadeOut { sample *= Float(ready - i) / Float(fadeOut) }
                sample *= i < 480 ? gain + step * Float(i + 1) : wantedGain
                peak = max(peak, abs(sample))
                output[i] = sample
            }
            for i in ready..<max(ready, frames) { output[i] = 0 }
        }
        if ready > 0 { gain = wantedGain }
        fadeInLeft = max(0, fadeInLeft - ready)
        start = (start + ready) % capacity
        count -= ready
        if ready > 0 { recentPeak = max(peak, recentPeak * 0.7) }
        if runsDry {
            isFilling = true
            if recentPeak > Self.audible, !isStopping { gapCount += 1 }
            isStopping = false
        }
    }
}
