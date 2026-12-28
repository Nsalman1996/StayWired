import AppKit
import CoreBluetooth
import IOBluetooth
setbuf(stdout, nil)
let uuid: [UInt8] = [0x7b,0x1d,0x5c,0x1e,0x6f,0x3a,0x4c,0x59,0x9a,0x57,0x53,0x74,0x61,0x79,0x57,0x6a]
final class Probe: NSObject, IOBluetoothRFCOMMChannelDelegate {
    var channel: IOBluetoothRFCOMMChannel?
    var received = 0, started = Date(), last = Date(), maxGap = 0.0, blasting = false, pingAt = Date(), pings: [Double] = []
    func rfcommChannelOpenComplete(_ c: IOBluetoothRFCOMMChannel!, status: IOReturn) {
        print("channel open", String(UInt32(bitPattern: status), radix: 16), "mtu", c.getMTU())
        guard status == kIOReturnSuccess else { return next() }
        ping()
    }
    func send(_ b: UInt8) { var x = b; _ = channel?.writeAsync(&x, length: 1, refcon: nil) }
    func ping() { pingAt = Date(); send(0x50) }
    func rfcommChannelData(_ c: IOBluetoothRFCOMMChannel!, data: UnsafeMutableRawPointer!, length: Int) {
        let now = Date()
        if !blasting {
            pings.append(now.timeIntervalSince(pingAt) * 1000)
            if pings.count < 60 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { self.ping() }; return }
            let s = pings.sorted()
            print(String(format: "round trip ms: median %.0f, 95%% %.0f, worst %.0f", s[30], s[56], s[59]))
            blasting = true; started = Date(); last = started; send(0x54)
            DispatchQueue.main.asyncAfter(deadline: .now() + 7.5) {
                print(String(format: "phone to Mac: %.0f kbit/s, longest gap %.0f ms", Double(self.received) * 8 / 1000 / self.last.timeIntervalSince(self.started), self.maxGap * 1000)); exit(0)
            }
            return
        }
        if received > 0 { maxGap = max(maxGap, now.timeIntervalSince(last)) }
        received += length; last = now
    }
    func rfcommChannelClosed(_ c: IOBluetoothRFCOMMChannel!) { print("closed"); exit(1) }
    @objc func sdpQueryComplete(_ d: IOBluetoothDevice!, status: IOReturn) {
        print("lookup", String(UInt32(bitPattern: status), radix: 16))
        for r in (d.services as? [IOBluetoothSDPServiceRecord]) ?? [] {
            var ch: BluetoothRFCOMMChannelID = 0
            let has = r.getRFCOMMChannelID(&ch) == kIOReturnSuccess
            let ids = r.getAttributeDataElement(1)?.getArrayValue() as? [IOBluetoothSDPDataElement] ?? []
            print("  offers", r.getServiceName() ?? "-", has ? "channel \(ch)" : "", ids.compactMap { $0.getUUIDValue().map { ($0 as Data).map { String(format: "%02x", $0) }.joined() } })
        }
        let service = IOBluetoothSDPUUID(data: Data(uuid))
        guard let record = d.getServiceRecord(for: service) else { print("service not found on", d.isConnected()); return next() }
        var id: BluetoothRFCOMMChannelID = 0
        record.getRFCOMMChannelID(&id)
        print("service on channel", id)
        
    }
    var phones: [IOBluetoothDevice] = []
    func next() {
        guard !phones.isEmpty else { print("no phone accepted"); exit(1) }
        let d = phones.removeFirst(), id = BluetoothRFCOMMChannelID(CommandLine.arguments[1])!
        print("connecting to channel", id, "phone connected:", d.isConnected())
        let r = d.openRFCOMMChannelAsync(&channel, withChannelID: id, delegate: self)
        if r != kIOReturnSuccess { print("open failed", String(UInt32(bitPattern: r), radix: 16)); next() }
    }
}
final class App: NSObject, NSApplicationDelegate, CBCentralManagerDelegate {
    let p = Probe()
    var manager: CBCentralManager?, began = false
    func applicationDidFinishLaunching(_ n: Notification) {
        manager = CBCentralManager(delegate: self, queue: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 50) { print("timed out"); exit(1) }
    }
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        print("bluetooth allowed:", CBManager.authorization == .allowedAlways, "state", c.state.rawValue)
        guard c.state == .poweredOn, !began else { return }
        began = true
        p.phones = ((IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []).filter { $0.deviceClassMajor == 2 }
        print("paired phones", p.phones.count); p.next()
    }
}
let app = NSApplication.shared, delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
