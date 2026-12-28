import XCTest
@testable import AudioSwitchCore

@MainActor private final class Recorder: AudioGate, MusicControl, Fader {
    struct Failure: Error {}
    var events: [String] = []
    var failGate = false
    func silence(_ source: Source) throws {
        if failGate { throw Failure() }
        events.append("silence \(source)")
    }
    func pauseMusic(on source: Source) async { events.append("pause \(source)") }
    func fadeOut() async { events.append("out"); await Task.yield() }
    func fadeIn() async { events.append("in") }
}

@MainActor final class SwitcherTests: XCTestCase {
    private func make(ready: Bool = true) -> (Switcher, Recorder) {
        let r = Recorder()
        let s = Switcher(gate: r, music: r, fader: r)
        s.isPhoneReady = { ready }
        return (s, r)
    }

    func testOldSourceIsSilencedAndPausedBeforeFadeIn() async throws {
        let (s, r) = make()
        try await s.select(.phone)
        XCTAssertEqual(r.events, ["out", "silence mac", "pause mac", "in"])
        r.events = []
        try await s.select(.mac)
        XCTAssertEqual(r.events, ["out", "silence phone", "pause phone", "in"])
        XCTAssertEqual(s.current, .mac)
    }

    func testPhoneIsRefusedWhenNotConnected() async {
        let (s, r) = make(ready: false)
        do { try await s.select(.phone); XCTFail("expected refusal") } catch {
            XCTAssertEqual(error as? SwitchError, .phoneNotConnected)
        }
        XCTAssertEqual(r.events, [])
        XCTAssertEqual(s.current, .mac)
    }

    func testGateFailureKeepsCurrentSourceAndRestoresVolume() async {
        let (s, r) = make()
        r.failGate = true
        do { try await s.select(.phone); XCTFail("expected failure") } catch {}
        XCTAssertEqual(r.events, ["out", "in"])
        XCTAssertEqual(s.current, .mac)
        XCTAssertFalse(s.isSwitching)
    }

    func testSelectingCurrentSourceDoesNothing() async throws {
        let (s, r) = make()
        try await s.select(.mac)
        XCTAssertEqual(r.events, [])
    }

    func testOverlappingSwitchIsIgnored() async throws {
        let (s, r) = make()
        async let first: Void = s.select(.phone)
        async let second: Void = s.select(.phone)
        _ = try await (first, second)
        XCTAssertEqual(r.events.filter { $0 == "out" }.count, 1)
    }
}

final class ADBTests: XCTestCase {
    private func frame(_ s: String) -> Data { Data((String(format: "%04x", s.utf8.count) + s).utf8) }

    func testParsesSplitAndBackToBackFrames() {
        var p = ADBTrackParser()
        let data = frame("ABC123\tdevice\n") + frame("")
        XCTAssertEqual(p.append(data.prefix(7)), [])
        XCTAssertEqual(p.append(data.dropFirst(7)), [[ADBDevice(serial: "ABC123", state: "device")], []])
    }

    func testOnlyUSBDevicesAreAccepted() {
        XCTAssertTrue(ADBDevice(serial: "ABC123", state: "device").isUSB)
        for s in ["192.168.1.4:5555", "adb-ABC-xyz._adb-tls-connect._tcp", "emulator-5554"] {
            XCTAssertFalse(ADBDevice(serial: s, state: "device").isUSB)
        }
        XCTAssertFalse(ADBDevice(serial: "ABC123", state: "unauthorized").isReady)
    }
}
