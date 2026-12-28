import Foundation

public struct ADBDevice: Equatable, Sendable {
    public let serial: String
    public let state: String
    public var isReady: Bool { state == "device" }

    public init(serial: String, state: String) {
        self.serial = serial
        self.state = state
    }

    /// Network and emulator devices are rejected so audio only ever travels over the cable.
    public var isUSB: Bool {
        !serial.contains(":") && !serial.contains("._tcp") && !serial.hasPrefix("emulator-")
    }
}

/// Decodes `adb track-devices` output: a 4-digit hex length followed by that many bytes of device list.
public struct ADBTrackParser {
    private var buffer = Data()
    public init() {}

    public mutating func append(_ data: Data) -> [[ADBDevice]] {
        buffer.append(data)
        var lists: [[ADBDevice]] = []
        while buffer.count >= 4 {
            guard let header = String(data: buffer.prefix(4), encoding: .ascii), let length = Int(header, radix: 16) else {
                buffer.removeAll()
                break
            }
            guard buffer.count >= 4 + length else { break }
            let body = String(decoding: buffer.dropFirst(4).prefix(length), as: UTF8.self)
            buffer = Data(buffer.dropFirst(4 + length))
            lists.append(body.split(separator: "\n").compactMap { line in
                let parts = line.split(separator: "\t")
                guard parts.count >= 2 else { return nil }
                return ADBDevice(serial: String(parts[0]), state: String(parts[1]))
            })
        }
        return lists
    }
}
