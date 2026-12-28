import CryptoKit
import Foundation

public struct Frame: Equatable, Sendable {
    public let type: Character
    public let payload: Data
    public init(_ type: Character, _ payload: Data = Data()) {
        self.type = type
        self.payload = payload
    }

    /// A type byte, a 16-bit length and the payload.
    public var encoded: Data {
        Data([type.asciiValue ?? 0, UInt8(payload.count >> 8), UInt8(payload.count & 0xff)]) + payload
    }
}

public struct FrameParser {
    private var buffer = Data()
    public init() {}

    public mutating func append(_ data: Data) -> [Frame] {
        buffer.append(data)
        var frames: [Frame] = [], bytes = [UInt8](buffer), start = 0
        while bytes.count - start >= 3 {
            let length = Int(bytes[start + 1]) << 8 | Int(bytes[start + 2])
            guard bytes.count - start >= 3 + length else { break }
            frames.append(Frame(Character(UnicodeScalar(bytes[start])), Data(bytes[(start + 3)..<(start + 3 + length)])))
            start += 3 + length
        }
        bytes.removeFirst(start)
        buffer = Data(bytes)
        return frames
    }
}

/// Lets each side prove it knows the shared key without sending it.
public struct LinkKey: Sendable {
    public let bytes: Data
    public init?(_ bytes: Data) {
        guard bytes.count == 32 else { return nil }
        self.bytes = bytes
    }
    public init() { bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    public var hex: String { bytes.map { String(format: "%02x", $0) }.joined() }

    public func proof(role: String, phoneNonce: Data, computerNonce: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(role.utf8) + phoneNonce + computerNonce, using: SymmetricKey(data: bytes)))
    }

    public func verify(_ proof: Data, role: String, phoneNonce: Data, computerNonce: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Data(role.utf8) + phoneNonce + computerNonce, using: SymmetricKey(data: bytes))
    }
}

/// Halves speech from 16 to 8 bits a sample (G.711), so both voices fit on a Bluetooth link.
public enum MuLaw {
    private static let bias = 0x84, clip = 32635

    public static func encode(_ pcm: Data) -> Data {
        let bytes = [UInt8](pcm)
        return Data((0..<bytes.count / 2).map { i in
            let sample = Int(Int16(bitPattern: UInt16(bytes[i * 2]) | UInt16(bytes[i * 2 + 1]) << 8))
            let size = min(abs(sample), clip) + bias
            let exponent = Int.bitWidth - 1 - size.leadingZeroBitCount - 7
            return ~UInt8((sample < 0 ? 0x80 : 0) | exponent << 4 | (size >> (exponent + 3)) & 0x0f)
        })
    }

    public static func decode(_ coded: Data) -> Data {
        Data(coded.flatMap { byte -> [UInt8] in
            let value = Int(~byte)
            let size = (((value & 0x0f) << 3) + bias) << ((value >> 4) & 7) - bias
            let sample = UInt16(bitPattern: Int16(value & 0x80 != 0 ? -size : size))
            return [UInt8(sample & 0xff), UInt8(sample >> 8)]
        })
    }
}
