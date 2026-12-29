import XCTest
import StayWiredCore

final class TimeSquashTests: XCTestCase {
    func testShortensWithoutClicksOrPitchChange() {
        let tone = (0..<1920).map { Float(sin(Double($0) * 2 * .pi * 440 / 48000)) * 0.5 }
        let out = TimeSquash.shorten([tone, tone])
        XCTAssertEqual(out[0].count, out[1].count)
        XCTAssertLessThanOrEqual(out[0].count, 1920 - 480)
        let steepest = zip(tone, tone.dropFirst()).map { abs($0 - $1) }.max()!
        XCTAssertLessThan(zip(out[0], out[0].dropFirst()).map { abs($0 - $1) }.max()!, steepest * 1.3)
        XCTAssertEqual(out[0].last, tone.last)
    }

    func testShortInputIsLeftAlone() {
        XCTAssertEqual(TimeSquash.shorten([[1, 2, 3]]), [[1, 2, 3]])
    }

    func testReserveGrowsWithGapsAndShrinksWhenCalm() {
        var trimmer = DelayTrimmer(target: 8, largest: 20, step: 8, calm: 10)
        trimmer.gap()
        XCTAssertEqual(trimmer.target, 16)
        trimmer.gap()
        XCTAssertEqual(trimmer.target, 20)
        for _ in 0..<50 { _ = trimmer.shouldTrim(waiting: 30) }
        XCTAssertEqual(trimmer.target, 15)
        for _ in 0..<500 { _ = trimmer.shouldTrim(waiting: 30) }
        XCTAssertEqual(trimmer.target, 8)
    }

    func testTrimsOnlyWhileTheReserveIsNeverUsed() {
        var steady = DelayTrimmer(target: 8, window: 10, spacing: 2)
        XCTAssertFalse((0..<100).contains { _ in steady.shouldTrim(waiting: 8) })
        var jumpy = DelayTrimmer(target: 8, window: 10, spacing: 2)
        XCTAssertFalse((0..<100).contains { jumpy.shouldTrim(waiting: $0 % 10 == 0 ? 2 : 30) })
        var late = DelayTrimmer(target: 8, window: 10, spacing: 2)
        XCTAssertEqual((0..<30).filter { _ in late.shouldTrim(waiting: 40) }.count, 11)
        XCTAssertFalse(late.shouldTrim(waiting: 8))
    }
}
