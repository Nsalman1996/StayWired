import XCTest
import StayWiredCore

final class LinkProtocolTests: XCTestCase {
    func testFramesSurviveBeingSplitAndJoined() {
        let frames = [Frame("M", Data(repeating: 7, count: 300)), Frame("P"), Frame("S", Data("mode 1".utf8))]
        let stream = frames.reduce(Data()) { $0 + $1.encoded }
        var parser = FrameParser(), found: [Frame] = []
        for start in stride(from: 0, to: stream.count, by: 7) { found += parser.append(stream[start..<min(start + 7, stream.count)]) }
        XCTAssertEqual(found, frames)
        XCTAssertEqual(parser.append(stream), frames)
    }

    func testOnlyTheSameKeyAndRoleAreAccepted() {
        let key = LinkKey(), a = Data(repeating: 1, count: 16), b = Data(repeating: 2, count: 16)
        let proof = key.proof(role: "computer", phoneNonce: a, computerNonce: b)
        XCTAssertTrue(key.verify(proof, role: "computer", phoneNonce: a, computerNonce: b))
        XCTAssertFalse(key.verify(proof, role: "phone", phoneNonce: a, computerNonce: b))
        XCTAssertFalse(key.verify(proof, role: "computer", phoneNonce: b, computerNonce: b))
        XCTAssertFalse(LinkKey().verify(proof, role: "computer", phoneNonce: a, computerNonce: b))
        XCTAssertNil(LinkKey(Data([1, 2, 3])))
    }

    func testSpeechSurvivesCompression() {
        let samples: [Int16] = [0, 1, -1, 100, -100, 1000, -1000, 12345, -12345, .max, .min]
        let pcm = samples.reduce(into: Data()) { $0.append(contentsOf: [UInt8(truncatingIfNeeded: $1), UInt8(truncatingIfNeeded: $1 >> 8)]) }
        let decoded = [UInt8](MuLaw.decode(MuLaw.encode(pcm)))
        for (i, sample) in samples.enumerated() {
            let value = Int(Int16(bitPattern: UInt16(decoded[i * 2]) | UInt16(decoded[i * 2 + 1]) << 8))
            XCTAssertLessThanOrEqual(abs(value - Int(sample)), max(8, abs(Int(sample)) / 16), "\(sample)")
        }
    }
}
