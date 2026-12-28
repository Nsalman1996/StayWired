import AppKit
import StayWiredCore
import AVFoundation

/// Brings the phone's calls to this Mac's headset while in Phone mode, over the cable or Bluetooth.
/// Callers are never identified and call audio is never stored.
@MainActor final class CallLink {
    enum State { case off, waiting, unsupported, ready }

    private(set) var state: State = .off { didSet { if state != oldValue { log.notice("calls: \(String(describing: self.state), privacy: .public)"); onChange() } } }
    var onChange: () -> Void = {}
    var pausePhoneMusic: () async -> Void = {}
    var refreshMute: () -> Void = {}
    /// Change it only in Mac mode, when no call is here.
    var transport: CallTransport
    var isInCall: Bool { flow.isAudioHere }
    var isCallOnPhone: Bool { flow.isActive && !flow.isAudioHere }

    private struct Bridge {
        let audio = CallAudio()
        let sendVoice: (Data) -> Void
    }
    private var flow = CallFlow()
    private var isWatching = false
    private var bridge: Bridge?
    private var prepared: Bridge?
    private var failures = 0
    private let prompt = CallPrompt()

    init(transport: CallTransport) {
        self.transport = transport
        prompt.onAnswer = { [unowned self] in
            log.notice("calls: answered here")
            // The microphone takes a moment to open, so it starts now rather than when the call connects.
            if let prepared { startAudio(prepared) }
            self.transport.answer()
        }
        prompt.onReject = { [unowned self] in
            // Outside a call this key would turn the phone's screen off.
            guard flow.isRinging else { return }
            log.notice("calls: rejected here")
            hangUp()
        }
        prompt.onEnd = { [unowned self] in
            guard flow.isActive else { return }
            log.notice("calls: ended here")
            hangUp()
        }
        prompt.onMoveToPhone = { [unowned self] in moveToPhone() }
    }

    func select(_ source: Source) { run(flow.select(source)) }
    func hangUp() { transport.hangUp() }
    func moveHere() { failures = 0; run(flow.takeHere()) }
    func moveToPhone() {
        flow.leaveOnPhone()
        closeBridge()
    }

    /// Starts watching again after the phone reconnects.
    func poll() {
        guard flow.source == .phone, !isWatching, state != .unsupported else { return }
        state = .waiting
        guard transport.isAvailable else { return }
        isWatching = true
        transport.watch(line: { [weak self] in self?.received($0) }, ended: { [weak self] in self?.watchEnded() })
    }

    private func received(_ line: String) {
        log.notice("calls: phone says \(line, privacy: .public)")
        switch line {
        case "supported true":
            state = .ready
            run(flow.linked())
        case "supported false": state = .unsupported
        case "mode 1": run(flow.ringing(true))
        case "mode 2", "mode 3":
            failures = 0
            run(flow.ringing(false))
            run(flow.active(true))
        default:
            closeBridge()
            discardPrepared()
            run(flow.ringing(false))
            run(flow.active(false))
        }
        onChange()
    }

    private func watchEnded() {
        guard isWatching else { return }
        isWatching = false
        closeBridge()
        discardPrepared()
        run(flow.linkLost())
        if flow.source == .phone, state != .unsupported { state = .waiting }
    }

    /// Loads the phone side while it is still ringing, which saves seconds once the call connects.
    private func prepare() {
        guard prepared == nil, bridge == nil else { return }
        // The audio object is needed by the callback before the bridge that owns it exists.
        let player = Relay()
        guard let send = transport.openAudio(caller: { player.audio?.play($0) }, ended: { [weak self] in self?.bridgeEnded() }) else { return }
        let new = Bridge(sendVoice: send)
        player.audio = new.audio
        prepared = new
    }

    private final class Relay { var audio: CallAudio? }

    @discardableResult private func startAudio(_ target: Bridge) -> Bool {
        do {
            try target.audio.start(send: target.sendVoice)
            return true
        } catch {
            log.error("calls: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func discardPrepared() {
        guard let old = prepared else { return }
        prepared = nil
        old.audio.stop()
        transport.closeAudio()
    }

    private func openBridge() {
        guard bridge == nil else { return }
        prepare()
        guard let new = prepared else { return }
        prepared = nil
        bridge = new
        guard startAudio(new) else {
            flow.leaveOnPhone()
            closeBridge()
            return
        }
        run(flow.audio(isHere: true))
        Task {
            while bridge?.audio === new.audio {
                try? await Task.sleep(for: .seconds(3))
                let peaks = new.audio.takePeaks()
                log.notice("calls: loudest sample, caller \(peaks.caller), your voice \(peaks.voice)")
            }
        }
    }

    private func closeBridge() {
        guard let old = bridge else { return }
        bridge = nil
        old.audio.stop()
        transport.closeAudio()
        run(flow.audio(isHere: false))
    }

    private func bridgeEnded() {
        discardPrepared()
        guard bridge != nil else { return }
        log.notice("calls: call audio ended")
        closeBridge()
        failures += 1
        Task {
            try? await Task.sleep(for: .seconds(1))
            if failures < 3 { run(flow.takeHereIfAllowed()) } else { log.error("calls: the call stays on the phone") }
        }
    }

    private func run(_ actions: [CallAction]) {
        for action in actions {
            switch action {
            case .connect:
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                poll()
            case .disconnect:
                closeBridge()
                discardPrepared()
                isWatching = false
                transport.stopWatching()
                state = .off
            case .showPrompt: prompt.show(liveMicrophone: HAL.microphoneUsers())
            case .showInCall: prompt.showInCall()
            case .hidePrompt: prompt.hide()
            case .pausePhoneMusic: Task { await pausePhoneMusic() }
            case .refreshMute: refreshMute()
            case .moveHere: openBridge()
            case .prepare: prepare()
            case .keepMusicPaused: transport.keepMusicPaused()
            }
        }
        if !actions.isEmpty { onChange() }
    }
}

/// A small floating panel that never takes keyboard focus from what the user is typing in.
@MainActor private final class CallPrompt: NSObject {
    var onAnswer: () -> Void = {}
    var onReject: () -> Void = {}
    var onEnd: () -> Void = {}
    var onMoveToPhone: () -> Void = {}
    private lazy var panel = makePanel()

    func show(liveMicrophone: [String]) {
        let detail = liveMicrophone.isEmpty
            ? "Allow answers it on this Mac and pauses the phone's music."
            : "Your microphone is also live in \(liveMicrophone.joined(separator: ", ")). They would hear your call."
        present("Incoming phone call", detail, [button("Allow", .systemGreen, #selector(allow)), button("Reject", .systemRed, #selector(reject))])
    }

    /// Stays up for the whole call. It can be dragged out of the way.
    func showInCall() {
        present("You are on a call", "Talking through this Mac.", [button("End call", .systemRed, #selector(end)), button("Move to phone", .systemGray, #selector(moveToPhone))])
    }

    func hide() { panel.orderOut(nil) }

    @objc private func allow() { hide(); onAnswer() }
    @objc private func reject() { hide(); onReject() }
    @objc private func end() { hide(); onEnd() }
    @objc private func moveToPhone() { hide(); onMoveToPhone() }

    private func present(_ heading: String, _ text: String, _ buttons: [NSButton]) {
        let title = NSTextField(labelWithString: heading)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: text)
        detail.preferredMaxLayoutWidth = 248
        let stack = NSStackView(views: [title, detail, NSStackView(views: buttons)])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.widthAnchor.constraint(equalToConstant: 280).isActive = true
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - 16))
        }
        panel.orderFrontRegardless()
    }

    /// Drawn by hand because standard buttons lose their colour in a panel that never takes focus.
    private func button(_ title: String, _ color: NSColor, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.backgroundColor = color.cgColor
        button.layer?.cornerRadius = 8
        button.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 14, weight: .semibold)])
        button.widthAnchor.constraint(equalToConstant: 120).isActive = true
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        return button
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .utilityWindow], backing: .buffered, defer: true)
        panel.title = "StayWired"
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }
}
