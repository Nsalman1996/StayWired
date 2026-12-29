import XCTest
import StayWiredCore

final class JitterBufferTests: XCTestCase {
    private func read(_ buffer: JitterBuffer, _ frames: Int) -> [Float] {
        var out = [Float](repeating: 9, count: frames)
        out.withUnsafeMutableBufferPointer { buffer.read(into: [$0.baseAddress!], frames: frames) }
        return out
    }

    func testWaitsForTheReserveThenPlaysInOrder() {
        let buffer = JitterBuffer(channels: 1, capacity: 4000, fillTo: 1000)
        buffer.write([[Float](repeating: 0.5, count: 900)])
        XCTAssertEqual(read(buffer, 100), [Float](repeating: 0, count: 100))
        buffer.write([[Float](repeating: 0.5, count: 900)])
        let first = read(buffer, 400)
        XCTAssertEqual(first[0], 0)
        XCTAssertEqual(first[399], 0.5)
        XCTAssertEqual(buffer.waiting, 1400)
        XCTAssertEqual(buffer.takeGaps(), 0)
    }

    func testRunningDryFadesOutAndCountsOnlyDuringSound() {
        let buffer = JitterBuffer(channels: 1, capacity: 4000, fillTo: 1000)
        buffer.write([[Float](repeating: 0.5, count: 1000)])
        let out = read(buffer, 1200)
        XCTAssertLessThan(abs(out[999]), 0.01)
        XCTAssertEqual(out[1100], 0)
        XCTAssertEqual(buffer.takeGaps(), 1)
        buffer.write([[Float](repeating: 0, count: 3000)])
        for _ in 0..<30 { _ = read(buffer, 120) }
        XCTAssertEqual(buffer.takeGaps(), 0)
    }

    func testClearingFadesOutAndStartsAgainSooner() {
        let buffer = JitterBuffer(channels: 1, capacity: 48000, fillTo: 10000)
        buffer.write([[Float](repeating: 0.5, count: 30000)])
        _ = read(buffer, 1000)
        buffer.clear(refill: 2000)
        let out = read(buffer, 480)
        XCTAssertGreaterThan(out[0], 0.4)
        XCTAssertLessThan(out[239], 0.01)
        XCTAssertEqual(out[300], 0)
        XCTAssertEqual(buffer.takeGaps(), 0)
        XCTAssertEqual(buffer.waiting, 0)
        buffer.write([[Float](repeating: 0.25, count: 2000)])
        XCTAssertEqual(read(buffer, 480)[479], 0.25)
    }

    func testVolumeAppliesToSoundAlreadyWaiting() {
        let buffer = JitterBuffer(channels: 1, capacity: 48000, fillTo: 1000)
        buffer.write([[Float](repeating: 0.5, count: 30000)])
        XCTAssertEqual(read(buffer, 1000)[999], 0.5)
        buffer.setGain(0.5)
        let out = read(buffer, 1000)
        XCTAssertEqual(out[999], 0.25)
        XCTAssertLessThan(zip(out, out.dropFirst()).map { abs($0 - $1) }.max()!, 0.002)
        buffer.setGain(0)
        _ = read(buffer, 480)
        XCTAssertEqual(read(buffer, 480), [Float](repeating: 0, count: 480))
    }

    func testReportsWhatDoesNotFit() {
        let buffer = JitterBuffer(channels: 1, capacity: 1000, fillTo: 500)
        XCTAssertEqual(buffer.write([[Float](repeating: 0.1, count: 1200)]), 200)
    }

    /// Ten minutes of what a poor link was seen to do: half speed for 2.4 s every 40 s, then everything at once,
    /// with two seconds of silence between songs.
    func testSettlesOnALinkThatSlowsDownAndLosesNothing() {
        let packet = 960
        var trimmer = DelayTrimmer(reserve: 50, smallest: 40, largest: 125, step: 25, calm: 3000)
        let buffer = JitterBuffer(channels: 1, capacity: 48000 * 6, fillTo: 50 * packet)
        var due = 0, late = 0, gapTimes: [Int] = [], lost = 0, waits: [Int] = []
        for step in 0..<(600 * 100) {
            let ms = step * 10
            if ms % 20 == 0 { due += 1 }
            let isSlow = ms % 40000 < 2400
            while due > 0, !(isSlow && ms % 40 != 0) {
                due -= 1
                late += 1
                let silent = ms % 180_000 > 178_000
                let trim = trimmer.shouldTrim(waiting: buffer.waiting / packet, isSilent: silent)
                if trim, silent { continue }
                lost += buffer.write([[Float](repeating: silent ? 0 : 0.5, count: trim ? packet - 700 : packet)])
                if isSlow { break }
            }
            _ = read(buffer, 480)
            if buffer.takeGaps() > 0 { gapTimes.append(ms / 1000); trimmer.gap(); buffer.setFill(trimmer.reserve * packet) }
            waits.append(buffer.waiting)
        }
        XCTAssertEqual(lost, 0)
        XCTAssertLessThanOrEqual(gapTimes.count, 2, "\(gapTimes)")
        XCTAssertTrue(gapTimes.allSatisfy { $0 < 130 }, "\(gapTimes)")
    }

    /// Five minutes with the stalls measured between a Pixel 10 and a Mac: 0.2 s every 2.5 s and 0.33 s every 10 s.
    func testNeverBreaksUpOnAMeasuredLink() {
        let packet = 960, tick = 480
        var trimmer = DelayTrimmer(reserve: 30, smallest: 25, largest: 50)
        let buffer = JitterBuffer(channels: 1, capacity: 48000 * 3, fillTo: 30 * packet)
        let sound = [Float](repeating: 0.5, count: packet)
        var due = 0, gaps = 0, waits: [Int] = []
        for step in 0..<(300 * 100) {
            let ms = step * 10
            if ms % 20 == 0 { due += 1 }
            let stalled = ms % 2500 < 200 || ms % 10000 < 330
            while !stalled, due > 0 {
                due -= 1
                if trimmer.shouldTrim(waiting: buffer.waiting / packet) {
                    buffer.write([[Float](repeating: 0.5, count: packet - 700)])
                } else {
                    buffer.write([sound])
                }
            }
            _ = read(buffer, tick)
            let new = buffer.takeGaps()
            if new > 0 { gaps += new; trimmer.gap(); buffer.setFill(trimmer.reserve * packet) }
            if ms > 60000 { waits.append(buffer.waiting) }
        }
        XCTAssertEqual(gaps, 0)
        XCTAssertLessThan(waits.reduce(0, +) / waits.count, 48000 * 8 / 10)
    }
}
