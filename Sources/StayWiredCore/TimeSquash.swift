/// Shortens sound by 10 to 20 ms at 48 kHz without changing its pitch, so playback can catch up unnoticed.
public enum TimeSquash {
    /// Joins the start of the sound to a similar-looking later point, removing what lies between.
    /// All channels are cut at the same place. Returns the input when it is too short.
    public static func shorten(_ channels: [[Float]], overlap: Int = 240, minCut: Int = 480, maxCut: Int = 960) -> [[Float]] {
        guard let first = channels.first, first.count >= minCut + overlap * 2 else { return channels }
        let mono = channels.count > 1 ? zip(first, channels[1]).map { $0 + $1 } : first
        var best = minCut, bestScore = -Float.infinity
        for cut in stride(from: minCut, through: min(maxCut, mono.count - overlap), by: 4) {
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

/// Keeps just enough sound in reserve for how the link really behaves. Everything is counted in packets.
public struct DelayTrimmer {
    /// How much to collect before sound starts. Grows after a gap and shrinks slowly while there are none.
    public private(set) var reserve: Int
    private let smallest: Int, largest: Int, step: Int, calm: Int
    private let margin: Int, window: Int, spacing: Int
    private var lowest = Int.max, seen = 0, sinceTrim = 0, sinceGap = 0
    private var isBehind = false

    /// Sound is trimmed only if more than `margin` was still left at the worst moment of the last `window`,
    /// which must be long enough to include the link's stalls. `spacing` keeps trims far enough apart to go unheard,
    /// and is halved when far behind. Silence is left out freely, but never at the cost of the reserve.
    public init(reserve: Int, smallest: Int, largest: Int, step: Int = 8, calm: Int = 1500,
                margin: Int = 8, window: Int = 750, spacing: Int = 50) {
        self.reserve = min(max(reserve, smallest), largest)
        self.smallest = smallest
        self.largest = largest
        self.step = step
        self.calm = calm
        self.margin = margin
        self.window = window
        self.spacing = spacing
    }

    /// Call when playback ran dry.
    public mutating func gap() {
        reserve = min(largest, reserve + step)
        sinceGap = 0
        isBehind = false
        lowest = .max
        seen = 0
    }

    /// Call once for each packet with what is waiting. True means shorten the sound now.
    public mutating func shouldTrim(waiting: Int, isSilent: Bool = false) -> Bool {
        lowest = min(lowest, waiting)
        seen += 1
        sinceTrim += 1
        sinceGap += 1
        if sinceGap % calm == 0 { reserve = max(smallest, reserve - 1) }
        if waiting <= margin { isBehind = false }
        if seen >= window {
            isBehind = lowest > margin
            lowest = .max
            seen = 0
        }
        guard isBehind, waiting > reserve, isSilent || sinceTrim >= (waiting > reserve * 2 ? spacing / 2 : spacing) else { return false }
        sinceTrim = 0
        return true
    }
}
