import AVFoundation
import CoreMediaIO

/// Plays a wired iPhone's audio through macOS's own USB capture, the route QuickTime Player uses.
/// iOS offers no way to pause its music from here, so a silenced iPhone is muted but keeps playing.
@MainActor final class IPhoneLink {
    enum State { case off, denied, disconnected, connecting, streaming }

    private(set) var state: State = .off { didSet { if state != oldValue { log.notice("iphone: \(String(describing: self.state), privacy: .public)"); onChange() } } }
    var onChange: () -> Void = {}
    var isAudible = false { didSet { preview?.volume = isAudible ? 1 : 0 } }

    private static let enabledKey = "iPhoneEnabled"
    private let queue = DispatchQueue(label: "io.github.nsalman1996.staywired.iphone")
    private var session: AVCaptureSession?
    private var preview: AVCaptureAudioPreviewOutput?
    private var device: AVCaptureDevice?

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    /// Off until asked for, because macOS shows camera and microphone prompts for this route.
    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled { start() } else { stop(); state = .off }
    }

    func start() {
        guard isEnabled else { return }
        Task {
            let video = await AVCaptureDevice.requestAccess(for: .video)
            let audio = await AVCaptureDevice.requestAccess(for: .audio)
            guard isEnabled else { return }
            guard video, audio else { state = .denied; return }
            allowScreenDevices()
            state = .disconnected
            poll()
        }
    }

    func poll() {
        guard isEnabled, state != .off, state != .denied else { return }
        if let device, !device.isConnected { stop(); state = .disconnected }
        guard session == nil else { return }
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified).devices.first
        if let found { open(found) }
    }

    func stop() {
        guard let session else { return }
        self.session = nil
        preview = nil
        device = nil
        queue.sync { session.stopRunning() }
    }

    private func open(_ found: AVCaptureDevice) {
        let session = AVCaptureSession(), preview = AVCaptureAudioPreviewOutput()
        preview.volume = 0
        do {
            let input = try AVCaptureDeviceInput(device: found)
            guard session.canAddInput(input), session.canAddOutput(preview) else { return }
            session.addInput(input)
            session.addOutput(preview)
        } catch {
            log.error("iphone: \(error.localizedDescription, privacy: .public)")
            return
        }
        self.session = session
        self.preview = preview
        device = found
        state = .connecting
        queue.async {
            session.startRunning()
            DispatchQueue.main.async {
                guard self.session === session else { return }
                guard session.isRunning else { self.stop(); self.state = .disconnected; return }
                preview.volume = self.isAudible ? 1 : 0
                self.state = .streaming
            }
        }
    }

    private func allowScreenDevices() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow)
    }
}
