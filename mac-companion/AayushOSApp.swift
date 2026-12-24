import AppKit
import IOBluetooth
import SwiftUI
import UniformTypeIdentifiers

// =============================================================================
// AAYUSH OS V3 — NATIVE macOS DESKTOP APP (CARBON BLACK + MCLAREN #81 PAPAYA)
// Zero-Network Bluetooth-First Ecosystem (MacBook Air M4 × Pixel 7 × boAt FLASH)
// =============================================================================

enum AayushTheme {
    static let obsidian = Color(red: 0.04, green: 0.04, blue: 0.04)
    static let carbon   = Color(red: 0.08, green: 0.08, blue: 0.08)
    static let elevated = Color(red: 0.12, green: 0.12, blue: 0.12)
    static let border   = Color(red: 0.20, green: 0.20, blue: 0.20)
    static let papaya   = Color(red: 1.00, green: 0.50, blue: 0.00)
    static let green    = Color(red: 0.00, green: 0.90, blue: 0.46)
    static let red      = Color(red: 1.00, green: 0.32, blue: 0.32)
    static let textPri  = Color.white
    static let textSec  = Color(white: 0.68)
}

enum AppTab: String, CaseIterable {
    case home  = "🏠 HOME"
    case watch = "⌚ FLASH WATCH"
    case pixel = "📱 PIXEL 7 (BLUETOOTH)"
}

// =============================================================================
// DIRECT BLUETOOTH RFCOMM CLIENT (MACBOOK <-> PIXEL 7, ZERO WI-FI)
// =============================================================================

final class PixelBluetoothClient: NSObject, ObservableObject, IOBluetoothRFCOMMChannelDelegate, IOBluetoothDeviceAsyncCallbacks {
    @Published var connected = false
    @Published var statusText = "DISCONNECTED (BLUETOOTH)"
    @Published var deviceName = "Pixel 7"
    @Published var pixelBattery = "--%"
    @Published var pixelTemp = "--°C"
    @Published var lastClipboard = ""
    @Published var logs: [String] = ["Pair Pixel 7 in macOS Bluetooth Settings once, then tap CONNECT VIA BLUETOOTH."]

    private var rfcommChannel: IOBluetoothRFCOMMChannel?
    private var targetDevice: IOBluetoothDevice?
    private var rxBuffer = Data()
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

    func pairedDevicesSummary() -> [IOBluetoothDevice] {
        (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
    }

    func connectToPixel() {
        let paired = pairedDevicesSummary()
        let target = paired.first {
            let n = ($0.name ?? "").lowercased()
            return n.contains("pixel") || n.contains("panther") || n.contains("aayush")
        }

        guard let dev = target else {
            DispatchQueue.main.async {
                self.statusText = "PIXEL 7 NOT PAIRED"
                self.addLog("No paired Pixel found. Open macOS Bluetooth Settings & pair Pixel 7 first.")
            }
            return
        }

        self.targetDevice = dev
        DispatchQueue.main.async {
            self.deviceName = dev.name ?? "Pixel 7"
            self.statusText = "QUERYING SDP OVER BT..."
            self.addLog("Found paired device: \(self.deviceName) (\(dev.addressString ?? ""))")
        }

        let rc = dev.performSDPQuery(self)
        if rc != kIOReturnSuccess {
            DispatchQueue.main.async {
                self.statusText = "SDP QUERY FAILED"
                self.addLog("performSDPQuery failed (code \(rc)).")
            }
        }
    }

    func remoteNameRequestComplete(_ device: IOBluetoothDevice!, status: IOReturn) {}
    func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {}

    func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        if status != kIOReturnSuccess {
            DispatchQueue.main.async {
                self.statusText = "SDP FAILED (\(status))"
                self.addLog("SDP query failed (status \(status)). Ensure Bluetooth is on & Pixel unlocked.")
            }
            return
        }
        let services = (device.services as? [IOBluetoothSDPServiceRecord]) ?? []
        let match = services.first { rec in
            if let name = rec.getServiceName(), name == "AayushOS_BT" { return true }
            if rec.hasService(from: [self.serviceUUID]) { return true }
            return false
        } ?? device.getServiceRecord(for: self.serviceUUID)

        guard let record = match else {
            let names = services.compactMap { $0.getServiceName() }.joined(separator: ", ")
            DispatchQueue.main.async {
                self.statusText = "OPEN AAYUSH OS ON PIXEL"
                self.addLog("AayushOS_BT not in SDP (\(services.count) services: \(names)).")
            }
            return
        }
        var channelID: BluetoothRFCOMMChannelID = 0
        if record.getRFCOMMChannelID(&channelID) != kIOReturnSuccess {
            DispatchQueue.main.async {
                self.statusText = "RFCOMM CHANNEL ERROR"
                self.addLog("Could not read RFCOMM channel ID.")
            }
            return
        }

        var chan: IOBluetoothRFCOMMChannel?
        let rc = device.openRFCOMMChannelAsync(&chan, withChannelID: channelID, delegate: self)
        if rc == kIOReturnSuccess {
            self.rfcommChannel = chan
            DispatchQueue.main.async {
                self.statusText = "OPENING RFCOMM CH \(channelID)..."
                self.addLog("Opening RFCOMM channel \(channelID) to \(self.deviceName)...")
            }
        } else {
            DispatchQueue.main.async {
                self.connected = false
                self.statusText = "BT CONNECT FAILED (\(rc))"
                self.addLog("Failed to start RFCOMM open (code \(rc)).")
            }
        }
    }

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        DispatchQueue.main.async {
            if error == kIOReturnSuccess, let c = rfcommChannel {
                self.rfcommChannel = c
                self.connected = true
                self.statusText = "CONNECTED (BT RFCOMM)"
                self.addLog("Connected directly to \(self.deviceName) over Bluetooth!")
                self.sendCommand(["cmd": "STATUS"])
            } else {
                self.connected = false
                self.rfcommChannel = nil
                self.statusText = "BT OPEN FAILED (\(error))"
                self.addLog("RFCOMM open failed (status \(error)). Ensure Pixel 7 Bluetooth is ON.")
            }
        }
    }

    func disconnect() {
        rfcommChannel?.close()
        rfcommChannel = nil
        DispatchQueue.main.async {
            self.connected = false
            self.statusText = "DISCONNECTED (BLUETOOTH)"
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

    // IOBluetoothRFCOMMChannelDelegate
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
                        self.addLog("Pulled Pixel clipboard to Mac (\(txt.count) chars).")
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
            self.connected = false
            self.rfcommChannel = nil
            self.statusText = "DISCONNECTED (BLUETOOTH)"
            self.addLog("Bluetooth channel closed by Pixel 7.")
        }
    }
}

// =============================================================================
// BOAT WATCH FLASH BLE CONTROLLER (USES BoatFlashMac CoreBluetooth HELPER)
// =============================================================================

final class WatchController: ObservableObject {
    @Published var busy = false
    @Published var status = "IDLE"
    @Published var progress: Int = 0
    @Published var battery: Int = -1
    @Published var firmware: String = "--"
    @Published var slot: Int = -1
    @Published var crc: String = "--"
    @Published var mtu: Int = 0
    @Published var logs: [String] = ["Ready. Wake FLASH watch & ensure phone boAt app is closed."]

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
            if self.logs.count > 12 { self.logs.removeFirst(self.logs.count - 12) }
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
                        self.status = "READY"
                        self.appendLog("Completed: \(label)")
                    } else if self.status == label || self.status.hasPrefix("FLASHING") {
                        self.status = "ERROR"
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.busy = false
                    self.status = "ERROR"
                    self.appendLog("Failed to run helper: \(error.localizedDescription)")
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
    @Published var chipName = "Apple Silicon"
    @Published var osVersion = ""
    @Published var ramText = "--"
    @Published var batteryText = "--"
    @Published var uptimeText = "--"
    @Published var darkMode = true

    init() {
        refresh()
    }

    func refresh() {
        DispatchQueue.global(qos: .utility).async {
            let chip = self.shell("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"])
            let memBytes = ProcessInfo.processInfo.physicalMemory
            let memGb = Double(memBytes) / (1024.0 * 1024.0 * 1024.0)
            let ver = ProcessInfo.processInfo.operatingSystemVersionString
            let batt = self.shell("/usr/bin/pmset", ["-g", "batt"]).components(separatedBy: "\n").dropFirst().first ?? "--"
            let up = self.shell("/usr/bin/uptime", [])
            let dark = self.shell("/usr/bin/defaults", ["read", "-g", "AppleInterfaceStyle"]).lowercased().contains("dark")

            DispatchQueue.main.async {
                self.chipName = chip.isEmpty ? "Apple M4" : chip
                self.ramText = String(format: "%.0f GB Unified", memGb)
                self.osVersion = ver
                self.batteryText = batt.trimmingCharacters(in: .whitespacesAndNewlines)
                self.uptimeText = up.trimmingCharacters(in: .whitespacesAndNewlines)
                self.darkMode = dark
            }
        }
    }

    func toggleDarkMode() {
        let next = !darkMode
        _ = shell("/usr/bin/osascript", ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(next)"])
        refresh()
    }

    func lockScreen() {
        _ = shell("/usr/bin/pmset", ["displaysleepnow"])
    }

    func playChime() {
        _ = shell("/usr/bin/afplay", ["/System/Library/Sounds/Glass.aiff"])
    }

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

struct PillButton: View {
    let title: String
    var highlight: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(highlight ? AayushTheme.obsidian : AayushTheme.textPri)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(highlight ? AayushTheme.papaya : AayushTheme.elevated)
                .overlay(
                    Capsule().stroke(highlight ? AayushTheme.papaya : AayushTheme.border, lineWidth: 1)
                )
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct AayushCard<Content: View>: View {
    let title: String
    var highlight: Bool = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .tracking(1.2)
                .foregroundColor(AayushTheme.papaya)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AayushTheme.carbon)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(highlight ? AayushTheme.papaya : AayushTheme.border, lineWidth: highlight ? 1.5 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct ContentView: View {
    @StateObject private var watch = WatchController()
    @StateObject private var mac = MacSystemController()
    @StateObject private var pixelBt = PixelBluetoothClient()
    @State private var selectedTab: AppTab = .home

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AAYUSH OS V3 // BLUETOOTH-FIRST PRIVATE ECOSYSTEM")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .tracking(1.5)
                        .foregroundColor(AayushTheme.papaya)
                    Text("MacBook Air M4 × Pixel 7 × boAt Watch Flash")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(AayushTheme.textPri)
                }
                Spacer()
                Text("#81 PIASTRI")
                    .font(.system(size: 12, weight: .heavy, design: .monospaced))
                    .foregroundColor(AayushTheme.obsidian)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(AayushTheme.papaya)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .padding(18)
            .background(AayushTheme.obsidian)

            HStack(spacing: 8) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    PillButton(title: tab.rawValue, highlight: selectedTab == tab) {
                        selectedTab = tab
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
            .background(AayushTheme.obsidian)

            Divider().background(AayushTheme.border)

            ScrollView {
                VStack(spacing: 14) {
                    switch selectedTab {
                    case .home:
                        homeTabView
                    case .watch:
                        watchTabView
                    case .pixel:
                        pixelTabView
                    }
                }
                .padding(18)
            }
            .background(AayushTheme.obsidian)
        }
        .frame(minWidth: 780, minHeight: 620)
        .background(AayushTheme.obsidian)
        .preferredColorScheme(.dark)
    }

    private var homeTabView: some View {
        VStack(spacing: 14) {
            AayushCard(title: "MACBOOK AIR M4 // LIVE HARDWARE TELEMETRY", highlight: true) {
                Text("CHIP: \(mac.chipName) • RAM: \(mac.ramText)\nOS: \(mac.osVersion)\nBATTERY: \(mac.batteryText)\nUPTIME: \(mac.uptimeText)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(AayushTheme.textPri)
                HStack(spacing: 8) {
                    PillButton(title: "🔄 REFRESH", highlight: true) { mac.refresh() }
                    PillButton(title: mac.darkMode ? "☀️ LIGHT MODE" : "🌙 DARK MODE") { mac.toggleDarkMode() }
                    PillButton(title: "🔒 SLEEP DISPLAY") { mac.lockScreen() }
                    PillButton(title: "🔔 CHIME") { mac.playChime() }
                }
            }

            AayushCard(title: "PIXEL 7 PANTHER // DIRECT BLUETOOTH LINK (ZERO WI-FI)") {
                HStack {
                    Text("DEVICE: \(pixelBt.deviceName) • LINK: \(pixelBt.statusText)\nBATTERY: \(pixelBt.pixelBattery) • TEMP: \(pixelBt.pixelTemp)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(AayushTheme.textPri)
                    Spacer()
                }
                HStack(spacing: 8) {
                    PillButton(title: pixelBt.connected ? "🔄 REFRESH BT" : "📡 CONNECT BT", highlight: true) {
                        if pixelBt.connected { pixelBt.sendCommand(["cmd": "STATUS"]) }
                        else { pixelBt.connectToPixel() }
                    }
                    PillButton(title: "📋 PUSH CLIPBOARD") { pixelBt.pushMacClipboard() }
                    PillButton(title: "📥 PULL CLIPBOARD") { pixelBt.sendCommand(["cmd": "CLIP_GET"]) }
                    PillButton(title: "⚙️ BT SETTINGS") { pixelBt.openMacBluetoothSettings() }
                }
            }

            AayushCard(title: "BOAT WATCH FLASH // QUICK BLE CONTROL") {
                Text(String(format: "BATTERY: %@ • FW: %@ • SLOT: %@ • CRC: %@",
                            watch.battery >= 0 ? "\(watch.battery)%" : "--%",
                            watch.firmware,
                            watch.slot >= 0 ? "\(watch.slot)" : "--",
                            watch.crc))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(AayushTheme.textPri)
                HStack(spacing: 8) {
                    PillButton(title: "📡 READ STATS", highlight: true) { watch.runHelper(["stats"], label: "READING STATS") }
                    PillButton(title: "🕒 SYNC 24H") { watch.runHelper(["sync-time"], label: "SYNC TIME 24H") }
                    PillButton(title: "📳 FIND WATCH") { watch.runHelper(["buzz", "3"], label: "FIND WATCH") }
                    PillButton(title: "⌚ OPEN STUDIO") { selectedTab = .watch }
                }
            }
        }
    }

    private var watchTabView: some View {
        VStack(spacing: 14) {
            AayushCard(title: "BOAT WATCH FLASH // K6 BLE CONTROLLER", highlight: true) {
                HStack {
                    Text(String(format: "DEVICE: FLASH (08:7C:85:06:37:E6) • MTU: %@\nBATTERY: %@ • FW: %@ • SLOT: %@ • CRC: %@",
                                watch.mtu > 0 ? "\(watch.mtu)" : "--",
                                watch.battery >= 0 ? "\(watch.battery)%" : "--%",
                                watch.firmware,
                                watch.slot >= 0 ? "\(watch.slot)" : "--",
                                watch.crc))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(AayushTheme.textPri)
                    Spacer()
                    Text(watch.status)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(watch.busy ? AayushTheme.obsidian : AayushTheme.green)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(watch.busy ? AayushTheme.papaya : AayushTheme.elevated)
                        .clipShape(Capsule())
                }
                HStack(spacing: 8) {
                    PillButton(title: "📡 READ STATS", highlight: true) { watch.runHelper(["stats"], label: "READING STATS") }
                    PillButton(title: "🕒 SYNC TIME (24H)") { watch.runHelper(["sync-time"], label: "SYNC TIME 24H") }
                    PillButton(title: "🕒 SYNC TIME (12H)") { watch.runHelper(["sync-time", "--12h"], label: "SYNC TIME 12H") }
                    PillButton(title: "📳 FIND WATCH (3×)") { watch.runHelper(["buzz", "3"], label: "FIND WATCH") }
                }
            }

            AayushCard(title: "INSTANT WATCHFACE SLOT SWITCHER (0.1S)") {
                HStack(spacing: 8) {
                    ForEach([0, 1, 2, 3, 4, 5], id: \.self) { s in
                        PillButton(title: "SLOT \(s)") {
                            watch.runHelper(["slot", "\(s)"], label: "SWITCH SLOT \(s)")
                        }
                    }
                    PillButton(title: "SLOT 7 (CUSTOM)", highlight: true) {
                        watch.runHelper(["slot", "7"], label: "SWITCH SLOT 7")
                    }
                }
            }

            AayushCard(title: "WATCHFACE STUDIO & FLASHER (BGR565 + CRC-16/BUYPASS)") {
                Text("BUNDLED SPIDER-MAN HUDS (1-TAP FLASH):")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(AayushTheme.textSec)
                HStack(spacing: 8) {
                    PillButton(title: "🕷️ FLAGSHIP v4", highlight: true) {
                        watch.flashPreset("spider_flagship_v4.bin", title: "Flagship v4")
                    }
                    PillButton(title: "🕸️ FLAGSHIP v3") {
                        watch.flashPreset("spider_flagship_v3.bin", title: "Flagship v3")
                    }
                    PillButton(title: "⚡ ALL-IN-ONE HUD") {
                        watch.flashPreset("spider_all_in_one_hud.bin", title: "All-In-One HUD")
                    }
                }

                Divider().background(AayushTheme.border)

                Text("CUSTOM PHOTO WALLPAPER OR .BIN DIAL:")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(AayushTheme.textSec)

                HStack(spacing: 8) {
                    ForEach(["upper", "lower", "top"], id: \.self) { pos in
                        PillButton(title: "POS: \(pos.uppercased())", highlight: watch.clockPos == pos) {
                            watch.clockPos = pos
                        }
                    }
                    Spacer()
                    ForEach([("WHITE", "FFFFFF"), ("PAPAYA", "FF8000"), ("RED", "EB2032"), ("CYAN", "00E5FF")], id: \.1) { name, hex in
                        PillButton(title: name, highlight: watch.clockColor == hex) {
                            watch.clockColor = hex
                        }
                    }
                }

                HStack(spacing: 8) {
                    PillButton(title: "🖼️ PICK PHOTO OR .BIN & FLASH", highlight: true) {
                        watch.pickAndFlashFile()
                    }
                    if watch.progress > 0 || watch.busy {
                        ProgressView(value: Double(watch.progress), total: 100.0)
                            .tint(AayushTheme.papaya)
                        Text("\(watch.progress)%")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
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

    private var pixelTabView: some View {
        VStack(spacing: 14) {
            AayushCard(title: "PIXEL 7 PANTHER // DIRECT BLUETOOTH RFCOMM (PRIVATE, NO WI-FI)", highlight: true) {
                Text("STATUS: \(pixelBt.statusText)\nDEVICE: \(pixelBt.deviceName) • BATTERY: \(pixelBt.pixelBattery) • TEMP: \(pixelBt.pixelTemp)")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(pixelBt.connected ? AayushTheme.green : AayushTheme.textPri)
                HStack(spacing: 8) {
                    PillButton(title: "📡 CONNECT VIA BLUETOOTH", highlight: true) { pixelBt.connectToPixel() }
                    PillButton(title: "🔄 REFRESH STATS") { pixelBt.sendCommand(["cmd": "STATUS"]) }
                    PillButton(title: "🔌 DISCONNECT") { pixelBt.disconnect() }
                    PillButton(title: "⚙️ MAC BT SETTINGS") { pixelBt.openMacBluetoothSettings() }
                }
            }

            AayushCard(title: "BLUETOOTH CLIPBOARD & DEVICE ACTIONS") {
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
        WindowGroup("Aayush OS V3") {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
    }
}
