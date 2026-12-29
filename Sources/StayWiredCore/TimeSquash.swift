/// Shortens sound slightly without changing its pitch, so playback can catch up unnoticed.
public enum TimeSquash {
    /// Joins the start of the sound to a similar-looking later point, removing what lies between.
    /// All channels are cut at the same place. Returns the input when it is too short.
    public static func shorten(_ channels: [[Float]], overlap: Int = 240, minCut: Int = 480) -> [[Float]] {
        guard let first = channels.first, first.count >= minCut + overlap * 2 else { return channels }
        let mono = channels.count > 1 ? zip(first, channels[1]).map { $0 + $1 } : first
        var best = minCut, bestScore = -Float.infinity
        for cut in stride(from: minCut, through: mono.count - overlap, by: 4) {
            var match: Float = 0, energy: Float = 1e-9
            for i in stride(from: 0, to: overlap, by: 4) {
                match += mono[i] * mono[cut + i]
                energy += mono[cut + i] * mono[cut + i]
            }
            let score = match / energy.squareRoot()
            if score > bestScore { best = cut; bestScore = score }
        }
        return channels.map { samples in
            let joined = (0..<overlap).map { i -> Float in
                let fade = Float(i) / Float(overlap)
                return samples[i] * (1 - fade) + samples[best + i] * fade
            }
            return joined + samples[(best + overlap)...]
        }
    }
}

/// Decides when playback is further behind than the link needs.
public struct DelayTrimmer {
    private let target: Int, window: Int, spacing: Int
    private var lowest = Int.max, seen = 0, sinceTrim = 0
    private var isBehind = false

    /// `target` is how much must always stay in reserve. `window` and `spacing` count packets.
    public init(target: Int, window: Int = 60, spacing: Int = 8) {
        self.target = target
        self.window = window
        self.spacing = spacing
    }

    /// Call once for each packet with what is waiting. True means shorten the sound now.
    public mutating func shouldTrim(waiting: Int) -> Bool {
        lowest = min(lowest, waiting)
        seen += 1
        sinceTrim += 1
        if waiting <= target { isBehind = false }
        if seen >= window {
            isBehind = lowest > target
            lowest = .max
            seen = 0
        }
        guard isBehind, sinceTrim >= spacing else { return false }
        sinceTrim = 0
        return true
    }
}
