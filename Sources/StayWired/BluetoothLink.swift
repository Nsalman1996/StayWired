import StayWiredCore
import CoreBluetooth
import Foundation
import IOBluetooth

/// The phone's music and calls over a private Bluetooth link to the StayWired helper on the phone.
/// The helper is started once over the cable and keeps running until the phone restarts.
@MainActor final class BluetoothLink: NSObject, @preconcurrency IOBluetoothRFCOMMChannelDelegate {
    enum State { case off, needsPermission, notPaired, needsCable, connecting, streaming }

    private(set) var state: State = .off { didSet { if state != oldValue { log.notice("bluetooth: \(String(describing: self.state), privacy: .public)"); onChange() } } }
    var onChange: () -> Void = {}
    /// Called when this app's own audio session exists, so it can be left out of the Mac mute.
    var onAudioStarted: () -> Void = {}
    var cableSerial: () -> String? = { nil }
    var shouldPauseOnConnect: () -> Bool = { true }
    var isAudible = false { didSet { player?.volume = isAudible ? 1 : 0 } }

/// Fixed, because macOS answers service lookups from an old list. The phone's helper uses the same ones.
    private static let channels: [BluetoothRFCOMMChannelID] = [29, 28, 27, 26, 25, 24]
    private static let channelKey = "bluetoothChannel"
    private static let remoteJar = "/data/local/tmp/staywired-agent.jar"
    private static let lastPhoneKey = "bluetoothPhone"
    private static let lostAfter: TimeInterval = 4
    /// 40 ms of speech, small enough for one Bluetooth packet. macOS refuses larger writes.
    private static let voiceChunk = 640

    private let key: LinkKey
    private let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    private var permissionRequest: CBCentralManager?
    private var channel: IOBluetoothRFCOMMChannel?
    private var device: IOBluetoothDevice?
    private var parser = FrameParser()
    private var crypto: LinkCrypto?
    private var isTrusted = false
    private var lastHeard = Date.distantPast
    private var openChannel: BluetoothRFCOMMChannelID = 0
    private var attempt = 0, retryAt = Date.distantPast, setUpAt = Date.distantPast
    private var isSettingUp = false
    /// Works, but misses fixes until the cable is plugged in once.
    private(set) var isHelperOld = false
    /// True while replacing the helper would cut something off.
    var isBusy: () -> Bool = { false }
    private var unsent = 0
    private var player: OpusPlayer?
    private var heartbeat: Timer?
    private var beats = 0
    /// Most packets seen waiting on the phone since the last log line.
    private var phoneQueue = 0
    /// Worst times in ms since the last log line: a Bluetooth write and a wait for sound on the phone, and extra travel time.
    private var slowestWrite = 0, slowestCapture = 0, latest = 0
    private var fastestTrip: Int?
    private var epoch: UInt8 = 0

    private var lines: [String] = []
    private var onLine: ((String) -> Void)?
    private var onWatchEnded: (() -> Void)?
    private var onCaller: ((Data) -> Void)?
    private var onAudioEnded: (() -> Void)?

    override init() {
        key = Self.loadKey()
        super.init()
    }

    /// Kept in a file only this user can read. It never leaves the Mac except over the cable.
    private static func loadKey() -> LinkKey {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/StayWired")
        let file = folder.appendingPathComponent("bluetooth.key")
        if let saved = (try? Data(contentsOf: file)).flatMap(LinkKey.init) { return saved }
        let key = LinkKey()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !FileManager.default.createFile(atPath: file.path, contents: key.bytes, attributes: [.posixPermissions: 0o600]) {
            log.error("bluetooth: the key could not be saved")
        }
        return key
    }

    func start() {
        guard state == .off else { return }
        attempt = 0
        retryAt = .distantPast
        state = .connecting
        poll()
    }

    func stop() async {
        guard state != .off else { return }
        if isTrusted {
            command("pause")
            try? await Task.sleep(for: .milliseconds(400))
        }
        state = .off
        close()
    }

    func pauseMusic() { command("pause") }

    /// Connects, reconnects, and restarts the phone's helper when the cable is in.
    func poll() {
        if isHelperOld, isTrusted, cableSerial() != nil, !isBusy() {
            isHelperOld = false
            setUpAt = .distantPast
            lost("replacing the old helper")
            setUpPhone()
        }
        guard state != .off, channel == nil, !isSettingUp, Date() >= retryAt else { return }
        // IOBluetooth blocks the main thread while its permission prompt is open, so ask through CoreBluetooth first.
        guard CBManager.authorization == .allowedAlways else {
            if permissionRequest == nil { permissionRequest = CBCentralManager(delegate: nil, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false]) }
            state = .needsPermission
            return
        }
        permissionRequest = nil
        if state == .needsPermission || state == .notPaired { state = .connecting }
        let last = UserDefaults.standard.string(forKey: Self.lastPhoneKey)
        let phones = ((IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? [])
            .filter { $0.deviceClassMajor == kBluetoothDeviceClassMajorPhone }.sorted { a, _ in a.addressString == last }
        guard !phones.isEmpty else { state = .notPaired; return }
        // A phone can be listed twice after pairing again, so a failed entry gives way to the next.
        let phone = phones[attempt % phones.count]
        attempt += 1
        retryAt = Date().addingTimeInterval(12)
        device = phone
        parser = FrameParser()
        crypto = nil
        isTrusted = false
        lastHeard = Date()
        // The channel learned during setup goes first. It changes only if the phone's Bluetooth is turned off and on.
        let known = BluetoothRFCOMMChannelID(UserDefaults.standard.integer(forKey: Self.channelKey))
        let order = Self.channels.filter { $0 == known } + Self.channels.filter { $0 != known }
        let id = order[(attempt - 1) / phones.count % order.count]
        openChannel = id
        log.notice("bluetooth: connecting on channel \(id), already in range \(phone.isConnected())")
        guard phone.openRFCOMMChannelAsync(&channel, withChannelID: id, delegate: self) == kIOReturnSuccess else {
            channel = nil
            return failed("open")
        }
        startHeartbeat()
    }

    private func failed(_ reason: String) {
        log.notice("bluetooth: \(reason, privacy: .public)")
        close()
        retryAt = Date().addingTimeInterval(2)
        if cableSerial() != nil { setUpPhone() } else if state != .off, attempt >= 2 { state = .needsCable }
    }

    /// Starts the helper on the phone over the cable. It then no longer needs the cable.
    private func setUpPhone() {
        guard !isSettingUp, Date().timeIntervalSince(setUpAt) > 30, let serial = cableSerial(), let adb = Tools.adb, let jar = Tools.phoneHelper else { return }
        isSettingUp = true
        setUpAt = Date()
        state = .connecting
        log.notice("bluetooth: starting the phone helper over the cable")
        Task {
            await Tools.run(adb, ["-s", serial, "shell", "pkill -f 'staywired[.]Agent'"])
            await Tools.run(adb, ["-s", serial, "push", jar.path, Self.remoteJar])
            // The key goes through standard input, so it never shows up in a list of commands.
            await Tools.run(adb, ["-s", serial, "shell", "-T",
                "chmod 600 \(Self.remoteJar); umask 077; rm -f /data/local/tmp/staywired-agent.log; read k; STAYWIRED_KEY=$k STAYWIRED_VERSION=\(version) CLASSPATH=\(Self.remoteJar) setsid nohup app_process / staywired.Agent >/data/local/tmp/staywired-agent.log 2>&1 </dev/null &"],
                input: Data((key.hex + "\n").utf8))
            try? await Task.sleep(for: .seconds(3))
            let report = await Tools.output(adb, ["-s", serial, "shell", "cat /data/local/tmp/staywired-agent.log"])
            if let channel = report.components(separatedBy: "listening on ").last.flatMap({ Int($0.prefix { $0.isNumber }) }) {
                log.notice("bluetooth: helper is on channel \(channel)")
                UserDefaults.standard.set(channel, forKey: Self.channelKey)
            } else {
                log.error("bluetooth: the helper did not start: \(report, privacy: .public)")
            }
            attempt = 0
            isSettingUp = false
            retryAt = .distantPast
            poll()
        }
    }

    // MARK: Link

    func rfcommChannelOpenComplete(_ opened: IOBluetoothRFCOMMChannel!, status: IOReturn) {
        guard opened === channel else { return }
        guard status == kIOReturnSuccess else { return failed("open failed \(String(UInt32(bitPattern: status), radix: 16))") }
        lastHeard = Date()
    }

    func rfcommChannelData(_ from: IOBluetoothRFCOMMChannel!, data: UnsafeMutableRawPointer!, length: Int) {
        guard from === channel else { return }
        lastHeard = Date()
        for frame in parser.append(Data(bytes: data, count: length)) { received(frame) }
    }

    func rfcommChannelClosed(_ closed: IOBluetoothRFCOMMChannel!) {
        guard closed === channel else { return }
        lost("link closed")
    }

    func rfcommChannelWriteComplete(_ from: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status: IOReturn) {
        refcon?.deallocate()
        unsent = max(0, unsent - 1)
    }

    private func received(_ frame: Frame) {
        switch frame.type {
        case "K" where !isTrusted && crypto == nil:
            guard frame.payload.count == LinkCrypto.publicKeyBytes, let new = try? LinkCrypto(key: key, phone: frame.payload) else { return lost("bad key from the phone") }
            crypto = new
            write(Frame("A", new.publicKey + new.proof(role: "computer")).encoded)
        case "A" where !isTrusted && crypto != nil:
            guard crypto?.isProof(frame.payload, role: "phone") == true else { return lost("the phone does not know the key") }
            trusted()
        case "N" where !isTrusted: lost("the phone helper is too old")
        case "E" where isTrusted:
            // Fails, and ends the connection, if anything about the message was changed.
            guard let message = try? crypto?.open(frame.payload), let type = message.first else { return lost("a message failed its check") }
            opened(Frame(Character(UnicodeScalar(type)), Data(message.dropFirst())))
        default: lost("unprotected message")
        }
    }

    private func opened(_ frame: Frame) {
        switch frame.type {
        case "B":
            guard let bundle = MusicBundle(frame.payload), bundle.epoch == epoch else { return }
            measureDelay(bundle.capturedAt)
            for packet in bundle.packets { player?.play(packet.sound, capturedAt: packet.gain) }
        case "Q" where frame.payload.count == 1:
            epoch = frame.payload[frame.payload.startIndex]
            player?.interrupt()
        case "L" where frame.payload.count == 2: player?.setPhoneVolume(Self.gain(frame.payload))
        case "C": onCaller?(MuLaw.decode(frame.payload))
        case "P":
            let report = [UInt8](frame.payload)
            guard report.count == 3 else { return }
            phoneQueue = max(phoneQueue, Int(report[0]))
            slowestWrite = max(slowestWrite, Int(report[1]) * 10)
            slowestCapture = max(slowestCapture, Int(report[2]) * 10)
        case "S": status(String(decoding: frame.payload, as: UTF8.self))
        default: break
        }
    }

    /// How much later than the quickest one this bundle arrived. The two clocks need not agree for that.
    private func measureDelay(_ capturedAt: UInt16) {
        let trip = Int(UInt16(truncatingIfNeeded: Int(Date().timeIntervalSince1970 * 1000)) &- capturedAt)
        let best = fastestTrip ?? trip
        let extra = Int(Int16(truncatingIfNeeded: trip - best))
        if extra < 0 { fastestTrip = trip } else { fastestTrip = best; latest = max(latest, extra) }
    }

    private static func gain(_ payload: Data) -> Float {
        Float(Int(payload[payload.startIndex]) << 8 | Int(payload[payload.startIndex + 1])) / 65535
    }

    private func trusted() {
        isTrusted = true
        attempt = 0
        UserDefaults.standard.set(device?.addressString, forKey: Self.lastPhoneKey)
        UserDefaults.standard.set(Int(openChannel), forKey: Self.channelKey)
        if shouldPauseOnConnect() { command("pause") }
        let new = OpusPlayer()
        new?.volume = isAudible ? 1 : 0
        do { try new?.start() } catch { log.error("bluetooth: \(error.localizedDescription, privacy: .public)") }
        player = new
        epoch = 0
        fastestTrip = nil
        onAudioStarted()
        state = .streaming
    }

    private func status(_ line: String) {
        if line.hasPrefix("version ") {
            // An update to this app needs the matching helper, which can only be replaced over the cable.
            isHelperOld = line != "version \(version)"
            if isHelperOld { log.notice("bluetooth: the phone helper is \(line, privacy: .public), this app is \(self.version, privacy: .public)"); onChange() }
        } else if line == "call-audio ended" {
            let ended = onAudioEnded
            onCaller = nil
            onAudioEnded = nil
            ended?()
        } else {
            // Kept so that a watcher that starts later learns the current state.
            lines.removeAll { $0.prefix(4) == line.prefix(4) }
            lines.append(line)
            onLine?(line)
        }
    }

    private func startHeartbeat() {
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard self.channel != nil else { return }
                if Date().timeIntervalSince(self.lastHeard) > Self.lostAfter { return self.lost("phone out of reach") }
                if self.isTrusted { self.send(Frame("P")) }
                self.beats += 1
                if self.beats % 10 == 0, let player = self.player, player.packets > 0 { log.notice("bluetooth: music \(player.takeStats(), privacy: .public), phone queue \(self.phoneQueue * 60) ms, slowest write \(self.slowestWrite) ms, slowest capture \(self.slowestCapture) ms, latest arrival +\(self.latest) ms"); self.phoneQueue = 0; self.slowestWrite = 0; self.slowestCapture = 0; self.latest = 0 }
            }
        }
    }

    private func lost(_ reason: String) {
        let wasTrusted = isTrusted
        if !wasTrusted { return failed(reason) }
        log.notice("bluetooth: \(reason, privacy: .public)")
        close()
        retryAt = Date().addingTimeInterval(3)
        if state != .off { state = .connecting }
    }

    private func close() {
        heartbeat?.invalidate()
        heartbeat = nil
        let old = channel
        channel = nil
        crypto = nil
        isTrusted = false
        unsent = 0
        old?.setDelegate(nil)
        old?.close()
        player?.stop()
        player = nil
        lines = []
        let ended = onWatchEnded
        onLine = nil
        onWatchEnded = nil
        onCaller = nil
        onAudioEnded = nil
        ended?()
    }

    private func send(_ frame: Frame) {
        let message = Data([frame.type.asciiValue ?? 0]) + frame.payload
        guard isTrusted, let sealed = try? crypto?.seal(message) else { return }
        write(Frame("E", sealed).encoded)
    }

    private func write(_ data: Data) {
        guard let channel else { return }
        let copy = UnsafeMutableRawPointer.allocate(byteCount: data.count, alignment: 1)
        data.copyBytes(to: copy.assumingMemoryBound(to: UInt8.self), count: data.count)
        unsent += 1
        let status = channel.writeAsync(copy, length: UInt16(data.count), refcon: copy)
        if status != kIOReturnSuccess {
            copy.deallocate()
            unsent -= 1
            // The phone would refuse everything after a missing message, so start over.
            lost("write failed \(String(UInt32(bitPattern: status), radix: 16)), \(data.count) bytes")
        }
    }

    private func command(_ name: String) {
        if isTrusted { send(Frame("X", Data(name.utf8))) }
    }
}

extension BluetoothLink: CallTransport {
    var isAvailable: Bool { isTrusted }

    func watch(line: @escaping (String) -> Void, ended: @escaping () -> Void) {
        onLine = line
        onWatchEnded = ended
        let known = lines
        DispatchQueue.main.async { known.forEach(line) }
    }

    func stopWatching() {
        onLine = nil
        onWatchEnded = nil
    }

    func openAudio(caller: @escaping (Data) -> Void, ended: @escaping () -> Void) -> ((Data) -> Void)? {
        guard isTrusted else { return nil }
        onCaller = caller
        onAudioEnded = ended
        command("call-start")
        return { [weak self] voice in
            DispatchQueue.main.async {
                // Late speech is dropped, so the conversation does not drift behind.
                guard let self, self.unsent < 24 else { return }
                let coded = MuLaw.encode(voice)
                for start in stride(from: 0, to: coded.count, by: Self.voiceChunk) {
                    self.send(Frame("V", Data(coded[start..<min(start + Self.voiceChunk, coded.count)])))
                }
            }
        }
    }

    func closeAudio() {
        onCaller = nil
        onAudioEnded = nil
        command("call-stop")
    }

    func answer() { command("answer") }
    func hangUp() { command("end") }
    func keepMusicPaused() { command("keep-paused") }
}
