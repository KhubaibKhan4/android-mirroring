import SwiftUI

// MARK: - Main window

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var showingWiFi = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.10, blue: 0.09), Color(red: 0.02, green: 0.03, blue: 0.03)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Header()
                    .padding(.top, 28)
                    .padding(.bottom, 20)

                Group {
                    if !model.toolsReady {
                        SetupView()
                    } else if model.devices.isEmpty {
                        SearchingView()
                    } else {
                        DeviceList()
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)

                if let message = model.message {
                    MessageBanner(text: message) { model.message = nil }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                }

                Footer(showingWiFi: $showingWiFi)
            }
        }
        .frame(width: 400, height: 600)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingWiFi) { WiFiConnectSheet() }
        .onAppear { model.openWindow = openWindow }
    }
}

private struct Header: View {
    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.24, green: 0.86, blue: 0.52), Color(red: 0.05, green: 0.55, blue: 0.36)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 76, height: 76)
                    .shadow(color: .green.opacity(0.35), radius: 18, y: 6)
                Image(systemName: "smartphone")
                    .font(.system(size: 38, weight: .medium))
                    .foregroundStyle(.white)
            }
            Text("Android Mirroring")
                .font(.system(size: 22, weight: .semibold, design: .rounded))
            Text("Use your Android phone from your Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - States

private struct SearchingView: View {
    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking for your phone…").foregroundStyle(.secondary)
            }
            .padding(.top, 6)

            VStack(alignment: .leading, spacing: 12) {
                Step(number: 1, text: "On your phone, open Settings › About phone and tap Build number 7 times.")
                Step(number: 2, text: "In Settings › Developer options, turn on USB debugging.")
                Step(number: 3, text: "Connect the phone with a USB cable and tap Allow on the phone.")
            }
            .padding(16)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 24)

            Text("Already set up for Wi-Fi? Use Connect over Wi-Fi below.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }
}

private struct Step: View {
    let number: Int
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 20, height: 20)
                .background(Circle().fill(.green.opacity(0.25)))
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SetupView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("One-time setup").font(.headline)
                Text("Android Mirroring uses two free tools: scrcpy for the screen and adb to talk to the phone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ToolStatus(name: "scrcpy", found: model.scrcpyPath != nil)
                ToolStatus(name: "adb (Android platform-tools)", found: model.adbPath != nil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if model.brewPath != nil {
                Button {
                    model.installTools()
                } label: {
                    HStack {
                        if model.installing { ProgressView().controlSize(.small) }
                        Text(model.installing ? "Installing…" : "Install with Homebrew")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.large)
                .disabled(model.installing)
            } else {
                Text("Install Homebrew from brew.sh, then run:\nbrew install scrcpy\nbrew install --cask android-platform-tools")
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !model.installLog.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(model.installLog)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(height: 120)
                    .padding(8)
                    .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                    .onChange(of: model.installLog) { proxy.scrollTo("end") }
                }
            }

            Button("Check again") { model.refreshTools() }
                .buttonStyle(.link)
        }
        .padding(.horizontal, 24)
    }
}

private struct ToolStatus: View {
    let name: String
    let found: Bool
    var body: some View {
        Label(name, systemImage: found ? "checkmark.circle.fill" : "circle.dashed")
            .foregroundStyle(found ? .green : .secondary)
            .font(.callout)
    }
}

// MARK: - Devices

private struct DeviceList: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(model.devices) { device in
                    DeviceRow(device: device)
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

private struct DeviceRow: View {
    @EnvironmentObject var model: AppModel
    let device: AndroidDevice

    private var isMirroring: Bool { model.mirroring.contains(device.serial) }
    private var isBusy: Bool { model.busy.contains(device.serial) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "smartphone")
                    .font(.system(size: 26))
                    .foregroundStyle(isMirroring ? .green : .primary)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.displayName).font(.headline)
                    HStack(spacing: 4) {
                        Image(systemName: device.isWireless ? "wifi" : "cable.connector")
                        Text(subtitle)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if isBusy { ProgressView().controlSize(.small) }
                Menu {
                    if !device.isWireless && device.isReady {
                        Button("Switch to Wi-Fi") { Task { await model.switchToWireless(device) } }
                    }
                    if device.isWireless {
                        Button("Disconnect") { Task { await model.disconnect(device) } }
                    }
                    Text(device.serial)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            switch device.state {
            case "device":
                Button {
                    isMirroring ? model.stop(device) : model.mirror(device)
                } label: {
                    Label(isMirroring ? "Stop Mirroring" : "Start Mirroring",
                          systemImage: isMirroring ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(isMirroring ? .red : .green)
                .controlSize(.large)
            case "unauthorized":
                Text("Unlock your phone and tap Allow on the USB debugging prompt.")
                    .font(.callout)
                    .foregroundStyle(.orange)
            default:
                Text("The phone is \(device.state). Try unplugging and reconnecting it.")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(.white.opacity(isMirroring ? 0.09 : 0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isMirroring ? Color.green.opacity(0.5) : .white.opacity(0.06))
        )
    }

    private var subtitle: String {
        if isMirroring { return "\(device.connectionLabel) · Mirroring" }
        switch device.state {
        case "device": return "\(device.connectionLabel) · Ready"
        case "unauthorized": return "\(device.connectionLabel) · Waiting for permission"
        default: return "\(device.connectionLabel) · \(device.state.capitalized)"
        }
    }
}

// MARK: - Footer, banner

private struct Footer: View {
    @EnvironmentObject var model: AppModel
    @Binding var showingWiFi: Bool

    var body: some View {
        HStack {
            Button {
                showingWiFi = true
            } label: {
                Label("Connect over Wi-Fi…", systemImage: "wifi")
            }
            .disabled(!model.toolsReady)
            Spacer()
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .help("Settings")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.black.opacity(0.25))
    }
}

private struct MessageBanner: View {
    let text: String
    let dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
        }
        .padding(10)
        .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Wi-Fi sheet

struct WiFiConnectSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var pairAddress = ""
    @State private var pairingCode = ""
    @State private var address = ""
    @State private var working = false
    @State private var paired = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect over Wi-Fi").font(.title3.weight(.semibold))
            Text("On the phone, open Settings › Developer options › Wireless debugging and turn it on. Your Mac and phone must be on the same Wi-Fi.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label(paired ? "Paired" : "1. Pair (first time only)",
                          systemImage: paired ? "checkmark.circle.fill" : "number.circle")
                        .font(.headline)
                        .foregroundStyle(paired ? .green : .primary)
                    Text("Tap Pair device with pairing code. Keep that dialog open and copy its IP address & port and its code.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    TextField("Pairing IP address & port, e.g. 192.168.1.20:41235", text: $pairAddress)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        TextField("6-digit code", text: $pairingCode)
                            .textFieldStyle(.roundedBorder)
                        Button("Pair") { run { paired = await model.pair(address: pairAddress, code: pairingCode) } }
                            .disabled(working || pairAddress.isEmpty || pairingCode.filter(\.isNumber).count < 6)
                    }
                }
                .padding(4)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("2. Connect", systemImage: "number.circle").font(.headline)
                    Text("Close the pairing dialog. Use the IP address & port shown on the main Wireless debugging screen. Its port is different from the pairing port.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        TextField("IP address & port, e.g. 192.168.1.20:37099", text: $address)
                            .textFieldStyle(.roundedBorder)
                        Button("Connect") { run { await model.connect(address: address) } }
                            .keyboardShortcut(.defaultAction)
                            .disabled(working || address.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if !model.savedAddresses.isEmpty {
                        Text("Recent").font(.caption).foregroundStyle(.secondary)
                        ForEach(model.savedAddresses, id: \.self) { saved in
                            HStack {
                                Button(saved) { address = saved }.buttonStyle(.link)
                                Spacer()
                                Button { model.forget(address: saved) } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless)
                                    .help("Forget")
                            }
                        }
                    }
                }
                .padding(4)
            }

            if let message = model.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { model.message = nil }
        .onChange(of: model.devices) {
            // Close once a Wi-Fi phone shows up ready.
            if working == false, model.devices.contains(where: { $0.isWireless && $0.isReady }), paired || !address.isEmpty {
                dismiss()
            }
        }
    }

    private func run(_ action: @escaping () async -> Void) {
        working = true
        model.message = nil
        Task {
            await action()
            working = false
            if model.devices.contains(where: { $0.isWireless && $0.isReady }) && model.message == nil { dismiss() }
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @AppStorage(Pref.autoMirror) private var autoMirror = false
    @AppStorage(Pref.hideLauncher) private var hideLauncher = true
    @AppStorage(Pref.useScrcpyWindow) private var useScrcpyWindow = false
    @AppStorage(Pref.alwaysOnTop) private var alwaysOnTop = false
    @AppStorage(Pref.borderless) private var borderless = false
    @AppStorage(Pref.turnScreenOff) private var turnScreenOff = false
    @AppStorage(Pref.stayAwake) private var stayAwake = true
    @AppStorage(Pref.audio) private var audio = true
    @AppStorage(Pref.maxSize) private var maxSize = 1600

    var body: some View {
        Form {
            Section("Connecting") {
                Toggle("Start mirroring when a phone connects", isOn: $autoMirror)
                Toggle("Hide this window while mirroring", isOn: $hideLauncher)
            }
            Section("Mirror window") {
                Picker("Resolution", selection: $maxSize) {
                    Text("Phone's full resolution").tag(0)
                    Text("High (1920)").tag(1920)
                    Text("Balanced (1600)").tag(1600)
                    Text("Fast (1024)").tag(1024)
                }
            }
            Section("Phone") {
                Toggle("Turn phone screen off while mirroring", isOn: $turnScreenOff)
                Toggle("Keep phone awake while plugged in", isOn: $stayAwake)
            }
            Section {
                Toggle("Use scrcpy's separate window instead", isOn: $useScrcpyWindow)
                if useScrcpyWindow {
                    Toggle("Play phone audio on this Mac", isOn: $audio)
                    Toggle("Keep on top of other windows", isOn: $alwaysOnTop)
                    Toggle("Borderless window", isOn: $borderless)
                }
            } header: {
                Text("scrcpy window")
            } footer: {
                Text("Shows the phone in scrcpy's own window rather than in this app. It can also play the phone's audio.")
            }
            Text("Changes apply the next time you start mirroring.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize()
    }
}

// MARK: - Menu bar

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        menuItems.onAppear { model.openWindow = openWindow }
    }

    @ViewBuilder private var menuItems: some View {
        if !model.toolsReady {
            Text("Setup needed")
        } else if model.devices.isEmpty {
            Text("No phone connected")
        } else {
            ForEach(model.devices) { device in
                if device.isReady {
                    if model.mirroring.contains(device.serial) {
                        Button("Stop Mirroring \(device.displayName)") { model.stop(device) }
                    } else {
                        Button("Mirror \(device.displayName) (\(device.connectionLabel))") { model.mirror(device) }
                    }
                } else {
                    Text("\(device.displayName): \(device.state)")
                }
            }
        }
        Divider()
        Button("Open Android Mirroring") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
        Divider()
        Button("Quit") {
            model.stopAll()
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
