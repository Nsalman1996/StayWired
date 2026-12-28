import XCTest
import StayWiredCore

final class CallFlowTests: XCTestCase {
    func testPhoneModeAnswersHereAndPausesMusic() {
        var flow = CallFlow()
        XCTAssertEqual(flow.select(.phone), [.connect])
        XCTAssertEqual(flow.ringing(true), [.showPrompt, .prepare])
        XCTAssertEqual(flow.ringing(true), [])
        XCTAssertEqual(flow.audio(isHere: true), [.showInCall, .refreshMute, .pausePhoneMusic])
        XCTAssertEqual(flow.audio(isHere: false), [.hidePrompt])
        XCTAssertFalse(flow.isAudioHere)
    }

    func testMacModeLeavesCallsOnThePhone() {
        var flow = CallFlow()
        XCTAssertEqual(flow.ringing(true), [])
        XCTAssertEqual(flow.audio(isHere: true), [.disconnect])
        XCTAssertFalse(flow.isAudioHere)
    }

    func testSwitchingToMacHandsTheCallBack() {
        var flow = CallFlow()
        _ = flow.select(.phone)
        _ = flow.audio(isHere: true)
        XCTAssertEqual(flow.select(.mac), [.hidePrompt, .disconnect])
        XCTAssertFalse(flow.isAudioHere)
    }

    func testCallAlreadyInProgressMovesHereOnceLinked() {
        var flow = CallFlow()
        _ = flow.select(.phone)
        XCTAssertEqual(flow.active(true), [])
        XCTAssertEqual(flow.linked(), [.moveHere])
    }

    func testCallLeftOnPhoneIsNotPulledBack() {
        var flow = CallFlow()
        _ = flow.select(.phone)
        _ = flow.linked()
        _ = flow.ringing(true)
        flow.leaveOnPhone()
        XCTAssertEqual(flow.active(true), [])
        XCTAssertEqual(flow.takeHere(), [.moveHere])
        XCTAssertEqual(flow.active(false), [])
        XCTAssertEqual(flow.active(true), [.moveHere])
    }

    func testMusicStaysPausedAfterACallTakenHere() {
        var flow = CallFlow()
        _ = flow.select(.phone)
        _ = flow.linked()
        _ = flow.active(true)
        _ = flow.audio(isHere: true)
        _ = flow.audio(isHere: false)
        XCTAssertEqual(flow.active(false), [.keepMusicPaused])
        _ = flow.active(true)
        XCTAssertEqual(flow.active(false), [])
    }

    func testCallAnsweredOnThePhoneMovesHereAndSwapsThePrompt() {
        var flow = CallFlow()
        _ = flow.select(.phone)
        _ = flow.linked()
        XCTAssertEqual(flow.ringing(true), [.showPrompt, .prepare])
        XCTAssertEqual(flow.ringing(false), [.hidePrompt])
        XCTAssertEqual(flow.active(true), [.moveHere])
        XCTAssertEqual(flow.audio(isHere: true).first, .showInCall)
    }

    func testLostLinkClearsTheCall() {
        var flow = CallFlow()
        _ = flow.select(.phone)
        _ = flow.ringing(true)
        XCTAssertEqual(flow.linkLost(), [.hidePrompt])
        XCTAssertEqual(flow.ringing(true), [.showPrompt, .prepare])
    }
}
