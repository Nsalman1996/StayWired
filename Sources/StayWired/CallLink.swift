import AppKit
import StayWiredCore
import AVFoundation

/// Brings the phone's calls to this Mac's headset over the USB cable while in Phone mode.
/// Callers are never identified and call audio is never stored.
@MainActor final class CallLink {
    enum State { case off, waiting, unsupported, ready }

    private(set) var state: State = .off { didSet { if state != oldValue { log.notice("calls: \(String(describing: self.state), privacy: .public)"); onChange() } } }
    var onChange: () -> Void = {}
    var pausePhoneMusic: () async -> Void = {}
    var refreshMute: () -> Void = {}
    var phoneSerial: () -> String? = { nil }
    var isInCall: Bool { flow.isAudioHere }
    var isCallOnPhone: Bool { flow.isActive && !flow.isAudioHere }

    private static let remoteJar = "/data/local/tmp/staywired-call.jar"
    private var flow = CallFlow()
    private var watcher: Process?
    private var watcherInput: Pipe?
    private struct Bridge {
        let process = Process(), input = Pipe(), audio = CallAudio()
        let writer = DispatchQueue(label: "io.github.nsalman1996.staywired.call-voice")
    }
    /// Waits for the music app to resume after a call, then pauses it once.
    private static let keepPaused = "for i in $(seq 1 15); do if dumpsys media_session | grep -q state=PLAYING; then cmd media_session dispatch pause; break; fi; sleep 0.2; done"
    private var bridge: Bridge?
    private var prepared: Bridge?
    private var failures = 0
    private let prompt = CallPrompt()

    init() {
        prompt.onAnswer = { [unowned self] in
            log.notice("calls: answered here")
            // The microphone takes a moment to open, so it starts now rather than when the call connects.
            if let prepared { startAudio(prepared) }
            Task { await phoneCommand(["input", "keyevent", "KEYCODE_CALL"]) }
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
    func hangUp() { Task { await phoneCommand(["input", "keyevent", "KEYCODE_ENDCALL"]) } }
    func moveHere() { failures = 0; run(flow.takeHere()) }
    func moveToPhone() {
        flow.leaveOnPhone()
        closeBridge()
    }

    /// Restarts the watcher after the phone reconnects.
    func poll() {
        guard flow.source == .phone, watcher == nil, state != .unsupported else { return }
        guard let serial = phoneSerial(), let adb = Tools.adb,
              let jar = Bundle.main.url(forResource: "call-bridge", withExtension: "jar") else { state = .waiting; return }
        let process = Process(), input = Pipe(), output = Pipe()
        watcher = process
        watcherInput = input
        state = .waiting
        Task {
            await Self.run(adb, ["-s", serial, "push", jar.path, Self.remoteJar])
            guard watcher === process else { return }
            process.executableURL = adb
            process.arguments = helper(serial, "watch")
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            var pending = ""
            output.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return }
                DispatchQueue.main.async {
                    guard self.watcher === process else { return }
                    pending += String(decoding: data, as: UTF8.self)
                    var lines = pending.components(separatedBy: "\n")
                    pending = lines.removeLast()
                    lines.forEach(self.received)
                }
            }
            process.terminationHandler = { _ in DispatchQueue.main.async { self.watcherEnded(process) } }
            do { try process.run() } catch { watcherEnded(process) }
        }
    }

    private func helper(_ serial: String, _ mode: String) -> [String] {
        ["-s", serial, "shell", "-T", "CLASSPATH=\(Self.remoteJar) exec app_process / staywired.CallBridge \(mode)"]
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

    private func watcherEnded(_ process: Process) {
        guard watcher === process else { return }
        watcher = nil
        watcherInput = nil
        closeBridge()
        discardPrepared()
        run(flow.linkLost())
        if flow.source == .phone, state != .unsupported { state = .waiting }
    }

    /// Loads the phone side while it is still ringing, which saves seconds once the call connects.
    private func prepare() {
        guard prepared == nil, bridge == nil, let serial = phoneSerial(), let adb = Tools.adb else { return }
        let new = Bridge(), output = Pipe(), errors = Pipe(), audio = new.audio, process = new.process
        process.executableURL = adb
        process.arguments = helper(serial, "bridge")
        process.standardInput = new.input
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { audio.play(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            log.notice("calls: bridge: \(String(decoding: data, as: UTF8.self), privacy: .public)")
        }
        process.terminationHandler = { _ in DispatchQueue.main.async { self.bridgeEnded(process) } }
        do { try process.run() } catch {
            log.error("calls: \(error.localizedDescription, privacy: .public)")
            return
        }
        prepared = new
    }

    @discardableResult private func startAudio(_ target: Bridge) -> Bool {
        do {
            try target.audio.start { data in
                target.writer.async { try? target.input.fileHandleForWriting.write(contentsOf: data) }
            }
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
        if old.process.isRunning { old.process.terminate() }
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
            while bridge?.process === new.process {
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
        if old.process.isRunning { old.process.terminate() }
        run(flow.audio(isHere: false))
    }

    private func bridgeEnded(_ process: Process) {
        if prepared?.process === process { discardPrepared() }
        guard bridge?.process === process else { return }
        log.notice("calls: bridge ended with status \(process.terminationStatus)")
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
                let old = watcher
                watcher = nil
                watcherInput = nil
                if old?.isRunning == true { old?.terminate() }
                state = .off
            case .showPrompt: prompt.show(liveMicrophone: HAL.microphoneUsers())
            case .showInCall: prompt.showInCall()
            case .hidePrompt: prompt.hide()
            case .pausePhoneMusic: Task { await pausePhoneMusic() }
            case .refreshMute: refreshMute()
            case .moveHere: openBridge()
            case .prepare: prepare()
            case .keepMusicPaused: Task { await phoneCommand([Self.keepPaused]) }
            }
        }
        if !actions.isEmpty { onChange() }
    }

    private func phoneCommand(_ command: [String]) async {
        guard let adb = Tools.adb, let serial = phoneSerial() else { return }
        await Self.run(adb, ["-s", serial, "shell"] + command)
    }

    private static func run(_ executable: URL, _ arguments: [String]) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { _ in done.resume() }
            do {
                try process.run()
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
            } catch { process.terminationHandler = nil; done.resume() }
        }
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
