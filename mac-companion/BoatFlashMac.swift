import AppKit
import CoreBluetooth
import CoreGraphics
import Foundation

// =============================================================================
// BoatFlashMac — Native macOS CoreBluetooth CLI for boAt Watch Flash ("FLASH")
// Zero Python/pip dependencies. Used standalone or by aayush_mac_bridge.py.
// =============================================================================

let kServiceUUID = CBUUID(string: "0000F618-0000-1000-8000-00805F9B34FB")
let kWriteUUID   = CBUUID(string: "0000B002-0000-1000-8000-00805F9B34FB")
let kNotifyUUID  = CBUUID(string: "0000B001-0000-1000-8000-00805F9B34FB")
let kDevType: UInt8 = 0xBD

func jsonLine(_ dict: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: dict, options: []),
       let str = String(data: data, encoding: .utf8) {
        print(str)
        fflush(stdout)
    }
}

func failExit(_ msg: String) -> Never {
    jsonLine(["ok": false, "error": msg])
    exit(1)
}

func crc16Buypass(_ data: Data, offset: Int = 16) -> UInt16 {
    var crc: UInt16 = 0
    for i in offset..<data.count {
        crc ^= UInt16(data[i]) << 8
        for _ in 0..<8 {
            if (crc & 0x8000) != 0 {
                crc = (crc << 1) ^ 0x8005
            } else {
                crc = crc << 1
            }
        }
    }
    return crc
}

func rgbToBgr565BE(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> (UInt8, UInt8) {
    let v: UInt16 = (UInt16(b >> 3) << 11) | (UInt16(g >> 2) << 5) | UInt16(r >> 3)
    return (UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF))
}

func buildWallpaperBin(imagePath: String, clockPos: UInt8, colorHex: String) throws -> Data {
    guard let nsImg = NSImage(contentsOfFile: imagePath),
          let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        throw NSError(domain: "BoatFlash", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot load image: \(imagePath)"])
    }
    let sw = cgImg.width
    let sh = cgImg.height
    let side = min(sw, sh)
    let cropRect = CGRect(x: (sw - side) / 2, y: (sh - side) / 2, width: side, height: side)
    let cropped = cgImg.cropping(to: cropRect) ?? cgImg

    let width = 240
    let height = 240
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: &rgba,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
        throw NSError(domain: "BoatFlash", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGContext"])
    }
    ctx.interpolationQuality = .high
    ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))

    let rgbVal = UInt32(colorHex.replacingOccurrences(of: "#", with: ""), radix: 16) ?? 0xFFFFFF
    let cr = UInt8((rgbVal >> 16) & 0xFF)
    let cg = UInt8((rgbVal >> 8) & 0xFF)
    let cb = UInt8(rgbVal & 0xFF)
    let (chi, clo) = rgbToBgr565BE(cr, cg, cb)

    var out = Data(capacity: 115210)
    out.append(contentsOf: [0x00, 0x00, 0x00, chi, clo, clockPos, 0xF0, 0x00, 0xF0, 0x00])
    for i in stride(from: 0, to: rgba.count, by: 4) {
        let (hi, lo) = rgbToBgr565BE(rgba[i], rgba[i + 1], rgba[i + 2])
        out.append(hi)
        out.append(lo)
    }
    return out
}

final class K6BleRunner: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var maxWriteLen: Int = 20
    private var seq: UInt8 = 0
    private let workerQueue = DispatchQueue(label: "dev.aayush.boatflash.k6")
    private let action: (K6BleRunner) -> Void

    private var ackSemaphores: [UInt8: DispatchSemaphore] = [:]
    private var replySemaphores: [UInt8: DispatchSemaphore] = [:]
    private var replyPayloads: [UInt8: Data] = [:]
    private let lock = NSLock()

    // Multi-page reassembly
    private var pDevType: UInt8 = 0
    private var pPages: UInt8 = 0
    private var pSeq: UInt8 = 0
    private var pDataType: UInt8 = 0
    private var pPlen: Int = 0
    private var pBuf = Data()

    init(action: @escaping (K6BleRunner) -> Void) {
        self.action = action
        super.init()
        self.central = CBCentralManager(delegate: self, queue: DispatchQueue(label: "dev.aayush.boatflash.cb"))
    }

    func start(timeoutSec: Double = 10.0) {
        DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSec) {
            if self.writeChar == nil {
                failExit("FLASH watch not found within \(Int(timeoutSec))s. Wake watch & close phone boAt app.")
            }
        }
        RunLoop.main.run()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case .unauthorized:
            failExit("macOS Bluetooth permission denied for Terminal/AayushOS.")
        case .poweredOff:
            failExit("Mac Bluetooth is turned OFF.")
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let svcs = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        if name.uppercased() == "FLASH" || svcs.contains(kServiceUUID) {
            central.stopScan()
            self.peripheral = peripheral
            peripheral.delegate = self
            central.connect(peripheral, options: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        maxWriteLen = peripheral.maximumWriteValueLength(for: .withoutResponse)
        peripheral.discoverServices([kServiceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        failExit("Failed to connect: \(error?.localizedDescription ?? "unknown")")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let svc = peripheral.services?.first(where: { $0.uuid == kServiceUUID }) else {
            failExit("K6 service 0xF618 not found")
        }
        peripheral.discoverCharacteristics([kWriteUUID, kNotifyUUID], for: svc)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for ch in service.characteristics ?? [] {
            if ch.uuid == kWriteUUID { writeChar = ch }
            if ch.uuid == kNotifyUUID { notifyChar = ch }
        }
        guard let nc = notifyChar, writeChar != nil else {
            failExit("K6 characteristics missing")
        }
        peripheral.setNotifyValue(true, for: nc)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let err = error { failExit("Notify enable failed: \(err.localizedDescription)") }
        maxWriteLen = peripheral.maximumWriteValueLength(for: .withoutResponse)
        workerQueue.async {
            self.action(self)
            self.central.cancelPeripheralConnection(peripheral)
            exit(0)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value, data.count >= 20 else { return }
        if data[0] == 0 {
            let devT = data[1]
            let pages = data[2]
            let rseq = data[3]
            let cmd = data[4] & 0x0F
            let dt = data[5]
            let plen = Int(data[8]) | (Int(data[9]) << 8)

            if cmd == 4 {
                lock.lock()
                let sem = ackSemaphores[dt]
                pBuf.removeAll(keepingCapacity: false)
                lock.unlock()
                sem?.signal()
                return
            }

            if pages == 0 {
                let copyLen = min(plen, 10)
                let payload = data.subdata(in: 10..<(10 + copyLen))
                if dt != 144 { sendAck(devT: devT, seq: rseq, dt: dt) }
                deliverReply(dt: dt, payload: payload)
            } else {
                pDevType = devT
                pPages = pages
                pSeq = rseq
                pDataType = dt
                pPlen = plen
                pBuf = Data(data.subdata(in: 10..<20))
            }
        } else if !pBuf.isEmpty {
            let pageIdx = data[0]
            pBuf.append(data.subdata(in: 1..<20))
            if pageIdx >= pPages {
                let payload = pBuf.prefix(pPlen)
                let devT = pDevType, rseq = pSeq, dt = pDataType
                pBuf.removeAll(keepingCapacity: false)
                if dt != 144 { sendAck(devT: devT, seq: rseq, dt: dt) }
                deliverReply(dt: dt, payload: Data(payload))
            }
        }
    }

    private func deliverReply(dt: UInt8, payload: Data) {
        lock.lock()
        replyPayloads[dt] = payload
        let sem = replySemaphores[dt]
        lock.unlock()
        sem?.signal()
    }

    private func sendAck(devT: UInt8, seq: UInt8, dt: UInt8) {
        var ack = Data(repeating: 0, count: 20)
        ack[1] = devT
        ack[3] = seq
        ack[4] = 0x04
        ack[5] = dt
        ack[8] = 0x01
        ack[10] = 0x01
        writeRaw(ack)
    }

    private func packFrame(cmd: UInt8, dt: UInt8, payload: Data) -> Data {
        let plen = payload.count
        let pages = plen <= 10 ? 0 : ((plen - 10 + 18) / 19)
        let s = seq
        seq &+= 1

        var out = Data(repeating: 0, count: 20 * (1 + pages))
        out[0] = 0x00
        out[1] = kDevType
        out[2] = UInt8(pages & 0xFF)
        out[3] = s
        out[4] = cmd
        out[5] = dt
        out[8] = UInt8(plen & 0xFF)
        out[9] = UInt8((plen >> 8) & 0xFF)
        if plen > 0 {
            let first = min(10, plen)
            out.replaceSubrange(10..<(10 + first), with: payload.prefix(first))
        }
        for p in 1...max(1, pages) where pages > 0 {
            let dst = p * 20
            out[dst] = UInt8(p & 0xFF)
            let src = 10 + (p - 1) * 19
            let chunk = min(19, plen - src)
            if chunk > 0 {
                out.replaceSubrange((dst + 1)..<(dst + 1 + chunk), with: payload.subdata(in: src..<(src + chunk)))
            }
        }
        return out
    }

    private func writeRaw(_ buf: Data) {
        guard let p = peripheral, let wc = writeChar else { return }
        if maxWriteLen >= 240 && buf.count <= maxWriteLen {
            p.writeValue(buf, for: wc, type: .withoutResponse)
        } else {
            for off in stride(from: 0, to: buf.count, by: 20) {
                let end = min(off + 20, buf.count)
                p.writeValue(buf.subdata(in: off..<end), for: wc, type: .withoutResponse)
            }
        }
    }

    @discardableResult
    func sendAndWaitAck(cmd: UInt8, dt: UInt8, payload: Data = Data(), timeout: Double = 5.0) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        lock.lock()
        ackSemaphores[dt] = sem
        lock.unlock()
        writeRaw(packFrame(cmd: cmd, dt: dt, payload: payload))
        let res = sem.wait(timeout: .now() + timeout)
        lock.lock()
        ackSemaphores.removeValue(forKey: dt)
        lock.unlock()
        return res == .success
    }

    func requestAndWaitReply(dt: UInt8, timeout: Double = 4.0) -> Data? {
        let ackSem = DispatchSemaphore(value: 0)
        let repSem = DispatchSemaphore(value: 0)
        lock.lock()
        ackSemaphores[dt] = ackSem
        replySemaphores[dt] = repSem
        replyPayloads.removeValue(forKey: dt)
        lock.unlock()
        writeRaw(packFrame(cmd: 3, dt: dt, payload: Data()))
        _ = ackSem.wait(timeout: .now() + timeout)
        let res = repSem.wait(timeout: .now() + timeout)
        lock.lock()
        let out = res == .success ? replyPayloads[dt] : nil
        ackSemaphores.removeValue(forKey: dt)
        replySemaphores.removeValue(forKey: dt)
        lock.unlock()
        return out
    }

    func queryStats() -> [String: Any] {
        var bat = -1
        if let b = requestAndWaitReply(dt: 0x03), b.count >= 1 { bat = Int(b[0]) }
        var fw = "--"
        if let f = requestAndWaitReply(dt: 0x02), f.count >= 6 {
            fw = "\(f[1]).\(f[2]).\(f[3]).\(f[4]).\(f[5])"
        }
        var slot = -1
        var crcHex = "--"
        if let w = requestAndWaitReply(dt: 0x84), w.count >= 1 {
            slot = Int(w[0])
            if w.count >= 11 {
                let c = UInt16(w[9]) | (UInt16(w[10]) << 8)
                crcHex = String(format: "0x%04X", c)
            }
        }
        return [
            "ok": true,
            "name": peripheral?.name ?? "FLASH",
            "mtu": maxWriteLen + 3,
            "battery": bat,
            "firmware": fw,
            "slot": slot,
            "crc": crcHex
        ]
    }
}

// =============================================================================
// CLI Entrypoint
// =============================================================================
let args = CommandLine.arguments
let cmd = args.count > 1 ? args[1] : "stats"

switch cmd {
case "stats":
    K6BleRunner { r in
        jsonLine(r.queryStats())
    }.start()

case "sync-time":
    let is24h = !args.contains("--12h")
    K6BleRunner { r in
        var nowUtc = Int32(Date().timeIntervalSince1970)
        var tzSec = Int32(TimeZone.current.secondsFromGMT())
        var fmt: UInt8 = is24h ? 0 : 1
        var pay = Data()
        withUnsafeBytes(of: &nowUtc) { pay.append(contentsOf: $0) }
        withUnsafeBytes(of: &tzSec) { pay.append(contentsOf: $0) }
        pay.append(fmt)
        let ok = r.sendAndWaitAck(cmd: 1, dt: 0x68, payload: pay)
        jsonLine(["ok": ok, "mode": is24h ? "24h" : "12h"])
    }.start()

case "buzz":
    let count = args.count > 2 ? (Int(args[2]) ?? 3) : 3
    K6BleRunner { r in
        for _ in 0..<max(1, min(10, count)) {
            _ = r.sendAndWaitAck(cmd: 1, dt: 0x0B, payload: Data([0x01]))
            Thread.sleep(forTimeInterval: 0.6)
        }
        jsonLine(["ok": true, "pulses": count])
    }.start()

case "slot":
    guard args.count > 2, let slot = Int(args[2]) else { failExit("Usage: BoatFlashMac slot <0..5|7>") }
    K6BleRunner { r in
        let ok = r.sendAndWaitAck(cmd: 1, dt: 0x83, payload: Data([0x01, UInt8(slot & 0xFF)]))
        jsonLine(["ok": ok, "slot": slot])
    }.start()

case "flash":
    guard args.count > 2 else { failExit("Usage: BoatFlashMac flash <file.bin|image>") }
    let path = args[2]
    var pos: UInt8 = 1
    if let idx = args.firstIndex(of: "--pos"), idx + 1 < args.count {
        switch args[idx + 1].lowercased() {
        case "upper": pos = 0
        case "top": pos = 2
        default: pos = 1
        }
    }
    var colorHex = "FFFFFF"
    if let idx = args.firstIndex(of: "--color"), idx + 1 < args.count {
        colorHex = args[idx + 1]
    }

    let payloadBin: Data
    let subOpcode: UInt8
    if path.lowercased().hasSuffix(".bin") {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            failExit("Cannot read .bin file: \(path)")
        }
        if d.count == 115210 {
            subOpcode = 0x02
        } else {
            subOpcode = 0x03
            guard d.count >= 32 else { failExit("Invalid .bin size") }
            let expected = UInt16(d[4]) | (UInt16(d[5]) << 8)
            let actual = crc16Buypass(d, offset: 16)
            if expected != actual {
                failExit(String(format: "CRC-16/BUYPASS mismatch (header=0x%04X, actual=0x%04X)", expected, actual))
            }
        }
        payloadBin = d
    } else {
        do {
            payloadBin = try buildWallpaperBin(imagePath: path, clockPos: pos, colorHex: colorHex)
            subOpcode = 0x02
        } catch {
            failExit(error.localizedDescription)
        }
    }

    K6BleRunner { r in
        if subOpcode == 0x02 {
            _ = r.sendAndWaitAck(cmd: 1, dt: 0x83, payload: Data([0x01, 0x07]))
            Thread.sleep(forTimeInterval: 0.2)
        }
        _ = r.requestAndWaitReply(dt: 0x84)
        Thread.sleep(forTimeInterval: 0.3)

        let total = payloadBin.count
        var lastPct = -1
        for off in stride(from: 0, to: total, by: 200) {
            let chunkLen = min(200, total - off)
            var subHdr = Data()
            subHdr.append(subOpcode)
            var tot32 = UInt32(total)
            var off32 = UInt32(off)
            withUnsafeBytes(of: &tot32) { subHdr.append(contentsOf: $0) }
            withUnsafeBytes(of: &off32) { subHdr.append(contentsOf: $0) }
            subHdr.append(payloadBin.subdata(in: off..<(off + chunkLen)))

            var acked = false
            for _ in 0..<3 {
                if r.sendAndWaitAck(cmd: 1, dt: 0x83, payload: subHdr, timeout: 5.0) {
                    acked = true
                    break
                }
            }
            if !acked { failExit("Chunk timeout at offset \(off)") }
            let sent = off + chunkLen
            let pct = min(100, (sent * 100) / total)
            if pct != lastPct {
                lastPct = pct
                jsonLine(["progress": pct, "sent": sent, "total": total])
            }
        }
        Thread.sleep(forTimeInterval: 0.5)
        var stats = r.queryStats()
        stats["flashed"] = true
        jsonLine(stats)
    }.start(timeoutSec: 15.0)

default:
    failExit("Unknown command: \(cmd)")
}
