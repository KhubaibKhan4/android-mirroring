import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }

    /// Keep running in the menu bar when the window is closed, like iPhone Mirroring.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct AndroidMirroringApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Android Mirroring", id: "main") {
            ContentView()
                .environmentObject(model)
                .onAppear {
                    let model = model
                    appDelegate.onTerminate = { MainActor.assumeIsolated { model.stopAll() } }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        WindowGroup("Phone", id: "mirror", for: String.self) { $serial in
            MirrorWindow(serial: serial)
                .environmentObject(model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 380, height: 820)
        .restorationBehavior(.disabled)

        MenuBarExtra("Android Mirroring", systemImage: "smartphone") {
            MenuBarContent()
                .environmentObject(model)
        }

        Settings {
            SettingsView()
        }
    }
}
