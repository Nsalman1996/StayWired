import StayWiredCore
import Foundation
import os

let log = Logger(subsystem: "io.github.nsalman1996.staywired", category: "app")

enum Tools {
    static let adb = find("adb", ["Library/Android/sdk/platform-tools"])
    static let phoneHelper = Bundle.main.url(forResource: "call-bridge", withExtension: "jar")
    static let scrcpy = find("scrcpy", [".homebrew/bin"])

    /// Runs a command to its end, or for 8 seconds at most.
    static func run(_ executable: URL, _ arguments: [String], input: Data? = nil) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let process = Process(), pipe = Pipe()
            process.executableURL = executable
            process.arguments = arguments
            process.standardInput = input == nil ? FileHandle.nullDevice : pipe
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { _ in done.resume() }
            do {
                try process.run()
                if let input {
                    try? pipe.fileHandleForWriting.write(contentsOf: input)
                    try? pipe.fileHandleForWriting.close()
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if process.isRunning { process.terminate() } }
            } catch { process.terminationHandler = nil; done.resume() }
        }
    }

    /// What a short command prints, or nothing if it fails.
    static func output(_ executable: URL, _ arguments: [String]) async -> String {
        await withCheckedContinuation { (done: CheckedContinuation<String, Never>) in
            DispatchQueue.global().async {
                let process = Process(), pipe = Pipe()
                process.executableURL = executable
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return done.resume(returning: "") }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                done.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }

    private static func find(_ name: String, _ homeDirs: [String]) -> URL? {
        let dirs = homeDirs.map { NSHomeDirectory() + "/" + $0 } + ["/opt/homebrew/bin", "/usr/local/bin"]
        let configured = UserDefaults.standard.string(forKey: name + "Path").map { [URL(fileURLWithPath: $0)] } ?? []
        return (configured + dirs.map { URL(fileURLWithPath: $0).appendingPathComponent(name) })
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

/// Watches for a USB phone and keeps one audio-only scrcpy stream open to it.
/// A helper process that acts only if this app or the USB link vanishes without a clean `dismiss()`.
@MainActor final class Guard {
    private let process = Process()
    private let input = Pipe()
    var isRunning: Bool { process.isRunning }

    init(_ executable: URL, _ arguments: [String]) {
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { log.error("guard: \(error.localizedDescription, privacy: .public)") }
    }

    func dismiss() {
        try? input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
    }
}

@MainActor final class PhoneLink {
    enum State: Equatable {
        case toolsMissing, disconnected, needsApproval, connecting, streaming
    }

    private(set) var state: State = .disconnected { didSet { if state != oldValue { log.notice("phone: \(String(describing: self.state), privacy: .public)"); onChange() } } }
    var onChange: () -> Void = {}
    /// Called as soon as the stream has an audio session, and with nil when it ends.
    var onStream: (pid_t?) -> Void = { _ in }
    var shouldPauseBeforeStreaming: () -> Bool = { true }

    private var tracker: Process?
    private var stream: Process?
    private(set) var serial: String?
    private var phoneGuard: Guard?
    private var streamGuard: Guard?
    private var stopping = false
    /// When off, the cable is only watched, so that it can set up a Bluetooth phone.
    private var isEnabled = true

    func start() {
        guard let adb = Tools.adb, Tools.scrcpy != nil else { state = .toolsMissing; return }
        let process = Process(), pipe = Pipe()
        process.executableURL = adb
        process.arguments = ["track-devices"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        nonisolated(unsafe) var parser = ADBTrackParser()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            let lists = parser.append(data)
            DispatchQueue.main.async { lists.forEach { self.update($0) } }
        }
        process.terminationHandler = { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if !self.stopping { self.start() } }
        }
        do { try process.run(); tracker = process } catch { log.error("adb: \(error.localizedDescription, privacy: .public)") }
    }

    func pauseMusic() async {
        guard let serial else { return }
        await adb(["-s", serial, "shell", "cmd", "media_session", "dispatch", "pause"])
    }

    func stop() async {
        stopping = true
        await pauseMusic()
        phoneGuard?.dismiss()
        tracker?.terminate()
        stream?.terminate()
        stream?.waitUntilExit()
    }

    func setEnabled(_ enabled: Bool) async {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            if let serial { await openStream(serial) }
        } else {
            if stream != nil { await pauseMusic() }
            phoneGuard?.dismiss()
            phoneGuard = nil
            stream?.terminate()
        }
    }

    private func update(_ devices: [ADBDevice]) {
        let usb = devices.filter(\.isUSB)
        guard let ready = usb.first(where: { $0.serial == serial && $0.isReady }) ?? usb.first(where: \.isReady) else {
            serial = nil
            stream?.terminate()
            state = usb.contains { $0.state == "unauthorized" } ? .needsApproval : .disconnected
            return
        }
        serial = ready.serial
        if stream == nil { Task { await openStream(ready.serial) } }
    }

    private func openStream(_ target: String) async {
        guard isEnabled, stream == nil, !stopping, let scrcpy = Tools.scrcpy, let adb = Tools.adb else { return }
        let process = Process()
        stream = process
        state = .connecting
        if shouldPauseBeforeStreaming() { await pauseMusic() }
        if phoneGuard?.isRunning != true {
            // Runs on the phone, so it can still pause playback after the cable is pulled.
            phoneGuard = Guard(adb, ["-s", target, "shell", "-T", "trap '' HUP PIPE; read x || cmd media_session dispatch pause"])
        }
        process.executableURL = scrcpy
        process.arguments = ["--serial=\(target)", "--no-video", "--no-window", "--no-control", "--require-audio", "--audio-source=output"]
        process.environment = ProcessInfo.processInfo.environment.merging(["ADB": adb.path]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { ended in
            DispatchQueue.main.async { self.streamEnded(ended) }
        }
        do { try process.run() } catch {
            log.error("scrcpy: \(error.localizedDescription, privacy: .public)")
            stream = nil
            state = .disconnected
            return
        }
        streamGuard = Guard(URL(fileURLWithPath: "/bin/sh"), ["-c", "read x || kill \"$1\"", "sh", String(process.processIdentifier)])
        for _ in 0..<750 where process.isRunning {
            if HAL.processObject(pid: process.processIdentifier) != nil {
                onStream(process.processIdentifier)
                state = .streaming
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        if process.isRunning { process.terminate() }
    }

    private func streamEnded(_ process: Process) {
        guard stream === process else { return }
        log.notice("scrcpy ended with status \(process.terminationStatus)")
        stream = nil
        streamGuard?.dismiss()
        streamGuard = nil
        onStream(nil)
        guard !stopping, isEnabled, serial != nil else {
            if state != .needsApproval { state = .disconnected }
            return
        }
        // The phone falls back to its own speaker once the stream is gone.
        state = .connecting
        Task {
            await pauseMusic()
            try? await Task.sleep(for: .seconds(3))
            if let serial { await openStream(serial) }
        }
    }

    private func adb(_ arguments: [String]) async {
        guard let adb = Tools.adb else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let process = Process()
            process.executableURL = adb
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { p in
                log.notice("adb pause exit \(p.terminationStatus)")
                done.resume()
            }
            do {
                try process.run()
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if process.isRunning { process.terminate() } }
            } catch { process.terminationHandler = nil; done.resume() }
        }
    }
}
