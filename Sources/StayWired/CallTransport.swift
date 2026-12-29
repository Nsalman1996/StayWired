import StayWiredCore
import Foundation

/// How call status, call audio and call keys reach the phone.
@MainActor protocol CallTransport: AnyObject {
    var isAvailable: Bool { get }
    /// Reports status lines such as "supported true" and "mode 2" until `ended` or `stopWatching`.
    func watch(line: @escaping (String) -> Void, ended: @escaping () -> Void)
    func stopWatching()
    /// Can be opened while the phone rings. Returns what sends your voice, as 16 kHz mono 16-bit PCM.
    func openAudio(caller: @escaping (Data) -> Void, ended: @escaping () -> Void) -> ((Data) -> Void)?
    func closeAudio()
    func answer()
    func hangUp()
    func keepMusicPaused()
}

/// Uses short-lived helper processes over the cable.
@MainActor final class CableCallTransport: CallTransport {
    private static let remoteJar = "/data/local/tmp/staywired-call.jar"
    /// Waits for the music app to resume after a call, then pauses it once.
    private static let keepPaused = "for i in $(seq 1 15); do if dumpsys media_session | grep -q state=PLAYING; then cmd media_session dispatch pause; break; fi; sleep 0.2; done"

    private let serial: () -> String?
    private var watcher: Process?
    private var watcherInput: Pipe?
    private var bridge: Process?

    init(serial: @escaping () -> String?) { self.serial = serial }

    var isAvailable: Bool { serial() != nil && Tools.adb != nil }

    func watch(line: @escaping (String) -> Void, ended: @escaping () -> Void) {
        guard let serial = serial(), let adb = Tools.adb, let jar = Tools.phoneHelper else { ended(); return }
        let process = Process(), input = Pipe(), output = Pipe()
        watcher = process
        watcherInput = input
        let finish = {
            guard self.watcher === process else { return }
            self.watcher = nil
            self.watcherInput = nil
            ended()
        }
        Task {
            await Tools.run(adb, ["-s", serial, "push", jar.path, Self.remoteJar])
            guard watcher === process else { return }
            process.executableURL = adb
            process.arguments = Self.helper(serial, "watch")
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
                    lines.forEach(line)
                }
            }
            process.terminationHandler = { _ in DispatchQueue.main.async(execute: finish) }
            do { try process.run() } catch { finish() }
        }
    }

    func stopWatching() {
        let old = watcher
        watcher = nil
        watcherInput = nil
        if old?.isRunning == true { old?.terminate() }
    }

    func openAudio(caller: @escaping (Data) -> Void, ended: @escaping () -> Void) -> ((Data) -> Void)? {
        guard bridge == nil, let serial = serial(), let adb = Tools.adb else { return nil }
        let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        process.executableURL = adb
        process.arguments = Self.helper(serial, "bridge")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { caller(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            log.notice("calls: bridge: \(String(decoding: data, as: UTF8.self), privacy: .public)")
        }
        process.terminationHandler = { _ in
            DispatchQueue.main.async {
                guard self.bridge === process else { return }
                self.bridge = nil
                ended()
            }
        }
        do { try process.run() } catch {
            log.error("calls: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        bridge = process
        let writer = DispatchQueue(label: "io.github.nsalman1996.staywired.call-voice")
        return { voice in writer.async { try? input.fileHandleForWriting.write(contentsOf: voice) } }
    }

    func closeAudio() {
        let old = bridge
        bridge = nil
        if old?.isRunning == true { old?.terminate() }
    }

    func answer() { shell(["input", "keyevent", "KEYCODE_CALL"]) }
    func hangUp() { shell(["input", "keyevent", "KEYCODE_ENDCALL"]) }
    func keepMusicPaused() { shell([Self.keepPaused]) }

    private func shell(_ command: [String]) {
        guard let adb = Tools.adb, let serial = serial() else { return }
        Task { await Tools.run(adb, ["-s", serial, "shell"] + command) }
    }

    private static func helper(_ serial: String, _ mode: String) -> [String] {
        ["-s", serial, "shell", "-T", "chmod 600 \(remoteJar); CLASSPATH=\(remoteJar) exec app_process / staywired.CallBridge \(mode)"]
    }
}
