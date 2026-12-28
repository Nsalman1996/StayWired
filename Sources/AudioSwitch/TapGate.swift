import AudioSwitchCore
import CoreAudio
import Foundation

/// Silences a source with a muting process tap. The captured audio is never read.
@MainActor final class TapGate: AudioGate {
    var phoneStreamPID: pid_t?
    /// The iPhone plays inside this app, so it has its own volume and is only excluded from the Mac mute.
    var onSilence: (Source) -> Void = { _ in }
    private var silenced: Source = .phone
    private var tap: AudioObjectID?

    func silence(_ source: Source) throws {
        let new = try makeTap(for: source)
        release()
        tap = new
        silenced = source
        onSilence(source)
    }

    /// Rebuilds the tap after the phone stream process changes.
    func refresh() throws { try silence(silenced) }

    func release() {
        if let tap { AudioHardwareDestroyProcessTap(tap) }
        tap = nil
    }

    private func makeTap(for source: Source) throws -> AudioObjectID? {
        let stream = phoneStreamPID.flatMap(HAL.processObject(pid:))
        let description: CATapDescription
        switch source {
        case .phone:
            guard let stream else { return nil }
            description = CATapDescription(stereoMixdownOfProcesses: [stream])
        case .mac:
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: [stream, HAL.processObject(pid: getpid())].compactMap { $0 })
        }
        description.name = "Audio Switch"
        description.isPrivate = true
        description.muteBehavior = .muted
        var id = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &id)
        guard status == noErr else { throw CoreAudioError(what: "Muting", status: status) }
        return id
    }
}
