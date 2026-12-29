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

/// Several packets of music that travelled together.
public struct MusicBundle: Equatable {
    public struct Packet: Equatable {
        /// The phone's volume already in this sound.
        public let gain: Float
        public let sound: Data
    }
    /// Goes up each time the listener interrupts the music.
    public let epoch: UInt8
    /// When the first packet was captured, in ms on the phone's clock. Wraps around at 65536.
    public let capturedAt: UInt16
    public let packets: [Packet]

    public init?(_ payload: Data) {
        let bytes = [UInt8](payload)
        guard bytes.count > 3 else { return nil }
        epoch = bytes[0]
        capturedAt = UInt16(bytes[1]) << 8 | UInt16(bytes[2])
        var found: [Packet] = [], at = 3
        while at < bytes.count {
            guard at + 4 <= bytes.count else { return nil }
            let length = Int(bytes[at]) << 8 | Int(bytes[at + 1])
            guard length > 0, at + 4 + length <= bytes.count else { return nil }
            found.append(Packet(gain: Float(Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])) / 65535, sound: Data(bytes[(at + 4)..<(at + 4 + length)])))
            at += 4 + length
        }
        packets = found
    }
}

/// The secret set up over the cable. It proves who is connecting and is never sent over Bluetooth.
public struct LinkKey: Sendable {
    public let bytes: Data
    public init?(_ bytes: Data) {
        guard bytes.count == 32 else { return nil }
        self.bytes = bytes
    }
    public init() { bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    public var hex: String { bytes.map { String(format: "%02x", $0) }.joined() }
}

/// One connection's protection, on top of Bluetooth's own. Both sides make a new P-256 key pair, prove with the shared
/// key that the public halves are theirs, and derive one AES-256-GCM key for each direction. Messages are numbered, so
/// one that is changed, repeated, dropped or reordered is refused.
public struct LinkCrypto {
    public static let publicKeyBytes = 65

    public let publicKey: Data
    private let shared: SymmetricKey, phone: Data
    private let sealKey: SymmetricKey, openKey: SymmetricKey
    private var sealed: UInt64 = 0, opened: UInt64 = 0

    /// The computer's side, once the phone's public key has arrived.
    public init(key: LinkKey, phone: Data, mine: P256.KeyAgreement.PrivateKey = .init()) throws {
        self.phone = phone
        shared = SymmetricKey(data: key.bytes)
        publicKey = mine.publicKey.x963Representation
        let secret = try mine.sharedSecretFromKeyAgreement(with: .init(x963Representation: phone)).withUnsafeBytes { Data($0) }
        let context = phone + publicKey + secret
        sealKey = SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: Data("seal computer".utf8) + context, using: shared))
        openKey = SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: Data("seal phone".utf8) + context, using: shared))
    }

    public func proof(role: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data("proof \(role)".utf8) + phone + publicKey, using: shared))
    }

    public func isProof(_ proof: Data, role: String) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: Data("proof \(role)".utf8) + phone + publicKey, using: shared)
    }

    public mutating func seal(_ message: Data) throws -> Data {
        defer { sealed += 1 }
        let box = try AES.GCM.seal(message, using: sealKey, nonce: Self.nonce(sealed))
        return box.ciphertext + box.tag
    }

    public mutating func open(_ message: Data) throws -> Data {
        guard message.count >= 16 else { throw CryptoKitError.incorrectParameterSize }
        let box = try AES.GCM.SealedBox(nonce: Self.nonce(opened), ciphertext: message.dropLast(16), tag: message.suffix(16))
        let plain = try AES.GCM.open(box, using: openKey)
        opened += 1
        return plain
    }

    private static func nonce(_ number: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: number.bigEndian) { Data($0) })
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
