import AppKit
import StayWiredCore
import Carbon.HIToolbox

enum Connection: String, CaseIterable {
    static let savedKey = "connection"
    case cable, bluetooth
    var label: String { self == .cable ? "Cable" : "Bluetooth" }
}

@MainActor final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, MusicControl {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let gate = TapGate()
    private let fader = VolumeFader()
    private let phone = PhoneLink()
    private let iPhone = IPhoneLink()
    private let bluetooth = BluetoothLink()
    private lazy var cableCalls = CableCallTransport(serial: { [phone] in phone.serial })
    private lazy var calls = CallLink(transport: cableCalls)
    private var connection = Connection(rawValue: UserDefaults.standard.string(forKey: Connection.savedKey) ?? "") ?? .cable
    private var isAndroidReady: Bool { connection == .cable ? phone.state == .streaming : bluetooth.state == .streaming }
    private var isPhoneReady: Bool { isAndroidReady || iPhone.state == .streaming }
    private lazy var switcher = Switcher(gate: gate, music: self, fader: fader)
    private lazy var hotKey = HotKey { [unowned self] in
        log.notice("shortcut pressed")
        toggle()
    }
    private var notice: String?
    private var signals: [DispatchSourceSignal] = []
    private var lastError: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        switcher.isPhoneReady = { [unowned self] in isPhoneReady }
        phone.shouldPauseBeforeStreaming = { [unowned self] in switcher.current == .mac }
        phone.onChange = { [unowned self] in render() }
        phone.onStream = { [unowned self] pid in
            gate.phoneStreamPID = pid
            do { try gate.refresh() } catch { report(error) }
        }
        gate.onSilence = { [iPhone, bluetooth] silenced in
            iPhone.isAudible = silenced != .phone
            bluetooth.isAudible = silenced != .phone
        }
        iPhone.onChange = { [unowned self] in
            // Rebuilt so this app's own audio session is left out of the Mac mute.
            if iPhone.state == .streaming { do { try gate.refresh() } catch { report(error) } }
            render()
        }
        calls.onChange = { [unowned self] in render() }
        bluetooth.cableSerial = { [phone] in phone.serial }
        bluetooth.shouldPauseOnConnect = { [unowned self] in switcher.current == .mac }
        bluetooth.isBusy = { [unowned self] in calls.isInCall || calls.isCallOnPhone }
        bluetooth.onChange = { [unowned self] in render() }
        bluetooth.onAudioStarted = { [unowned self] in do { try gate.refresh() } catch { report(error) } }
        calls.pausePhoneMusic = { [unowned self] in await pauseMusic(on: .phone) }
        calls.refreshMute = { [unowned self] in do { try gate.refresh() } catch { report(error) } }
        registerShortcut()
        signal(SIGPIPE, SIG_IGN)
        on(SIGTERM) { NSApp.terminate(nil) }
        on(SIGINT) { NSApp.terminate(nil) }
        on(SIGUSR1) { [unowned self] in toggle() }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { self.iPhone.poll(); self.bluetooth.poll(); self.calls.poll(); self.render() } }
        if connection == .bluetooth {
            calls.transport = bluetooth
            Task { await phone.setEnabled(false); bluetooth.start() }
        }
        phone.start()
        iPhone.start()
        render()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await fader.fadeOut()
            if switcher.current == .phone { MacMusic.pause() }
            calls.select(.mac)
            await bluetooth.stop()
            await phone.stop()
            iPhone.stop()
            gate.release()
            await fader.fadeIn()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func pauseMusic(on source: Source) async {
        switch source {
        case .phone: if connection == .cable { await phone.pauseMusic() } else { bluetooth.pauseMusic() }
        case .mac: log.notice("mac pause sent: \(MacMusic.pause())")
        }
    }

    private func on(_ number: Int32, _ action: @escaping () -> Void) {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { onRunLoop(action) }
        source.resume()
        signals.append(source)
    }

    private func toggle() { select(switcher.current.other) }

    private func select(_ source: Source) {
        guard !switcher.isSwitching, source != switcher.current else { return }
        if source == .phone, isPhoneReady, !confirmLiveMicrophone() { return }
        Task {
            do {
                try await switcher.select(source)
                calls.select(switcher.current)
                lastError = nil
                log.notice("now playing from \(source.rawValue, privacy: .public)")
            } catch SwitchError.phoneNotConnected {
                NSSound.beep()
                showNotice((connection == .cable ? phone.state == .connecting : bluetooth.state == .connecting) ? "Phone connecting…" : "Phone not connected")
                log.notice("refused: phone not connected")
            } catch { report(error) }
            render()
        }
    }

    private func registerShortcut(_ shortcut: Shortcut? = nil) {
        lastError = hotKey.register(shortcut) ? nil : "\(hotKey.shortcut.label) is taken by another app. Pick another shortcut."
    }

    /// Shows why a switch was refused, next to the icon.
    private func showNotice(_ text: String) {
        notice = text
        render()
        Task {
            try? await Task.sleep(for: .seconds(3))
            notice = nil
            render()
        }
    }

    private func confirmLiveMicrophone() -> Bool {
        let users = HAL.microphoneUsers()
        guard !users.isEmpty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Your microphone is live"
        alert.informativeText = "In use by \(users.joined(separator: ", ")). You will stop hearing the meeting, but they can still hear you. Mute yourself there first."
        alert.addButton(withTitle: "Stay on Mac")
        alert.addButton(withTitle: "Switch to Phone")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func report(_ error: Error) {
        lastError = error.localizedDescription
        log.error("\(error.localizedDescription, privacy: .public)")
        render()
    }

    private func render() {
        let onPhone = switcher.current == .phone
        let warn = onPhone && (!isPhoneReady || !HAL.microphoneUsers().isEmpty)
        item.button?.image = NSImage(systemSymbolName: onPhone ? "iphone" : "laptopcomputer", accessibilityDescription: "Audio source")
        item.button?.title = notice.map { " \($0)" } ?? (onPhone ? " Phone" : " Mac") + (warn ? " ⚠︎" : "")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let target = switcher.current.other
        add(menu, target == .phone ? "Switch to Phone" : "Switch to Mac", #selector(switchNow), enabled: target == .mac || isPhoneReady)
        menu.items.last?.keyEquivalent = hotKey.shortcut.menuKey
        menu.items.last?.keyEquivalentModifierMask = hotKey.shortcut.menuModifiers
        menu.addItem(.separator())
        add(menu, "Phone", #selector(pickPhone), checked: switcher.current == .phone, enabled: isPhoneReady)
        add(menu, "Mac", #selector(pickMac), checked: switcher.current == .mac)
        menu.addItem(.separator())
        add(menu, status, nil, enabled: false)
        if let callStatus { add(menu, callStatus, nil, enabled: false) }
        if calls.isInCall {
            add(menu, "Move call to phone", #selector(moveCall))
            add(menu, "Hang up", #selector(hangUp))
        }
        if calls.isCallOnPhone { add(menu, "Move call here", #selector(takeCall)) }
        if let iPhoneStatus { add(menu, iPhoneStatus, nil, enabled: false) }
        if switcher.current == .phone, !HAL.microphoneUsers().isEmpty { add(menu, "⚠︎ Your microphone is live", nil, enabled: false) }
        if let lastError { add(menu, "⚠︎ \(lastError)", nil, enabled: false) }
        let shortcuts = NSMenu()
        for (index, shortcut) in Shortcut.all.enumerated() {
            add(shortcuts, shortcut.label, #selector(pickShortcut), checked: shortcut == hotKey.shortcut)
            shortcuts.items.last?.tag = index
        }
        let connections = NSMenu()
        for option in Connection.allCases {
            add(connections, option.label, #selector(pickConnection), checked: option == connection)
            connections.items.last?.representedObject = option.rawValue
        }
        add(menu, "Connection", nil)
        menu.items.last?.submenu = connections
        add(menu, "Shortcut", nil)
        menu.items.last?.submenu = shortcuts
        add(menu, "Use an iPhone", #selector(toggleIPhone), checked: iPhone.isEnabled)
        menu.addItem(.separator())
        add(menu, "Quit", #selector(quit))
    }

    /// Always goes through Mac mode, so a change of connection can never play out loud.
    private func use(_ new: Connection) {
        guard new != connection, !switcher.isSwitching else { return }
        Task {
            if switcher.current == .phone {
                do { try await switcher.select(.mac) } catch { return report(error) }
                calls.select(.mac)
            }
            connection = new
            UserDefaults.standard.set(new.rawValue, forKey: Connection.savedKey)
            log.notice("connection: \(new.rawValue, privacy: .public)")
            switch new {
            case .cable:
                calls.transport = cableCalls
                await bluetooth.stop()
                await phone.setEnabled(true)
            case .bluetooth:
                calls.transport = bluetooth
                await phone.setEnabled(false)
                bluetooth.start()
            }
            render()
        }
    }

    private var status: String {
        if connection == .bluetooth {
            return switch bluetooth.state {
            case .off, .connecting: "Connecting over Bluetooth…"
            case .needsPermission: "Allow Bluetooth in System Settings"
            case .notPaired: "Pair the phone in System Settings → Bluetooth"
            case .needsCable: "Plug in the cable once to set up Bluetooth"
            case .streaming: bluetooth.isHelperOld ? "Connected. Plug in the cable once to update the phone" : "Phone connected over Bluetooth"
            }
        }
        return switch phone.state {
        case .toolsMissing: "adb or scrcpy not found"
        case .disconnected: "No Android phone connected"
        case .needsApproval: "Unlock the phone and allow USB debugging"
        case .connecting: "Connecting to phone…"
        case .streaming: "Phone connected over USB"
        }
    }

    private var callStatus: String? {
        if calls.isInCall { return "On a phone call" }
        return switch calls.state {
        case .off: nil
        case .waiting: "Calls: connecting…"
        case .unsupported: "Calls: not supported by this phone"
        case .ready: "Calls: ready"
        }
    }

    private var iPhoneStatus: String? {
        switch iPhone.state {
        case .off: nil
        case .denied: "iPhone: allow Camera and Microphone in System Settings"
        case .disconnected: "iPhone: plug in, unlock and tap Trust"
        case .connecting: "iPhone: connecting…"
        case .streaming: "iPhone connected over USB"
        }
    }

    private func add(_ menu: NSMenu, _ title: String, _ action: Selector?, checked: Bool = false, enabled: Bool = true) {
        let entry = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
        entry.target = self
        entry.state = checked ? .on : .off
        menu.addItem(entry)
    }

    @objc private func pickConnection(_ sender: NSMenuItem) {
        if let new = (sender.representedObject as? String).flatMap(Connection.init) { use(new) }
    }
    @objc private func switchNow() { toggle() }
    @objc private func pickShortcut(_ sender: NSMenuItem) { registerShortcut(Shortcut.all[sender.tag]); render() }
    @objc private func pickPhone() { select(.phone) }
    @objc private func pickMac() { select(.mac) }
    @objc private func takeCall() { calls.moveHere() }
    @objc private func moveCall() { calls.moveToPhone() }
    @objc private func hangUp() { calls.hangUp() }
    @objc private func toggleIPhone() { iPhone.setEnabled(!iPhone.isEnabled) }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// Quit and alerts run a nested run loop, which would stall the main queue if started from one of its blocks.
func onRunLoop(_ action: @escaping () -> Void) {
    RunLoop.main.perform(inModes: [.common], block: action)
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { App() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
