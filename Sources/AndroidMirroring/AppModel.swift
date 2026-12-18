import AppKit
import Foundation
import SwiftUI

struct AndroidDevice: Identifiable, Hashable {
    let serial: String
    let state: String      // "device", "unauthorized", "offline", ...
    let model: String

    var id: String { serial }
    var isReady: Bool { state == "device" }
    var isWireless: Bool { serial.contains(":") || serial.contains("._adb-tls-connect") }
    var displayName: String {
        model.isEmpty ? serial : model.replacingOccurrences(of: "_", with: " ")
    }
    var connectionLabel: String { isWireless ? "Wi-Fi" : "USB" }

    /// Parses the output of `adb devices -l`.
    static func parse(_ output: String) -> [AndroidDevice] {
        output.split(separator: "\n").compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("List of devices"), !line.hasPrefix("*") else { return nil }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2 else { return nil }
            let model = parts.first(where: { $0.hasPrefix("model:") })
                .map { String($0.dropFirst("model:".count)) } ?? ""
            return AndroidDevice(serial: parts[0], state: parts[1], model: model)
        }
    }
}

/// Keys for user settings, shared by the model and the Settings view.
enum Pref {
    static let autoMirror = "autoMirror"
    static let alwaysOnTop = "alwaysOnTop"
    static let borderless = "borderless"
    static let turnScreenOff = "turnScreenOff"
    static let stayAwake = "stayAwake"
    static let audio = "audio"
    static let maxSize = "maxSize"
    static let hideLauncher = "hideLauncher"
    static let savedAddresses = "savedAddresses"
    static let useScrcpyWindow = "useScrcpyWindow"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            autoMirror: false,
            alwaysOnTop: false,
            borderless: false,
            turnScreenOff: false,
            stayAwake: true,
            audio: true,
            maxSize: 1600,
            hideLauncher: true,
            useScrcpyWindow: false,
            savedAddresses: [String](),
        ])
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var devices: [AndroidDevice] = []
    @Published private(set) var adbPath: String?
    @Published private(set) var scrcpyPath: String?
    @Published private(set) var brewPath: String?
    @Published private(set) var mirroring: Set<String> = []
    @Published private(set) var busy: Set<String> = []
    @Published var message: String?

    @Published private(set) var installing = false
    @Published private(set) var installLog = ""

    var toolsReady: Bool { adbPath != nil && scrcpyPath != nil }

    /// Phones shown inside this app's own windows.
    @Published private(set) var inAppSessions: [String: MirrorSession] = [:]
    /// Phones shown in scrcpy's separate window (optional, adds phone audio).
    private var sessions: [String: Process] = [:]
    private var scrcpyServer: (path: String, version: String)?
    /// Set by the views, so the model can open a phone window.
    var openWindow: OpenWindowAction?
    private var knownSerials: Set<String> = []
    private var pollTask: Task<Void, Never>?
    private let defaults = UserDefaults.standard

    init() {
        Pref.registerDefaults()
        refreshTools()
        pollTask = Task { [weak self] in
            await self?.reconnectSavedAddresses()
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    // MARK: - Tools

    func refreshTools() {
        adbPath = Tools.find("adb")
        scrcpyPath = Tools.find("scrcpy")
        brewPath = Tools.find("brew")
        if scrcpyServer == nil, let scrcpyPath {
            DispatchQueue.global().async {
                let server = Tools.scrcpyServer(scrcpyPath: scrcpyPath)
                DispatchQueue.main.async { self.scrcpyServer = server }
            }
        }
    }

    /// Installs scrcpy and Android platform-tools with Homebrew, streaming the log into the UI.
    func installTools() {
        guard let brew = brewPath, !installing else { return }
        installing = true
        installLog = ""

        var steps: [[String]] = []
        if scrcpyPath == nil { steps.append(["install", "scrcpy"]) }
        if adbPath == nil { steps.append(["install", "--cask", "android-platform-tools"]) }

        Task {
            for args in steps {
                appendLog("$ brew \(args.joined(separator: " "))\n")
                let status = await stream(brew, args)
                if status != 0 {
                    appendLog("\nbrew exited with status \(status).\n")
                    break
                }
            }
            installing = false
            refreshTools()
        }
    }

    private func appendLog(_ text: String) {
        installLog += text
        if installLog.count > 20_000 { installLog = String(installLog.suffix(15_000)) }
    }

    private func stream(_ executable: String, _ arguments: [String]) async -> Int32 {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            var env = Tools.environment
            env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
            env["NONINTERACTIVE"] = "1"
            process.environment = env
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                let text = String(decoding: data, as: UTF8.self)
                Task { @MainActor [weak self] in self?.appendLog(text) }
            }
            process.terminationHandler = { p in
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: p.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                Task { @MainActor [weak self] in self?.appendLog(error.localizedDescription + "\n") }
                continuation.resume(returning: -1)
            }
        }
    }

    // MARK: - Devices

    private var polling = false

    func poll() async {
        if !toolsReady { refreshTools() }
        guard let adb = adbPath, !polling else { return }
        polling = true
        defer { polling = false }

        let result = await Tools.run(adb, ["devices", "-l"])
        guard result.status == 0 else { return }
        var found = AndroidDevice.parse(result.output)
        // A phone on Wi-Fi can be listed twice: by IP and by its mDNS name. Keep the IP one.
        let listed = found
        found.removeAll { device in
            device.serial.contains("._adb-tls-connect.") &&
                listed.contains { $0.serial != device.serial && $0.isWireless && $0.model == device.model && !$0.serial.contains("._adb-tls-connect.") }
        }
        if found != devices { devices = found }

        // Auto-mirror phones that just became ready, the way iPhone Mirroring opens on its own.
        let ready = Set(found.filter(\.isReady).map(\.serial))
        let newlyReady = ready.subtracting(knownSerials)
        knownSerials = ready
        if defaults.bool(forKey: Pref.autoMirror) && toolsReady {
            for device in found where newlyReady.contains(device.serial) && !mirroring.contains(device.serial) {
                mirror(device)
            }
        }
    }

    func mirror(_ device: AndroidDevice) {
        guard device.isReady, !mirroring.contains(device.serial) else { return }
        if defaults.bool(forKey: Pref.useScrcpyWindow) {
            mirrorInScrcpyWindow(device)
        } else {
            mirrorInApp(device)
        }
    }

    private var mainWindow: NSWindow? {
        NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true })
    }

    private func mirrorInApp(_ device: AndroidDevice) {
        guard let adb = adbPath else { return }
        guard let server = scrcpyServer else {
            message = "Couldn't find the scrcpy-server file that comes with scrcpy. Try reinstalling scrcpy."
            return
        }
        let options = MirrorSession.Options(
            maxSize: defaults.integer(forKey: Pref.maxSize),
            turnScreenOff: defaults.bool(forKey: Pref.turnScreenOff),
            stayAwake: defaults.bool(forKey: Pref.stayAwake))
        let session = MirrorSession(device: device, adb: adb, serverPath: server.path,
                                    serverVersion: server.version, options: options)
        let serial = device.serial
        session.onEnd = { [weak self] error in
            guard let self, self.inAppSessions[serial] === session else { return }
            self.inAppSessions[serial] = nil
            self.mirroring.remove(serial)
            if let error { self.message = error }
            if self.mirroring.isEmpty || error != nil { self.mainWindow?.makeKeyAndOrderFront(nil) }
        }
        inAppSessions[serial] = session
        mirroring.insert(serial)
        message = nil
        session.start()
        openWindow?(id: "mirror", value: serial)
        NSApp.activate()
        if defaults.bool(forKey: Pref.hideLauncher) { mainWindow?.orderOut(nil) }
    }

    func stopSession(serial: String) {
        inAppSessions[serial]?.stop()
    }

    private func mirrorInScrcpyWindow(_ device: AndroidDevice) {
        guard let scrcpy = scrcpyPath, sessions[device.serial] == nil else { return }

        var args = ["-s", device.serial, "--window-title", device.displayName]
        if defaults.bool(forKey: Pref.alwaysOnTop) { args.append("--always-on-top") }
        if defaults.bool(forKey: Pref.borderless) { args.append("--window-borderless") }
        if defaults.bool(forKey: Pref.turnScreenOff) { args.append("--turn-screen-off") }
        if defaults.bool(forKey: Pref.stayAwake) && !device.isWireless { args.append("--stay-awake") }
        if !defaults.bool(forKey: Pref.audio) { args.append("--no-audio") }
        let maxSize = defaults.integer(forKey: Pref.maxSize)
        if maxSize > 0 { args += ["--max-size", String(maxSize)] }

        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("scrcpy-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try? FileHandle(forWritingTo: logURL)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: scrcpy)
        process.arguments = args
        process.environment = Tools.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logHandle ?? FileHandle.nullDevice
        process.standardError = logHandle ?? FileHandle.nullDevice

        let serial = device.serial
        let started = Date()
        process.terminationHandler = { [weak self] p in
            try? logHandle?.close()
            let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            try? FileManager.default.removeItem(at: logURL)
            let failed = p.terminationStatus != 0 && Date().timeIntervalSince(started) < 10
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sessions[serial] = nil
                self.mirroring.remove(serial)
                if failed {
                    let errorLine = log.split(separator: "\n").last(where: { $0.contains("ERROR") })
                    self.message = "Mirroring stopped: " + (errorLine.map(String.init) ?? "scrcpy exited with status \(p.terminationStatus).")
                }
                if self.mirroring.isEmpty { self.mainWindow?.makeKeyAndOrderFront(nil) }
            }
        }

        do {
            try process.run()
            sessions[serial] = process
            mirroring.insert(serial)
            message = nil
            if defaults.bool(forKey: Pref.hideLauncher) {
                mainWindow?.orderOut(nil)
            }
        } catch {
            message = "Couldn't start scrcpy: \(error.localizedDescription)"
        }
    }

    func stop(_ device: AndroidDevice) {
        sessions[device.serial]?.terminate()
        inAppSessions[device.serial]?.stop()
    }

    func stopAll() {
        sessions.values.forEach { $0.terminate() }
        inAppSessions.values.forEach { $0.stop() }
    }

    /// Switches a USB-connected phone to wireless debugging, then connects to it over Wi-Fi.
    func switchToWireless(_ device: AndroidDevice) async {
        guard let adb = adbPath, !device.isWireless else { return }
        busy.insert(device.serial)
        defer { busy.remove(device.serial) }

        let ipResult = await Tools.run(adb, ["-s", device.serial, "shell", "ip", "-f", "inet", "addr", "show", "wlan0"])
        guard let ip = Self.firstIPv4(in: ipResult.output) else {
            message = "Couldn't find the phone's Wi-Fi address. Make sure it's on the same Wi-Fi network as this Mac."
            return
        }
        _ = await Tools.run(adb, ["-s", device.serial, "tcpip", "5555"])
        try? await Task.sleep(for: .seconds(2))
        await connect(address: "\(ip):5555")
    }

    /// Pairs with a phone (Android 11+ wireless debugging). The pairing address and code come from
    /// the phone's "Pair device with pairing code" dialog; its port differs from the connect port.
    /// Returns true on success. Afterwards tries to find and connect to the phone automatically.
    @discardableResult
    func pair(address rawAddress: String, code rawCode: String) async -> Bool {
        guard let adb = adbPath else { return false }
        let address = rawAddress.trimmingCharacters(in: .whitespaces)
        let code = rawCode.filter(\.isNumber)
        guard !address.isEmpty, !code.isEmpty else { return false }
        busy.insert(address)
        defer { busy.remove(address) }

        var output = await runAdbOnLocalNetwork(adb, ["pair", address, code])
        if output.contains("No route") { output = await runAdbOnLocalNetwork(adb, ["pair", address, code], restartServer: true) }
        guard output.lowercased().contains("successfully paired") else {
            if output.contains("protocol fault") || output.lowercased().contains("wrong password") {
                message = "The phone didn't accept the pairing. Use the IP address, port and code from the phone's \"Pair device with pairing code\" dialog, with the dialog still open. The code changes every time it opens."
            } else if output.contains("No route") {
                message = Self.localNetworkHelp
            } else if output.contains("Connection refused") || output.contains("timed out") {
                message = "Couldn't reach \(address). Check the pairing dialog is still open on the phone and both devices are on the same Wi-Fi."
            } else {
                message = "Pairing failed: \(output)"
            }
            return false
        }

        message = nil
        // The phone advertises its connect address over mDNS once paired; use it if the network allows.
        try? await Task.sleep(for: .seconds(2))
        let host = address.split(separator: ":").first.map(String.init) ?? address
        let services = await Tools.run(adb, ["mdns", "services"])
        if let connectAddress = Self.connectAddress(in: services.output, host: host) {
            await connect(address: connectAddress)
        } else {
            await poll()
        }
        return true
    }

    /// Connects to a phone over Wi-Fi at the address shown on its Wireless debugging screen.
    func connect(address rawAddress: String) async {
        guard let adb = adbPath else { return }
        let address = rawAddress.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty else { return }
        busy.insert(address)
        defer { busy.remove(address) }

        var output = await runAdbOnLocalNetwork(adb, ["connect", address])
        if output.contains("No route") { output = await runAdbOnLocalNetwork(adb, ["connect", address], restartServer: true) }
        if output.contains("connected to") {
            var saved = defaults.stringArray(forKey: Pref.savedAddresses) ?? []
            if !saved.contains(address) { saved.insert(address, at: 0) }
            defaults.set(Array(saved.prefix(5)), forKey: Pref.savedAddresses)
            message = nil
        } else if output.contains("No route") {
            message = Self.localNetworkHelp
        } else if output.contains("Connection refused") {
            message = "Couldn't reach \(address). Use the IP address and port on the phone's main Wireless debugging screen (not the pairing dialog), and check Wireless debugging is still on."
        } else if output.lowercased().contains("authenticate") {
            message = "The phone isn't paired with this Mac yet. Pair it first with a code."
        } else {
            message = "Couldn't connect to \(address): \(output)"
        }
        await poll()
    }

    static let localNetworkHelp = "macOS is blocking this app from your local network. Open System Settings › Privacy & Security › Local Network, turn on Android Mirroring, then try again."

    /// Runs an adb command that needs the local network. With `restartServer`, first restarts
    /// the adb server from this app: a server started before Local Network access was granted
    /// (or by another app) stays blocked and fails with "No route to host".
    private func runAdbOnLocalNetwork(_ adb: String, _ args: [String], restartServer: Bool = false) async -> String {
        if restartServer {
            _ = await Tools.run(adb, ["kill-server"], timeout: 10)
            _ = await Tools.run(adb, ["start-server"], timeout: 15)
        }
        let result = await Tools.run(adb, args, timeout: 30)
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Finds the `_adb-tls-connect` address for a host in `adb mdns services` output.
    static func connectAddress(in output: String, host: String) -> String? {
        for line in output.split(separator: "\n") where line.contains("_adb-tls-connect") {
            guard let range = line.range(of: #"\d{1,3}(\.\d{1,3}){3}:\d+"#, options: .regularExpression) else { continue }
            let candidate = String(line[range])
            if candidate.hasPrefix(host + ":") { return candidate }
        }
        return nil
    }

    func disconnect(_ device: AndroidDevice) async {
        guard let adb = adbPath, device.isWireless else { return }
        stop(device)
        _ = await Tools.run(adb, ["disconnect", device.serial])
        await poll()
    }

    func forget(address: String) {
        let saved = (defaults.stringArray(forKey: Pref.savedAddresses) ?? []).filter { $0 != address }
        defaults.set(saved, forKey: Pref.savedAddresses)
        objectWillChange.send()
    }

    var savedAddresses: [String] { defaults.stringArray(forKey: Pref.savedAddresses) ?? [] }

    private func reconnectSavedAddresses() async {
        guard let adb = adbPath else { return }
        for address in savedAddresses {
            _ = await Tools.run(adb, ["connect", address], timeout: 4)
        }
    }

    static func firstIPv4(in text: String) -> String? {
        guard let range = text.range(of: #"inet (\d{1,3}(\.\d{1,3}){3})"#, options: .regularExpression) else { return nil }
        return String(text[range].dropFirst("inet ".count))
    }
}
