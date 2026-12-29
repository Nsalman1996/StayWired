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

    func testReadsMusicBundlesAndRefusesDamagedOnes() {
        let good = Data([7, 0x12, 0x34, 0, 2, 0xff, 0xff, 1, 2, 0, 1, 0, 0, 9])
        let bundle = MusicBundle(good)
        XCTAssertEqual(bundle?.epoch, 7)
        XCTAssertEqual(bundle?.capturedAt, 0x1234)
        XCTAssertEqual(bundle?.packets.map(\.gain), [1, 0])
        XCTAssertEqual(bundle?.packets.map(\.sound), [Data([1, 2]), Data([9])])
        XCTAssertNil(MusicBundle(good.dropLast()))
        XCTAssertNil(MusicBundle(Data([7, 0, 0])))
    }

    private func bytes(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(hex.dropFirst($0).prefix(2), radix: 16)! })
    }

    /// Values made by the phone's Java code, so both sides are known to agree. The key is a test key.
    private func sample(key: LinkKey = LinkKey(Data(0..<32))!) throws -> LinkCrypto {
        try LinkCrypto(key: key, phone: bytes("04113f26cef262a5c5502f396ae5df580d79c15acb5db78752ca32299c40dbc2a9c739a18a5fba7f87a1c438a9d4f52f9550c8e9a89ef44a44535e06ca2daa3b9c"),
                       mine: .init(rawRepresentation: bytes("12787c2c2dc685bcf14ad8793a7120b5a7c47a19e8e2739e873382d34b42ac69")))
    }
    private let fromPhone = ["855f7aa2180a77abe4f5c86a67b04117ad44dd7b76", "7b797d38204e8a13e3af54cb4eadb5e42060d38153"]

    func testAgreesWithThePhone() throws {
        var link = try sample()
        XCTAssertEqual(link.proof(role: "computer"), bytes("63692acac6fd99dd7ae7115138440b21224d2bcb5c055a63d59924fca4a1a37c"))
        XCTAssertTrue(link.isProof(bytes("41b6c269bae38322f8fb190362fda6e7bd27b85c0bfdd7a2cd8ef279a70df172"), role: "phone"))
        XCTAssertEqual(try link.open(bytes(fromPhone[0])), Data("hello".utf8))
        XCTAssertEqual(try link.open(bytes(fromPhone[1])), Data("again".utf8))
    }

    func testRefusesAWrongKeyAndAProofFromTheWrongSide() throws {
        let link = try sample(), stranger = try sample(key: LinkKey())
        XCTAssertFalse(stranger.isProof(bytes("41b6c269bae38322f8fb190362fda6e7bd27b85c0bfdd7a2cd8ef279a70df172"), role: "phone"))
        XCTAssertFalse(link.isProof(link.proof(role: "computer"), role: "phone"))
        var eavesdropper = stranger
        XCTAssertThrowsError(try eavesdropper.open(bytes(fromPhone[0])))
        XCTAssertThrowsError(try LinkCrypto(key: LinkKey(), phone: Data(count: 65)))
        XCTAssertNil(LinkKey(Data([1, 2, 3])))
    }

    func testRefusesChangedRepeatedAndSkippedMessages() throws {
        var changed = try sample()
        var message = bytes(fromPhone[0])
        message[2] ^= 1
        XCTAssertThrowsError(try changed.open(message))
        var repeated = try sample()
        _ = try repeated.open(bytes(fromPhone[0]))
        XCTAssertThrowsError(try repeated.open(bytes(fromPhone[0])))
        var skipped = try sample()
        XCTAssertThrowsError(try skipped.open(bytes(fromPhone[1])))
    }

    func testEveryConnectionUsesNewKeys() throws {
        let phone = bytes("04113f26cef262a5c5502f396ae5df580d79c15acb5db78752ca32299c40dbc2a9c739a18a5fba7f87a1c438a9d4f52f9550c8e9a89ef44a44535e06ca2daa3b9c"), key = LinkKey()
        var first = try LinkCrypto(key: key, phone: phone), second = try LinkCrypto(key: key, phone: phone)
        XCTAssertNotEqual(try first.seal(Data("hello".utf8)), try second.seal(Data("hello".utf8)))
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
