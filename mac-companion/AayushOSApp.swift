import AppKit
import IOBluetooth
import SwiftUI
import UniformTypeIdentifiers

// =============================================================================
// AAYUSH OS V3.2 — NATIVE macOS MISSION CONTROL (CARBON BLACK + #81 PAPAYA)
// Zero-Network Bluetooth-First Ecosystem (MacBook Air M4 × Pixel 7 × boAt FLASH)
// =============================================================================

enum AayushTheme {
    static let obsidian = Color(red: 0.04, green: 0.04, blue: 0.04)
    static let sidebar  = Color(red: 0.06, green: 0.06, blue: 0.06)
    static let carbon   = Color(red: 0.09, green: 0.09, blue: 0.09)
    static let elevated = Color(red: 0.14, green: 0.14, blue: 0.14)
    static let border   = Color(red: 0.20, green: 0.20, blue: 0.20)
    static let papaya   = Color(red: 1.00, green: 0.50, blue: 0.00)
    static let green    = Color(red: 0.00, green: 0.90, blue: 0.46)
    static let amber    = Color(red: 1.00, green: 0.77, blue: 0.00)
    static let red      = Color(red: 1.00, green: 0.32, blue: 0.32)
    static let textPri  = Color.white
    static let textSec  = Color(white: 0.66)
    static let textMut  = Color(white: 0.44)
}

enum AppTab: String, CaseIterable {
    case home  = "Command Center"
    case watch = "Watch Studio"
    case pixel = "Pixel 7 BT"

    var icon: String {
        switch self {
        case .home:  return "square.grid.2x2.fill"
        case .watch: return "applewatch"
        case .pixel: return "iphone"
        }
    }
}

// =============================================================================
// DIRECT BLUETOOTH RFCOMM CLIENT (MACBOOK <-> PIXEL 7, ZERO WI-FI)
// =============================================================================

final class PixelBluetoothClient: NSObject, ObservableObject, IOBluetoothRFCOMMChannelDelegate, IOBluetoothDeviceAsyncCallbacks {
    @Published var connected = false
    @Published var connecting = false
    @Published var statusText = "DISCONNECTED"
    @Published var deviceName = "Pixel 7"
    @Published var pixelBattery = "--%"
    @Published var pixelTemp = "--°C"
    @Published var lastClipboard = ""
    @Published var logs: [String] = ["Ready. Ensure Pixel 7 is paired in macOS Bluetooth & Aayush OS is open."]

    private var rfcommChannel: IOBluetoothRFCOMMChannel?
    private var targetDevice: IOBluetoothDevice?
    private var rxBuffer = Data()
    private var timeoutWork: DispatchWorkItem?
    private let serviceUUID = IOBluetoothSDPUUID(data: Data([
        0x81, 0x81, 0xAA, 0x00, 0x50, 0x50, 0x40, 0x00,
        0x80, 0x00, 0x00, 0x80, 0x5F, 0x9B, 0x34, 0xFB
    ]))

    private func addLog(_ msg: String) {
        DispatchQueue.main.async {
            self.logs.append("› \(msg)")
            if self.logs.count > 10 { self.logs.removeFirst(self.logs.count - 10) }
        }
    }

    private func armTimeout(_ seconds: Double = 7.0, label: String) {
        timeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.connecting, !self.connected else { return }
            self.connecting = false
            self.statusText = "TIMED OUT"
            self.addLog("\(label) timed out. Toggle Bluetooth or reopen Aayush OS on Pixel 7.")
        }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func connectToPixel() {
        guard !connecting else { return }
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let target = paired.first {
            let n = ($0.name ?? "").lowercased()
            return n.contains("pixel") || n.contains("panther") || n.contains("aayush")
        }

        guard let dev = target else {
            DispatchQueue.main.async {
                self.statusText = "NOT PAIRED"
                self.addLog("No paired Pixel found. Pair Pixel 7 in macOS Bluetooth Settings first.")
            }
            return
        }

        self.targetDevice = dev
        DispatchQueue.main.async {
            self.deviceName = dev.name ?? "Pixel 7"
            self.connecting = true
            self.statusText = "QUERYING LIVE SDP..."
            self.addLog("Querying live AayushOS_BT service on \(self.deviceName)...")
        }
        armTimeout(8.0, label: "Bluetooth SDP/RFCOMM")

        // Filter specifically by our 128-bit UUID to bypass stale cached SDP records
        let rc = dev.performSDPQuery(self, uuids: [serviceUUID])
        if rc != kIOReturnSuccess {
            DispatchQueue.main.async {
                self.connecting = false
                self.timeoutWork?.cancel()
                self.statusText = "SDP ERROR (\(rc))"
                self.addLog("performSDPQuery failed (code \(rc)).")
            }
        }
    }

    func remoteNameRequestComplete(_ device: IOBluetoothDevice!, status: IOReturn) {}
    func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {}

    func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        if status != kIOReturnSuccess {
            DispatchQueue.main.async {
                self.connecting = false
                self.timeoutWork?.cancel()
                self.statusText = "SDP FAILED (\(status))"
                self.addLog("SDP query failed (\(status)). Unlock Pixel 7 & ensure Bluetooth is ON.")
            }
            return
        }

        let services = (device.services as? [IOBluetoothSDPServiceRecord]) ?? []
        // Take the LAST matching record in case an older cached entry precedes the fresh one
        let match = services.last { rec in
            if let name = rec.getServiceName(), name == "AayushOS_BT" { return true }
            if rec.hasService(from: [self.serviceUUID]) { return true }
            return false
        } ?? device.getServiceRecord(for: self.serviceUUID)

        guard let record = match else {
            DispatchQueue.main.async {
                self.connecting = false
                self.timeoutWork?.cancel()
                self.statusText = "SERVICE NOT FOUND"
                self.addLog("AayushOS_BT not found. Open Aayush OS on Pixel 7 & retry.")
            }
            return
        }

        var channelID: BluetoothRFCOMMChannelID = 0
        if record.getRFCOMMChannelID(&channelID) != kIOReturnSuccess {
            DispatchQueue.main.async {
                self.connecting = false
                self.timeoutWork?.cancel()
                self.statusText = "CHANNEL ERROR"
                self.addLog("Could not read RFCOMM channel ID.")
            }
            return
        }

        var chan: IOBluetoothRFCOMMChannel?
        let rc = device.openRFCOMMChannelAsync(&chan, withChannelID: channelID, delegate: self)
        if rc == kIOReturnSuccess {
            self.rfcommChannel = chan
            DispatchQueue.main.async {
                self.statusText = "OPENING CH \(channelID)..."
                self.addLog("Opening RFCOMM channel \(channelID)...")
            }
        } else {
            DispatchQueue.main.async {
                self.connecting = false
                self.timeoutWork?.cancel()
                self.statusText = "OPEN FAILED (\(rc))"
                self.addLog("openRFCOMMChannelAsync failed (code \(rc)).")
            }
        }
    }

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        DispatchQueue.main.async {
            self.connecting = false
            self.timeoutWork?.cancel()
            if error == kIOReturnSuccess, let c = rfcommChannel {
                self.rfcommChannel = c
                self.connected = true
                self.statusText = "CONNECTED"
                self.addLog("Connected to \(self.deviceName) via Bluetooth RFCOMM!")
                self.sendCommand(["cmd": "STATUS"])
            } else {
                self.connected = false
                self.rfcommChannel = nil
                self.statusText = "FAILED (\(error))"
                self.addLog("RFCOMM open failed (\(error)). Keep Pixel 7 awake & Aayush OS open.")
            }
        }
    }

    func disconnect() {
        timeoutWork?.cancel()
        rfcommChannel?.close()
        rfcommChannel = nil
        DispatchQueue.main.async {
            self.connecting = false
            self.connected = false
            self.statusText = "DISCONNECTED"
            self.addLog("Disconnected Bluetooth link.")
        }
    }

    func sendCommand(_ dict: [String: Any]) {
        guard let ch = rfcommChannel, ch.isOpen(),
              let json = try? JSONSerialization.data(withJSONObject: dict, options: []) else {
            addLog("Not connected over Bluetooth.")
            return
        }
        var line = json
        line.append(0x0A)
        line.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                ch.writeSync(UnsafeMutableRawPointer(mutating: base), length: UInt16(line.count))
            }
        }
    }

    func pushMacClipboard() {
        let txt = NSPasteboard.general.string(forType: .string) ?? ""
        guard !txt.isEmpty else {
            addLog("Mac clipboard is empty.")
            return
        }
        sendCommand(["cmd": "CLIP_SET", "text": txt])
    }

    func openMacBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        let chunk = Data(bytes: dataPointer, count: dataLength)
        rxBuffer.append(chunk)
        while let nl = rxBuffer.firstIndex(of: 0x0A) {
            let lineData = rxBuffer.subdata(in: 0..<nl)
            rxBuffer.removeSubrange(0...nl)
            if let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] {
                DispatchQueue.main.async {
                    if let bat = obj["battery"] as? Int, bat >= 0 { self.pixelBattery = "\(bat)%" }
                    if let t = obj["temp_c"] as? Double { self.pixelTemp = String(format: "%.1f°C", t) }
                    if let txt = obj["text"] as? String {
                        self.lastClipboard = txt
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(txt, forType: .string)
                        self.addLog("Pulled Pixel clipboard (\(txt.count) chars).")
                    }
                    if let out = obj["output"] as? String {
                        self.addLog(out)
                    }
                }
            }
        }
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        DispatchQueue.main.async {
            self.connecting = false
            self.connected = false
            self.rfcommChannel = nil
            self.statusText = "DISCONNECTED"
            self.addLog("Bluetooth channel closed.")
        }
    }
}

// =============================================================================
// BOAT WATCH FLASH BLE CONTROLLER (USES BoatFlashMac CoreBluetooth HELPER)
// =============================================================================

final class WatchController: ObservableObject {
    @Published var busy = false
    @Published var status = "READY"
    @Published var progress: Int = 0
    @Published var battery: Int = -1
    @Published var firmware: String = "--"
    @Published var slot: Int = -1
    @Published var crc: String = "--"
    @Published var mtu: Int = 0
    @Published var logs: [String] = ["Wake FLASH watch & ensure phone boAt app is removed before flashing."]

    @Published var clockPos: String = "lower"
    @Published var clockColor: String = "FFFFFF"

    private var helperURL: URL? {
        let bundleHelper = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/BoatFlashMac")
        if FileManager.default.isExecutableFile(atPath: bundleHelper.path) { return bundleHelper }
        let absHelper = URL(fileURLWithPath: "/Users/aayushmali/Developer/Projects/AayushOS/mac-companion/BoatFlashMac")
        if FileManager.default.isExecutableFile(atPath: absHelper.path) { return absHelper }
        return nil
    }

    private func presetURL(_ filename: String) -> URL? {
        let bundleRes = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/\(filename)")
        if FileManager.default.fileExists(atPath: bundleRes.path) { return bundleRes }
        let absRes = URL(fileURLWithPath: "/Users/aayushmali/Developer/Projects/AayushOS/res/raw/\(filename)")
        if FileManager.default.fileExists(atPath: absRes.path) { return absRes }
        return nil
    }

    private func appendLog(_ line: String) {
        DispatchQueue.main.async {
            self.logs.append("› \(line)")
            if self.logs.count > 10 { self.logs.removeFirst(self.logs.count - 10) }
        }
    }

    func runHelper(_ args: [String], label: String) {
        guard !busy else {
            appendLog("Operation already in progress.")
            return
        }
        guard let exe = helperURL else {
            appendLog("BoatFlashMac helper binary not found.")
            return
        }
        DispatchQueue.main.async {
            self.busy = true
            self.status = label
            self.progress = 0
        }
        appendLog("Starting: \(label)...")

        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = exe
            proc.arguments = args
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe

            let handle = pipe.fileHandleForReading
            var buffer = Data()
            handle.readabilityHandler = { fh in
                let chunk = fh.availableData
                if chunk.isEmpty { return }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer.subdata(in: 0..<nl)
                    buffer.removeSubrange(0...nl)
                    if let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !line.isEmpty {
                        self.parseJsonLine(line)
                    }
                }
            }

            do {
                try proc.run()
                proc.waitUntilExit()
                handle.readabilityHandler = nil
                DispatchQueue.main.async {
                    self.busy = false
                    if proc.terminationStatus == 0 {
                        self.status = "CONNECTED"
                        self.appendLog("Completed: \(label)")
                    } else if self.status == label || self.status.hasPrefix("FLASHING") {
                        self.status = "ERROR"
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.busy = false
                    self.status = "ERROR"
                    self.appendLog("Failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func parseJsonLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            appendLog(line)
            return
        }
        DispatchQueue.main.async {
            if let pct = obj["progress"] as? Int {
                self.progress = pct
                self.status = "FLASHING \(pct)%"
            }
            if let ok = obj["ok"] as? Bool, ok {
                if let bat = obj["battery"] as? Int { self.battery = bat }
                if let fw = obj["firmware"] as? String { self.firmware = fw }
                if let sl = obj["slot"] as? Int { self.slot = sl }
                if let c = obj["crc"] as? String { self.crc = c }
                if let m = obj["mtu"] as? Int { self.mtu = m }
            } else if let err = obj["error"] as? String {
                self.status = "ERROR"
                self.appendLog("Error: \(err)")
            }
        }
    }

    func flashPreset(_ filename: String, title: String) {
        guard let url = presetURL(filename) else {
            appendLog("Missing preset: \(filename)")
            return
        }
        runHelper(["flash", url.path], label: "FLASH \(title)")
    }

    func pickAndFlashFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image, UTType(filenameExtension: "bin") ?? .data]
        panel.prompt = "Flash to Watch"
        if panel.runModal() == .OK, let url = panel.url {
            runHelper(["flash", url.path, "--pos", clockPos, "--color", clockColor], label: "FLASH \(url.lastPathComponent)")
        }
    }
}

final class MacSystemController: ObservableObject {
    @Published var chipName = "Apple M4"
    @Published var osVersion = ""
    @Published var ramText = "--"
    @Published var batteryPct = "--%"
    @Published var chargingState = "--"
    @Published var uptimeText = "--"
    @Published var darkMode = true
    @Published var usbTunnelActive = false
    @Published var fileDropStatus = "Drag & drop any file here, or pick a file to send to Pixel 7."

    private var adbPath: String {
        if FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/adb") { return "/opt/homebrew/bin/adb" }
        let sdkAdb = NSHomeDirectory() + "/.android-sdk/platform-tools/adb"
        if FileManager.default.isExecutableFile(atPath: sdkAdb) { return sdkAdb }
        return "/usr/local/bin/adb"
    }

    init() {
        refresh()
        setupUsbTunnelAndBridge()
    }

    func setupUsbTunnelAndBridge() {
        DispatchQueue.global(qos: .utility).async {
            let devs = self.shell(self.adbPath, ["devices"])
            let hasPixel = devs.contains("2A311FDH200A4A") || devs.components(separatedBy: "\n").dropFirst().contains { $0.contains("\tdevice") }
            var tunnelOk = false
            if hasPixel {
                _ = self.shell(self.adbPath, ["reverse", "tcp:8181", "tcp:8181"])
                _ = self.shell(self.adbPath, ["forward", "tcp:8183", "tcp:8183"])
                tunnelOk = true
            }
            // Ensure aayush_mac_bridge.py is running for Pixel -> Mac Share Sheet uploads
            let pg = self.shell("/usr/bin/pgrep", ["-f", "aayush_mac_bridge.py"])
            if pg.isEmpty {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/python3")
                p.arguments = ["/Users/aayushmali/Developer/Projects/AayushOS/mac-companion/aayush_mac_bridge.py"]
                try? p.run()
            }
            DispatchQueue.main.async {
                self.usbTunnelActive = tunnelOk
                if tunnelOk {
                    self.fileDropStatus = "USB Tunnel active (8181/8183). Share from Pixel or drop files here!"
                }
            }
        }
    }

    func sendFileToPixel(_ url: URL) {
        let filename = url.lastPathComponent
        DispatchQueue.main.async {
            self.fileDropStatus = "Sending \(filename) to Pixel 7..."
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let remotePath = "/sdcard/Download/AayushOS/\(filename)"
            let out = self.shell(self.adbPath, ["push", url.path, remotePath])
            if out.contains("pushed") || out.contains("1 file") {
                let escPath = remotePath.replacingOccurrences(of: "'", with: "'\\''")
                let escName = filename.replacingOccurrences(of: "'", with: "'\\''")
                _ = self.shell(self.adbPath, ["shell", "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d 'file://\(escPath)'"])
                _ = self.shell(self.adbPath, ["shell", "cmd notification post -S bigtext -t 'Aayush OS // File Received' aayush_drop 'Saved \(escName) to Download/AayushOS/'"])
            }
            DispatchQueue.main.async {
                if out.contains("pushed") || out.contains("1 file") {
                    self.fileDropStatus = "Sent \(filename) → Pixel Download/AayushOS/"
                } else {
                    self.fileDropStatus = "Failed: \(out.isEmpty ? "Connect Pixel via USB or Tailscale" : out)"
                }
            }
        }
    }

    func pickAndSendFileToPixel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Send to Pixel 7"
        if panel.runModal() == .OK, let url = panel.url {
            sendFileToPixel(url)
        }
    }

    func openPixelDropFolder() {
        let dir = NSHomeDirectory() + "/Downloads/PixelDrop"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: dir))
    }

    func refresh() {
        DispatchQueue.global(qos: .utility).async {
            let chip = self.shell("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"])
            let memGb = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
            let ver = ProcessInfo.processInfo.operatingSystemVersionString
            let battRaw = self.shell("/usr/bin/pmset", ["-g", "batt"])
            let upRaw = self.shell("/usr/bin/uptime", [])
            let dark = self.shell("/usr/bin/defaults", ["read", "-g", "AppleInterfaceStyle"]).lowercased().contains("dark")

            var pct = "--%"
            if let r = battRaw.range(of: #"\d+%"#, options: .regularExpression) {
                pct = String(battRaw[r])
            }
            let chg = battRaw.contains("AC Power") ? "AC POWER" : "BATTERY"
            var upShort = upRaw
            if let r = upRaw.range(of: #"up\s+[^,]+"#, options: .regularExpression) {
                upShort = String(upRaw[r]).replacingOccurrences(of: "up ", with: "")
            }

            DispatchQueue.main.async {
                self.chipName = chip.isEmpty ? "Apple M4" : chip
                self.ramText = String(format: "%.0f GB", memGb)
                self.osVersion = ver
                self.batteryPct = pct
                self.chargingState = chg
                self.uptimeText = upShort
                self.darkMode = dark
            }
        }
    }

    func toggleDarkMode() {
        let next = !darkMode
        _ = shell("/usr/bin/osascript", ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(next)"])
        refresh()
    }

    func lockScreen() { _ = shell("/usr/bin/pmset", ["displaysleepnow"]) }
    func playChime() { _ = shell("/usr/bin/afplay", ["/System/Library/Sounds/Glass.aiff"]) }

    @discardableResult
    private func shell(_ exe: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            p.waitUntilExit()
            let d = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } catch {
            return ""
        }
    }
}

// =============================================================================
// REDESIGNED UI COMPONENTS
// =============================================================================

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.14))
        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 1))
        .clipShape(Capsule())
    }
}

struct StatTile: View {
    let label: String
    let value: String
    var accent: Color = AayushTheme.textPri

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(AayushTheme.textMut)
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundColor(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AayushTheme.elevated)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AayushTheme.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct PillButton: View {
    let title: String
    var highlight: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(highlight ? AayushTheme.obsidian : AayushTheme.textPri)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(highlight ? AayushTheme.papaya : AayushTheme.elevated)
                .overlay(Capsule().stroke(highlight ? AayushTheme.papaya : AayushTheme.border, lineWidth: 1))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct BentoCard<Content: View>: View {
    let title: String
    var badge: StatusBadge? = nil
    var highlight: Bool = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundColor(AayushTheme.papaya)
                Spacer()
                if let b = badge { b }
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AayushTheme.carbon)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(highlight ? AayushTheme.papaya.opacity(0.85) : AayushTheme.border, lineWidth: highlight ? 1.5 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

struct ContentView: View {
    @StateObject private var watch = WatchController()
    @StateObject private var mac = MacSystemController()
    @StateObject private var pixelBt = PixelBluetoothClient()
    @State private var selectedTab: AppTab = .home

    var body: some View {
        HStack(spacing: 0) {
            // Left Sidebar
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("#81")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundColor(AayushTheme.obsidian)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(AayushTheme.papaya)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        Text("AAYUSH OS")
                            .font(.system(size: 13, weight: .heavy, design: .monospaced))
                            .foregroundColor(AayushTheme.textPri)
                    }
                    Text("macOS Edition • V3.2")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(AayushTheme.textMut)
                }
                .padding(.bottom, 8)

                ForEach(AppTab.allCases, id: \.self) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 13, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                        }
                        .foregroundColor(selectedTab == tab ? AayushTheme.obsidian : AayushTheme.textPri)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(selectedTab == tab ? AayushTheme.papaya : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                // Live Device Health Summary in Sidebar Footer
                VStack(alignment: .leading, spacing: 8) {
                    Text("ECOSYSTEM LINKS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(AayushTheme.textMut)
                    HStack {
                        Circle().fill(AayushTheme.green).frame(width: 7, height: 7)
                        Text("Mac M4 • \(mac.batteryPct)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(AayushTheme.textSec)
                    }
                    HStack {
                        Circle().fill(pixelBt.connected ? AayushTheme.green : AayushTheme.amber).frame(width: 7, height: 7)
                        Text("Pixel 7 • \(pixelBt.connected ? "BT ON" : "IDLE")")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(AayushTheme.textSec)
                    }
                    HStack {
                        Circle().fill(watch.busy ? AayushTheme.papaya : AayushTheme.green).frame(width: 7, height: 7)
                        Text("FLASH • \(watch.battery >= 0 ? "\(watch.battery)%" : "BLE")")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(AayushTheme.textSec)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AayushTheme.carbon)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(AayushTheme.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .padding(18)
            .frame(width: 220)
            .frame(maxHeight: .infinity)
            .background(AayushTheme.sidebar)

            Divider().background(AayushTheme.border)

            // Main Canvas
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(selectedTab.rawValue.uppercased())
                            .font(.system(size: 20, weight: .bold, design: .monospaced))
                            .foregroundColor(AayushTheme.textPri)
                        Spacer()
                        StatusBadge(text: "BLUETOOTH PRIVATE", color: AayushTheme.papaya)
                    }

                    switch selectedTab {
                    case .home:
                        homeBentoView
                    case .watch:
                        watchStudioView
                    case .pixel:
                        pixelBtView
                    }
                }
                .padding(22)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AayushTheme.obsidian)
        }
        .frame(minWidth: 900, minHeight: 620)
        .background(AayushTheme.obsidian)
        .preferredColorScheme(.dark)
    }

    private var homeBentoView: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                // Card 1: MacBook Air M4
                BentoCard(
                    title: "MACBOOK AIR M4",
                    badge: StatusBadge(text: mac.chargingState, color: AayushTheme.green),
                    highlight: true
                ) {
                    HStack(spacing: 10) {
                        StatTile(label: "BATTERY", value: mac.batteryPct, accent: AayushTheme.green)
                        StatTile(label: "MEMORY", value: mac.ramText)
                        StatTile(label: "UPTIME", value: mac.uptimeText)
                    }
                    HStack(spacing: 8) {
                        PillButton(title: "🔄 REFRESH", highlight: true) { mac.refresh() }
                        PillButton(title: mac.darkMode ? "☀️ LIGHT" : "🌙 DARK") { mac.toggleDarkMode() }
                        PillButton(title: "🔒 SLEEP") { mac.lockScreen() }
                        PillButton(title: "🔔 CHIME") { mac.playChime() }
                    }
                }

                // Card 2: Pixel 7 Bluetooth
                BentoCard(
                    title: "PIXEL 7 PANTHER (BT)",
                    badge: StatusBadge(
                        text: pixelBt.statusText,
                        color: pixelBt.connected ? AayushTheme.green : (pixelBt.connecting ? AayushTheme.papaya : AayushTheme.amber)
                    )
                ) {
                    HStack(spacing: 10) {
                        StatTile(label: "BATTERY", value: pixelBt.pixelBattery, accent: AayushTheme.green)
                        StatTile(label: "TEMP", value: pixelBt.pixelTemp, accent: AayushTheme.papaya)
                        StatTile(label: "LINK", value: pixelBt.connected ? "RFCOMM" : "IDLE")
                    }
                    HStack(spacing: 8) {
                        PillButton(title: pixelBt.connected ? "🔄 STATS" : "📡 CONNECT BT", highlight: true) {
                            if pixelBt.connected { pixelBt.sendCommand(["cmd": "STATUS"]) }
                            else { pixelBt.connectToPixel() }
                        }
                        PillButton(title: "📤 PUSH CLIP") { pixelBt.pushMacClipboard() }
                        PillButton(title: "📥 PULL CLIP") { pixelBt.sendCommand(["cmd": "CLIP_GET"]) }
                    }
                }
            }

            // Card 3: boAt Watch Flash Quick Deck
            BentoCard(
                title: "BOAT WATCH FLASH // K6 BLE",
                badge: StatusBadge(text: watch.status, color: watch.busy ? AayushTheme.papaya : AayushTheme.green)
            ) {
                HStack(spacing: 10) {
                    StatTile(label: "BATTERY", value: watch.battery >= 0 ? "\(watch.battery)%" : "--%", accent: AayushTheme.green)
                    StatTile(label: "FIRMWARE", value: watch.firmware)
                    StatTile(label: "SLOT", value: watch.slot >= 0 ? "SLOT \(watch.slot)" : "--", accent: AayushTheme.papaya)
                    StatTile(label: "CRC-16", value: watch.crc)
                }
                HStack(spacing: 8) {
                    PillButton(title: "📡 READ STATS", highlight: true) { watch.runHelper(["stats"], label: "READING STATS") }
                    PillButton(title: "🕒 SYNC 24H") { watch.runHelper(["sync-time"], label: "SYNC TIME 24H") }
                    PillButton(title: "📳 FIND WATCH") { watch.runHelper(["buzz", "3"], label: "FIND WATCH") }
                    PillButton(title: "🕷️ FLASH V4") { watch.flashPreset("spider_flagship_v4.bin", title: "Flagship v4") }
                    PillButton(title: "⌚ OPEN STUDIO") { selectedTab = .watch }
                }
            }

            // Card 4: AirDrop-Style Instant File Drop (Mac <-> Pixel 7)
            BentoCard(
                title: "⚡ AIRDROP // INSTANT FILE DROP (MAC ↔ PIXEL 7)",
                badge: StatusBadge(
                    text: mac.usbTunnelActive ? "USB TUNNEL READY" : "WI-FI / IDLE",
                    color: mac.usbTunnelActive ? AayushTheme.green : AayushTheme.amber
                ),
                highlight: true
            ) {
                Text(mac.fileDropStatus)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(AayushTheme.textPri)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AayushTheme.elevated)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(AayushTheme.papaya.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [6])))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                        if let item = providers.first {
                            _ = item.loadObject(ofClass: URL.self) { url, _ in
                                if let u = url { mac.sendFileToPixel(u) }
                            }
                            return true
                        }
                        return false
                    }
                HStack(spacing: 8) {
                    PillButton(title: "📤 SEND FILE → PIXEL", highlight: true) { mac.pickAndSendFileToPixel() }
                    PillButton(title: "📂 OPEN PIXELDROP") { mac.openPixelDropFolder() }
                    PillButton(title: "🔌 LINK USB TUNNEL") { mac.setupUsbTunnelAndBridge() }
                }
            }
        }
    }

    private var watchStudioView: some View {
        VStack(spacing: 16) {
            BentoCard(
                title: "FLASH TELEMETRY & QUICK CONTROLS",
                badge: StatusBadge(text: watch.status, color: watch.busy ? AayushTheme.papaya : AayushTheme.green),
                highlight: true
            ) {
                HStack(spacing: 10) {
                    StatTile(label: "BATTERY", value: watch.battery >= 0 ? "\(watch.battery)%" : "--%", accent: AayushTheme.green)
                    StatTile(label: "FIRMWARE", value: watch.firmware)
                    StatTile(label: "ACTIVE SLOT", value: watch.slot >= 0 ? "\(watch.slot)" : "--", accent: AayushTheme.papaya)
                    StatTile(label: "CRC-16", value: watch.crc)
                    StatTile(label: "BLE MTU", value: watch.mtu > 0 ? "\(watch.mtu)" : "--")
                }
                HStack(spacing: 8) {
                    PillButton(title: "📡 READ STATS", highlight: true) { watch.runHelper(["stats"], label: "READING STATS") }
                    PillButton(title: "🕒 SYNC TIME (24H)") { watch.runHelper(["sync-time"], label: "SYNC TIME 24H") }
                    PillButton(title: "🕒 SYNC TIME (12H)") { watch.runHelper(["sync-time", "--12h"], label: "SYNC TIME 12H") }
                    PillButton(title: "📳 FIND WATCH (3×)") { watch.runHelper(["buzz", "3"], label: "FIND WATCH") }
                }
            }

            HStack(alignment: .top, spacing: 16) {
                BentoCard(title: "INSTANT SLOT SWITCHER (0.1S)") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 95), spacing: 8)], spacing: 8) {
                        ForEach([0, 1, 2, 3, 4, 5], id: \.self) { s in
                            PillButton(title: "SLOT \(s)") { watch.runHelper(["slot", "\(s)"], label: "SLOT \(s)") }
                        }
                        PillButton(title: "SLOT 7", highlight: true) { watch.runHelper(["slot", "7"], label: "SLOT 7") }
                    }
                }

                BentoCard(title: "BUNDLED SPIDER-MAN HUDS") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            PillButton(title: "🕷️ FLAGSHIP v4", highlight: true) { watch.flashPreset("spider_flagship_v4.bin", title: "Flagship v4") }
                            PillButton(title: "🕸️ FLAGSHIP v3") { watch.flashPreset("spider_flagship_v3.bin", title: "Flagship v3") }
                            PillButton(title: "⚡ ALL-IN-ONE") { watch.flashPreset("spider_all_in_one_hud.bin", title: "All-In-One") }
                        }
                        Text("v4 = latest Obsidian/Red Spider-Man HUD (CRC 0x9E37)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(AayushTheme.textMut)
                    }
                }
            }

            BentoCard(title: "CUSTOM PHOTO WALLPAPER OR .BIN FLASHER") {
                HStack(spacing: 8) {
                    ForEach(["upper", "lower", "top"], id: \.self) { pos in
                        PillButton(title: "POS: \(pos.uppercased())", highlight: watch.clockPos == pos) { watch.clockPos = pos }
                    }
                    Spacer()
                    ForEach([("WHITE", "FFFFFF"), ("PAPAYA", "FF8000"), ("RED", "EB2032"), ("CYAN", "00E5FF")], id: \.1) { name, hex in
                        PillButton(title: name, highlight: watch.clockColor == hex) { watch.clockColor = hex }
                    }
                }
                HStack(spacing: 12) {
                    PillButton(title: "🖼️ PICK PHOTO OR .BIN & FLASH", highlight: true) { watch.pickAndFlashFile() }
                    if watch.progress > 0 || watch.busy {
                        ProgressView(value: Double(watch.progress), total: 100.0).tint(AayushTheme.papaya)
                        Text("\(watch.progress)%")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(AayushTheme.papaya)
                    }
                }
                Text(watch.logs.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(AayushTheme.textSec)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AayushTheme.obsidian)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(AayushTheme.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var pixelBtView: some View {
        VStack(spacing: 16) {
            BentoCard(
                title: "PIXEL 7 PANTHER // DIRECT BLUETOOTH RFCOMM",
                badge: StatusBadge(
                    text: pixelBt.statusText,
                    color: pixelBt.connected ? AayushTheme.green : (pixelBt.connecting ? AayushTheme.papaya : AayushTheme.amber)
                ),
                highlight: true
            ) {
                HStack(spacing: 10) {
                    StatTile(label: "DEVICE", value: pixelBt.deviceName)
                    StatTile(label: "BATTERY", value: pixelBt.pixelBattery, accent: AayushTheme.green)
                    StatTile(label: "TEMP", value: pixelBt.pixelTemp, accent: AayushTheme.papaya)
                    StatTile(label: "TRANSPORT", value: pixelBt.connected ? "BT RFCOMM" : "IDLE")
                }
                HStack(spacing: 8) {
                    PillButton(title: pixelBt.connecting ? "⏳ CONNECTING..." : "📡 CONNECT VIA BLUETOOTH", highlight: true) {
                        pixelBt.connectToPixel()
                    }
                    PillButton(title: "🔄 REFRESH STATS") { pixelBt.sendCommand(["cmd": "STATUS"]) }
                    PillButton(title: "🔌 DISCONNECT") { pixelBt.disconnect() }
                    PillButton(title: "⚙️ MAC BT SETTINGS") { pixelBt.openMacBluetoothSettings() }
                }
            }

            BentoCard(title: "BLUETOOTH CLIPBOARD & LOGS") {
                HStack(spacing: 8) {
                    PillButton(title: "📤 PUSH MAC CLIPBOARD → PIXEL", highlight: true) { pixelBt.pushMacClipboard() }
                    PillButton(title: "📥 PULL PIXEL CLIPBOARD → MAC") { pixelBt.sendCommand(["cmd": "CLIP_GET"]) }
                    PillButton(title: "📳 PING PIXEL") { pixelBt.sendCommand(["cmd": "RING"]) }
                }
                if !pixelBt.lastClipboard.isEmpty {
                    Text("LAST PULLED: \(pixelBt.lastClipboard)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(AayushTheme.green)
                }
                Text(pixelBt.logs.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(AayushTheme.textSec)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AayushTheme.obsidian)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(AayushTheme.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

@main
struct AayushOSMacApp: App {
    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("Aayush OS V3.2") {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
    }
}
