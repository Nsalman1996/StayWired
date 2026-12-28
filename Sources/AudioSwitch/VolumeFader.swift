import AudioSwitchCore
import AudioToolbox
import CoreAudio

/// Ramps the output device's volume, then returns it to the level the user had.
@MainActor final class VolumeFader: Fader {
    private var saved: (device: AudioObjectID, volume: Float32)?
    private let volume = HAL.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)

    func fadeOut() async {
        guard saved == nil,
              let device = HAL.read(HAL.system, HAL.address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)),
              let level = HAL.read(device, volume, Float32(0)) else { return }
        saved = (device, level)
        await ramp(device, from: level, to: 0, seconds: 0.25)
    }

    func fadeIn() async {
        guard let saved else { return }
        await ramp(saved.device, from: 0, to: saved.volume, seconds: 1)
        self.saved = nil
    }

    private func ramp(_ device: AudioObjectID, from: Float32, to: Float32, seconds: Double) async {
        let steps = max(1, Int(seconds / 0.025))
        for step in 1...steps {
            var value = from + (to - from) * Float32(step) / Float32(steps), addr = volume
            AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}
