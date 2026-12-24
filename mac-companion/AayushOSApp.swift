import AppKit
import IOBluetooth
import SwiftUI
import UniformTypeIdentifiers

// =============================================================================
// AAYUSH OS V3.3 — MINIMAL MACOS MISSION CONTROL
// Monochrome Obsidian + Restrained #FF8000 Papaya + Crisp SF Symbols
// =============================================================================

enum AayushTheme {
    static let obsidian = Color(red: 0.035, green: 0.035, blue: 0.038)
    static let sidebar  = Color(red: 0.055, green: 0.055, blue: 0.060)
    static let carbon   = Color(red: 0.082, green: 0.082, blue: 0.088)
    static let elevated = Color(red: 0.125, green: 0.125, blue: 0.132)
    static let border   = Color(red: 0.180, green: 0.180, blue: 0.190)
    static let papaya   = Color(red: 1.00, green: 0.50, blue: 0.00)
    static let green    = Color(red: 0.16, green: 0.84, blue: 0.45)
    static let amber    = Color(red: 0.96, green: 0.72, blue: 0.16)
    static let red      = Color(red: 0.96, green: 0.34, blue: 0.34)
    static let textPri  = Color(white: 0.95)
    static let textSec  = Color(white: 0.62)
    static let textMut  = Color(white: 0.40)
}

enum AppTab: String, CaseIterable {
    case home  = "Overview"
    case watch = "Watch"
    case pixel = "Pixel 7"

    var icon: String {
        switch self {
        case .home:  return "square.grid.2x2"
        case .watch: return "applewatch"
        case .pixel: return "iphone"
        }
    }
}

// =============================================================================
// DIRECT BLUETOOTH RFCOMM CLIENT (MACBOOK <-> PIXEL 7)
// =============================================================================

final class PixelBluetoothClient: NSObject, ObservableObject, IOBluetoothRFCOMMChannelDelegate, IOBluetoothDeviceAsyncCallbacks {
    @Published var connected = false
    @Published var connecting = false
    @Published var statusText = "Idle"
    @Published var deviceName = "Pixel 7"
    @Published var pixelBattery = "--"
    @Published var pixelTemp = "--"
    @Published var lastClipboard = ""
    @Published var logs: [String] = ["Ready."]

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
            self.logs.append(msg)
            if self.logs.count > 8 { self.logs.removeFirst(self.logs.count - 8) }
        }
    }

    private func armTimeout(_ seconds: Double = 7.0) {
        timeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.connecting, !self.connected else { return }
            self.connecting = false
            self.statusText = "Timed out"
            self.addLog("Bluetooth SDP/RFCOMM timed out.")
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
                self.statusText = "Not paired"
                self.addLog("Pair Pixel 7 in macOS Bluetooth Settings first.")
            }
            return
        }

        self.targetDevice = dev
        DispatchQueue.main.async {
            self.deviceName = dev.name ?? "Pixel 7"
            self.connecting = true
            self.statusText = "Connecting"
            self.addLog("Querying AayushOS_BT on \(self.deviceName)...")
        }
        armTimeout(7.0)

        let rc = dev.performSDPQuery(self, uuids: [serviceUUID])
        if rc != kIOReturnSuccess {
            DispatchQueue.main.async {
                self.connecting = false
                self.timeoutWork?.cancel()
                self.statusText = "Unavailable"
                self.addLog("SDP query failed (\(rc)).")
            }
        }
    }

    func remoteNameRequestComplete(_ device: IOBluetoothDevice!, status: IOReturn) {}
    func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {}

    func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        guard status == kIOReturnSuccess else {
            DispatchQueue.main.async {
                self.connecting = false
                self.timeoutWork?.cancel()
                self.statusText = "Unreachable"
                self.addLog("SDP failed (\(status)).")
            }
            return
        }

        let services = (device.services as? [IOBluetoothSDPServiceRecord]) ?? []
        let match = services.last { rec in
            if let name = rec.getServiceName(), name == "AayushOS_BT" { return true }
            if rec.hasService(from: [self.serviceUUID]) { return true }
            return false
        } ?? device.getServiceRecord(for: self.serviceUUID)

        guard let record = match else {
            DispatchQueue.main.async {
                self.connecting = false
                self.timeoutWork?.cancel()
                self.statusText = "Service missing"
                self.addLog("Open Aayush OS on Pixel 7 and retry.")
            }
            return
        }

        var channelID: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&channelID) == kIOReturnSuccess else {
            DispatchQueue.main.async {
                self.connecting = false
                self.timeoutWork?.cancel()
                self.statusText = "Channel error"
            }
            return
        }

        var chan: IOBluetoothRFCOMMChannel?
        let rc = device.openRFCOMMChannelAsync(&chan, withChannelID: channelID, delegate: self)
        if rc == kIOReturnSuccess {
            self.rfcommChannel = chan
        } else {
            DispatchQueue.main.async {
                self.connecting = false
                self.timeoutWork?.cancel()
                self.statusText = "Failed"
                self.addLog("RFCOMM open failed (\(rc)).")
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
                self.statusText = "Connected"
                self.addLog("Connected over Bluetooth.")
                self.sendCommand(["cmd": "STATUS"])
            } else {
                self.connected = false
                self.rfcommChannel = nil
                self.statusText = "Failed"
                self.addLog("RFCOMM error (\(error)).")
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
            self.statusText = "Idle"
            self.addLog("Disconnected.")
        }
    }

    func sendCommand(_ dict: [String: Any]) {
        guard let ch = rfcommChannel, ch.isOpen(),
              let json = try? JSONSerialization.data(withJSONObject: dict, options: []) else {
            addLog("Not connected.")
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
                        self.addLog("Pulled clipboard (\(txt.count) chars).")
                    }
                    if let out = obj["output"] as? String { self.addLog(out) }
                }
            }
        }
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        DispatchQueue.main.async {
            self.connecting = false
            self.connected = false
            self.rfcommChannel = nil
            self.statusText = "Idle"
        }
    }
}

// =============================================================================
// WATCH CONTROLLER (BoatFlashMac BLE HELPER)
// =============================================================================

final class WatchController: ObservableObject {
    @Published var busy = false
    @Published var status = "Ready"
    @Published var progress: Int = 0
    @Published var battery: Int = -1
    @Published var firmware: String = "--"
    @Published var slot: Int = -1
    @Published var crc: String = "--"
    @Published var mtu: Int = 0
    @Published var logs: [String] = ["Ready."]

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
            self.logs.append(line)
            if self.logs.count > 8 { self.logs.removeFirst(self.logs.count - 8) }
        }
    }

    func runHelper(_ args: [String], label: String) {
        guard !busy else { return }
        guard let exe = helperURL else {
            appendLog("BLE helper missing.")
            return
        }
        DispatchQueue.main.async {
            self.busy = true
            self.status = label
            self.progress = 0
        }
        appendLog("\(label)...")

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
                        self.status = "Connected"
                        self.appendLog("Done: \(label)")
                    } else if self.status == label || self.status.hasPrefix("Flashing") {
                        self.status = "Error"
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.busy = false
                    self.status = "Error"
                    self.appendLog(error.localizedDescription)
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
                self.status = "Flashing \(pct)%"
            }
            if let ok = obj["ok"] as? Bool, ok {
                if let bat = obj["battery"] as? Int { self.battery = bat }
                if let fw = obj["firmware"] as? String { self.firmware = fw }
                if let sl = obj["slot"] as? Int { self.slot = sl }
                if let c = obj["crc"] as? String { self.crc = c }
                if let m = obj["mtu"] as? Int { self.mtu = m }
            } else if let err = obj["error"] as? String {
                self.status = "Error"
                self.appendLog(err)
            }
        }
    }

    func flashPreset(_ filename: String, title: String) {
        guard let url = presetURL(filename) else {
            appendLog("Missing \(filename)")
            return
        }
        runHelper(["flash", url.path], label: "Flashing \(title)")
    }

    func pickAndFlashFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image, UTType(filenameExtension: "bin") ?? .data]
        panel.prompt = "Flash"
        if panel.runModal() == .OK, let url = panel.url {
            runHelper(["flash", url.path, "--pos", clockPos, "--color", clockColor], label: "Flashing \(url.lastPathComponent)")
        }
    }
}

// =============================================================================
// MAC SYSTEM + USB FILE DROP CONTROLLER
// =============================================================================

final class MacSystemController: ObservableObject {
    @Published var chipName = "Apple M4"
    @Published var ramText = "--"
    @Published var batteryPct = "--"
    @Published var chargingState = "AC"
    @Published var uptimeText = "--"
    @Published var darkMode = true
    @Published var usbTunnelActive = false
    @Published var fileDropStatus = "Drop a file here to send to Pixel 7"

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

    func refresh() {
        DispatchQueue.global(qos: .utility).async {
            let chip = self.shell("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"])
            let memGb = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
            let battRaw = self.shell("/usr/bin/pmset", ["-g", "batt"])
            let upRaw = self.shell("/usr/bin/uptime", [])
            let dark = self.shell("/usr/bin/defaults", ["read", "-g", "AppleInterfaceStyle"]).lowercased().contains("dark")

            var pct = "--"
            if let r = battRaw.range(of: #"\d+%"#, options: .regularExpression) { pct = String(battRaw[r]) }
            let chg = battRaw.contains("AC Power") ? "AC Power" : "Battery"
            var upShort = upRaw
            if let r = upRaw.range(of: #"up\s+[^,]+"#, options: .regularExpression) {
                upShort = String(upRaw[r]).replacingOccurrences(of: "up ", with: "")
            }

            DispatchQueue.main.async {
                self.chipName = chip.isEmpty ? "Apple M4" : chip
                self.ramText = String(format: "%.0f GB", memGb)
                self.batteryPct = pct
                self.chargingState = chg
                self.uptimeText = upShort
                self.darkMode = dark
            }
        }
    }

    func setupUsbTunnelAndBridge() {
        DispatchQueue.global(qos: .utility).async {
            let devs = self.shell(self.adbPath, ["devices"])
            let hasPixel = devs.components(separatedBy: "\n").dropFirst().contains { $0.contains("\tdevice") }
            var tunnelOk = false
            if hasPixel {
                _ = self.shell(self.adbPath, ["reverse", "tcp:8181", "tcp:8181"])
                _ = self.shell(self.adbPath, ["forward", "tcp:8183", "tcp:8183"])
                tunnelOk = true
            }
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
                    self.fileDropStatus = "Drop a file here or share from Pixel"
                }
            }
        }
    }

    func sendFileToPixel(_ url: URL) {
        let filename = url.lastPathComponent
        DispatchQueue.main.async { self.fileDropStatus = "Sending \(filename)..." }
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
                    self.fileDropStatus = "Sent \(filename) to Pixel"
                } else {
                    self.fileDropStatus = "Connect Pixel via USB first"
                }
            }
        }
    }

    func pickAndSendFileToPixel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Send"
        if panel.runModal() == .OK, let url = panel.url {
            sendFileToPixel(url)
        }
    }

    func openPixelDropFolder() {
        let dir = NSHomeDirectory() + "/Downloads/PixelDrop"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: dir))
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
// MINIMALIST UI COMPONENTS
// =============================================================================

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(AayushTheme.textSec)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(AayushTheme.elevated)
        .overlay(Capsule().stroke(AayushTheme.border, lineWidth: 1))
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
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(AayushTheme.textMut)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundColor(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AayushTheme.elevated.opacity(0.65))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(AayushTheme.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct ActionPill: View {
    let title: String
    var icon: String? = nil
    var primary: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundColor(primary ? AayushTheme.obsidian : AayushTheme.textPri)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(primary ? AayushTheme.papaya : AayushTheme.elevated)
            .overlay(Capsule().stroke(primary ? AayushTheme.papaya : AayushTheme.border, lineWidth: 1))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct BentoCard<Content: View>: View {
    let title: String
    var badge: StatusBadge? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(AayushTheme.textSec)
                Spacer()
                if let b = badge { b }
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AayushTheme.carbon)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(AayushTheme.border, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

struct ContentView: View {
    @StateObject private var watch = WatchController()
    @StateObject private var mac = MacSystemController()
    @StateObject private var pixelBt = PixelBluetoothClient()
    @State private var selectedTab: AppTab = .home

    var body: some View {
        HStack(spacing: 0) {
            // Sidebar
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Text("81")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(AayushTheme.obsidian)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(AayushTheme.papaya)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    Text("Aayush OS")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(AayushTheme.textPri)
                }
                .padding(.bottom, 8)

                ForEach(AppTab.allCases, id: \.self) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 16)
                            Text(tab.rawValue)
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                        }
                        .foregroundColor(selectedTab == tab ? AayushTheme.textPri : AayushTheme.textSec)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(selectedTab == tab ? AayushTheme.elevated : Color.clear)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(selectedTab == tab ? AayushTheme.border : Color.clear, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Circle().fill(AayushTheme.green).frame(width: 6, height: 6)
                        Text("Mac • \(mac.batteryPct)")
                            .font(.system(size: 11))
                            .foregroundColor(AayushTheme.textSec)
                    }
                    HStack(spacing: 8) {
                        Circle().fill(mac.usbTunnelActive ? AayushTheme.green : AayushTheme.textMut).frame(width: 6, height: 6)
                        Text("Pixel 7 • \(mac.usbTunnelActive ? "USB" : "Idle")")
                            .font(.system(size: 11))
                            .foregroundColor(AayushTheme.textSec)
                    }
                    HStack(spacing: 8) {
                        Circle().fill(watch.busy ? AayushTheme.papaya : AayushTheme.green).frame(width: 6, height: 6)
                        Text("Watch • \(watch.battery >= 0 ? "\(watch.battery)%" : "BLE")")
                            .font(.system(size: 11))
                            .foregroundColor(AayushTheme.textSec)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AayushTheme.carbon)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(AayushTheme.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .padding(18)
            .frame(width: 210)
            .frame(maxHeight: .infinity)
            .background(AayushTheme.sidebar)

            Divider().background(AayushTheme.border)

            // Main Canvas
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(selectedTab.rawValue)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(AayushTheme.textPri)
                        Spacer()
                        StatusBadge(text: mac.usbTunnelActive ? "USB Connected" : "Local", color: mac.usbTunnelActive ? AayushTheme.green : AayushTheme.textMut)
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
                .padding(24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AayushTheme.obsidian)
        }
        .frame(minWidth: 880, minHeight: 600)
        .background(AayushTheme.obsidian)
        .preferredColorScheme(.dark)
    }

    private var homeBentoView: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                BentoCard(
                    title: "MacBook Air",
                    badge: StatusBadge(text: mac.chargingState, color: AayushTheme.green)
                ) {
                    HStack(spacing: 10) {
                        StatTile(label: "BATTERY", value: mac.batteryPct, accent: AayushTheme.green)
                        StatTile(label: "MEMORY", value: mac.ramText)
                        StatTile(label: "UPTIME", value: mac.uptimeText)
                    }
                    HStack(spacing: 8) {
                        ActionPill(title: "Refresh", icon: "arrow.clockwise", primary: true) { mac.refresh() }
                        ActionPill(title: mac.darkMode ? "Light" : "Dark", icon: mac.darkMode ? "sun.max" : "moon") { mac.toggleDarkMode() }
                        ActionPill(title: "Sleep", icon: "lock") { mac.lockScreen() }
                        ActionPill(title: "Chime", icon: "bell") { mac.playChime() }
                    }
                }

                BentoCard(
                    title: "Watch Flash",
                    badge: StatusBadge(text: watch.status, color: watch.busy ? AayushTheme.papaya : AayushTheme.green)
                ) {
                    HStack(spacing: 10) {
                        StatTile(label: "BATTERY", value: watch.battery >= 0 ? "\(watch.battery)%" : "--", accent: AayushTheme.green)
                        StatTile(label: "SLOT", value: watch.slot >= 0 ? "\(watch.slot)" : "--", accent: AayushTheme.papaya)
                        StatTile(label: "FIRMWARE", value: watch.firmware)
                    }
                    HStack(spacing: 8) {
                        ActionPill(title: "Read Stats", icon: "antenna.radiowaves.left.and.right", primary: true) { watch.runHelper(["stats"], label: "Reading") }
                        ActionPill(title: "Sync Time", icon: "clock") { watch.runHelper(["sync-time"], label: "Syncing") }
                        ActionPill(title: "Find", icon: "waveform") { watch.runHelper(["buzz", "3"], label: "Buzzing") }
                    }
                }
            }

            BentoCard(
                title: "File Drop",
                badge: StatusBadge(
                    text: mac.usbTunnelActive ? "USB Ready" : "Disconnected",
                    color: mac.usbTunnelActive ? AayushTheme.green : AayushTheme.amber
                )
            ) {
                Text(mac.fileDropStatus)
                    .font(.system(size: 12))
                    .foregroundColor(AayushTheme.textSec)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AayushTheme.elevated.opacity(0.45))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(AayushTheme.border, style: StrokeStyle(lineWidth: 1, dash: [5])))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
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
                    ActionPill(title: "Send to Pixel", icon: "arrow.up.doc", primary: true) { mac.pickAndSendFileToPixel() }
                    ActionPill(title: "Open PixelDrop", icon: "folder") { mac.openPixelDropFolder() }
                    ActionPill(title: "Reconnect USB", icon: "cable.connector") { mac.setupUsbTunnelAndBridge() }
                }
            }
        }
    }

    private var watchStudioView: some View {
        VStack(spacing: 16) {
            BentoCard(
                title: "Telemetry & Controls",
                badge: StatusBadge(text: watch.status, color: watch.busy ? AayushTheme.papaya : AayushTheme.green)
            ) {
                HStack(spacing: 10) {
                    StatTile(label: "BATTERY", value: watch.battery >= 0 ? "\(watch.battery)%" : "--", accent: AayushTheme.green)
                    StatTile(label: "FIRMWARE", value: watch.firmware)
                    StatTile(label: "SLOT", value: watch.slot >= 0 ? "\(watch.slot)" : "--", accent: AayushTheme.papaya)
                    StatTile(label: "CRC-16", value: watch.crc)
                    StatTile(label: "MTU", value: watch.mtu > 0 ? "\(watch.mtu)" : "--")
                }
                HStack(spacing: 8) {
                    ActionPill(title: "Read Stats", icon: "antenna.radiowaves.left.and.right", primary: true) { watch.runHelper(["stats"], label: "Reading") }
                    ActionPill(title: "Sync 24h", icon: "clock") { watch.runHelper(["sync-time"], label: "Syncing") }
                    ActionPill(title: "Sync 12h", icon: "clock") { watch.runHelper(["sync-time", "--12h"], label: "Syncing") }
                    ActionPill(title: "Find Watch", icon: "waveform") { watch.runHelper(["buzz", "3"], label: "Buzzing") }
                }
            }

            HStack(alignment: .top, spacing: 16) {
                BentoCard(title: "Slots") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 85), spacing: 8)], spacing: 8) {
                        ForEach([0, 1, 2, 3, 4, 5], id: \.self) { s in
                            ActionPill(title: "Slot \(s)") { watch.runHelper(["slot", "\(s)"], label: "Slot \(s)") }
                        }
                        ActionPill(title: "Slot 7", primary: true) { watch.runHelper(["slot", "7"], label: "Slot 7") }
                    }
                }

                BentoCard(title: "Presets") {
                    HStack(spacing: 8) {
                        ActionPill(title: "Flagship v4", primary: true) { watch.flashPreset("spider_flagship_v4.bin", title: "Flagship v4") }
                        ActionPill(title: "Flagship v3") { watch.flashPreset("spider_flagship_v3.bin", title: "Flagship v3") }
                        ActionPill(title: "All-In-One") { watch.flashPreset("spider_all_in_one_hud.bin", title: "All-In-One") }
                    }
                }
            }

            BentoCard(title: "Custom Dial") {
                HStack(spacing: 8) {
                    ForEach(["upper", "lower", "top"], id: \.self) { pos in
                        ActionPill(title: pos.capitalized, primary: watch.clockPos == pos) { watch.clockPos = pos }
                    }
                    Spacer()
                    ForEach([("White", "FFFFFF"), ("Papaya", "FF8000"), ("Red", "EB2032"), ("Cyan", "00E5FF")], id: \.1) { name, hex in
                        ActionPill(title: name, primary: watch.clockColor == hex) { watch.clockColor = hex }
                    }
                }
                HStack(spacing: 12) {
                    ActionPill(title: "Choose Image or .bin", icon: "photo", primary: true) { watch.pickAndFlashFile() }
                    if watch.progress > 0 || watch.busy {
                        ProgressView(value: Double(watch.progress), total: 100.0).tint(AayushTheme.papaya)
                        Text("\(watch.progress)%")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(AayushTheme.papaya)
                    }
                }
                Text(watch.logs.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(AayushTheme.textSec)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AayushTheme.obsidian)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(AayushTheme.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var pixelBtView: some View {
        VStack(spacing: 16) {
            BentoCard(
                title: "Pixel 7",
                badge: StatusBadge(
                    text: pixelBt.statusText,
                    color: pixelBt.connected ? AayushTheme.green : (pixelBt.connecting ? AayushTheme.papaya : AayushTheme.textMut)
                )
            ) {
                HStack(spacing: 10) {
                    StatTile(label: "DEVICE", value: pixelBt.deviceName)
                    StatTile(label: "BATTERY", value: pixelBt.pixelBattery, accent: AayushTheme.green)
                    StatTile(label: "TEMP", value: pixelBt.pixelTemp)
                    StatTile(label: "USB TUNNEL", value: mac.usbTunnelActive ? "Active" : "Idle")
                }
                HStack(spacing: 8) {
                    ActionPill(title: pixelBt.connecting ? "Connecting" : "Connect BT", icon: "dot.radiowaves.left.and.right", primary: true) {
                        pixelBt.connectToPixel()
                    }
                    ActionPill(title: "Refresh", icon: "arrow.clockwise") { pixelBt.sendCommand(["cmd": "STATUS"]) }
                    ActionPill(title: "Disconnect", icon: "xmark") { pixelBt.disconnect() }
                    ActionPill(title: "BT Settings", icon: "gearshape") { pixelBt.openMacBluetoothSettings() }
                }
            }

            BentoCard(title: "Clipboard & Log") {
                HStack(spacing: 8) {
                    ActionPill(title: "Push Clipboard", icon: "arrow.up", primary: true) { pixelBt.pushMacClipboard() }
                    ActionPill(title: "Pull Clipboard", icon: "arrow.down") { pixelBt.sendCommand(["cmd": "CLIP_GET"]) }
                    ActionPill(title: "Ping", icon: "bell") { pixelBt.sendCommand(["cmd": "RING"]) }
                }
                if !pixelBt.lastClipboard.isEmpty {
                    Text(pixelBt.lastClipboard)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(AayushTheme.green)
                }
                Text(pixelBt.logs.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(AayushTheme.textSec)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AayushTheme.obsidian)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(AayushTheme.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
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
        WindowGroup("Aayush OS") {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
    }
}
