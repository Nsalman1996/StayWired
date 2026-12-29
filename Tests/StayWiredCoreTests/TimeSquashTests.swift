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
        var trimmer = DelayTrimmer(reserve: 8, smallest: 8, largest: 20, step: 8, calm: 10)
        trimmer.gap()
        XCTAssertEqual(trimmer.reserve, 16)
        trimmer.gap()
        XCTAssertEqual(trimmer.reserve, 20)
        for _ in 0..<50 { _ = trimmer.shouldTrim(waiting: 30) }
        XCTAssertEqual(trimmer.reserve, 15)
        for _ in 0..<500 { _ = trimmer.shouldTrim(waiting: 30) }
        XCTAssertEqual(trimmer.reserve, 8)
    }

    func testTrimsOnlyWhatIsNeverUsed() {
        func trims(_ count: Int, silent: Bool = false, waiting: (Int) -> Int) -> Int {
            var trimmer = DelayTrimmer(reserve: 30, smallest: 25, largest: 50, margin: 8, window: 100, spacing: 50)
            return (0..<count).filter { trimmer.shouldTrim(waiting: waiting($0), isSilent: silent) }.count
        }
        XCTAssertEqual(trims(1000) { _ in 8 }, 0)
        XCTAssertEqual(trims(1000) { $0 % 100 == 50 ? 3 : 40 }, 0)
        // At most one short cut a second during music, and freely in silence.
        XCTAssertLessThanOrEqual(trims(1000) { _ in 40 }, 20)
        XCTAssertGreaterThan(trims(1000) { _ in 40 }, 10)
        XCTAssertGreaterThan(trims(1000, silent: true) { _ in 40 }, 800)
        // Silence between songs must not use up the reserve.
        XCTAssertEqual(trims(1000, silent: true) { _ in 30 }, 0)
    }
}
