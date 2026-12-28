public enum CallAction: Equatable, Sendable {
    case connect, disconnect, showPrompt, showInCall, hidePrompt, pausePhoneMusic, refreshMute, moveHere, prepare, keepMusicPaused
}

/// Decides what happens to phone calls. Phone means the phone's music and calls; Mac means Mac audio only.
public struct CallFlow {
    public private(set) var source: Source = .mac
    public private(set) var isRinging = false
    public private(set) var isAudioHere = false

    public private(set) var isActive = false
    private var isLinked = false
    private var staysOnPhone = false
    private var wasHere = false

    public init() {}

    public mutating func select(_ new: Source) -> [CallAction] {
        guard new != source else { return [] }
        source = new
        if new == .phone { return [.connect] }
        reset()
        // Closing the link leaves an ongoing call on the phone.
        return [.hidePrompt, .disconnect]
    }

    public mutating func ringing(_ ringing: Bool) -> [CallAction] {
        guard source == .phone, ringing != isRinging else { return [] }
        isRinging = ringing
        if ringing { staysOnPhone = false }
        return ringing ? [.showPrompt, .prepare] : [.hidePrompt]
    }

    public mutating func active(_ active: Bool) -> [CallAction] {
        guard active != isActive else { return [] }
        isActive = active
        guard !active else { return moveHereIfNeeded() }
        staysOnPhone = false
        defer { wasHere = false }
        // Android resumes music by itself after a call.
        return wasHere ? [.keepMusicPaused] : []
    }

    /// The link can come up in the middle of a call.
    public mutating func linked() -> [CallAction] {
        isLinked = true
        return moveHereIfNeeded()
    }

    /// The user chose the phone for this call, so it is not pulled back.
    public mutating func leaveOnPhone() { staysOnPhone = true }
    public mutating func takeHere() -> [CallAction] {
        staysOnPhone = false
        return moveHereIfNeeded()
    }

    /// Retries after a dropped link, unless the user left this call on the phone.
    public func takeHereIfAllowed() -> [CallAction] { moveHereIfNeeded() }

    private func moveHereIfNeeded() -> [CallAction] {
        source == .phone && isLinked && isActive && !isAudioHere && !staysOnPhone ? [.moveHere] : []
    }

    private mutating func reset() {
        isRinging = false
        isAudioHere = false
        isActive = false
        isLinked = false
        wasHere = false
        staysOnPhone = false
    }

    /// Covers calls answered here, answered on the phone and dialled from the phone.
    public mutating func audio(isHere: Bool) -> [CallAction] {
        guard source == .phone else { return isHere ? [.disconnect] : [] }
        guard isHere != isAudioHere else { return [] }
        isAudioHere = isHere
        if isHere { wasHere = true }
        return isHere ? [.showInCall, .refreshMute, .pausePhoneMusic] : [.hidePrompt]
    }

    public mutating func linkLost() -> [CallAction] {
        reset()
        return [.hidePrompt]
    }
}
