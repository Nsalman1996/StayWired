public enum Source: String, Sendable {
    case phone, mac
    public var other: Source { self == .phone ? .mac : .phone }
}

public enum SwitchError: Error, Equatable {
    case phoneNotConnected
}

@MainActor public protocol AudioGate: AnyObject {
    /// Silences one source and lets the other through. On failure the previous state must stay in place.
    func silence(_ source: Source) throws
}

@MainActor public protocol MusicControl: AnyObject {
    func pauseMusic(on source: Source) async
}

@MainActor public protocol Fader: AnyObject {
    func fadeOut() async
    func fadeIn() async
}

/// Owns which source is audible. The old source is always silent before the new one is let through.
@MainActor public final class Switcher {
    public private(set) var current: Source = .mac
    public private(set) var isSwitching = false
    public var isPhoneReady: () -> Bool = { false }

    private let gate: AudioGate
    private let music: MusicControl
    private let fader: Fader

    public init(gate: AudioGate, music: MusicControl, fader: Fader) {
        self.gate = gate
        self.music = music
        self.fader = fader
    }

    public func select(_ target: Source) async throws {
        guard target != current, !isSwitching else { return }
        guard target == .mac || isPhoneReady() else { throw SwitchError.phoneNotConnected }
        isSwitching = true
        defer { isSwitching = false }

        let old = current
        await fader.fadeOut()
        do {
            try gate.silence(old)
        } catch {
            await fader.fadeIn()
            throw error
        }
        current = target
        await music.pauseMusic(on: old)
        await fader.fadeIn()
    }
}
