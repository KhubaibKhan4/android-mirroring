import AppKit
import AVFoundation
import SwiftUI

/// Android key codes used by the window's buttons and the keyboard.
enum AndroidKey {
    static let home: Int32 = 3
    static let back: Int32 = 4
    static let recents: Int32 = 187
    static let enter: Int32 = 66
    static let delete: Int32 = 67
    static let forwardDelete: Int32 = 112
    static let tab: Int32 = 61
    static let up: Int32 = 19, down: Int32 = 20, left: Int32 = 21, right: Int32 = 22
    static let moveHome: Int32 = 122, moveEnd: Int32 = 123
    static let pageUp: Int32 = 92, pageDown: Int32 = 93

    static let metaShift: Int32 = 0x1 | 0x40   // META_SHIFT_ON | META_SHIFT_LEFT_ON

    /// macOS virtual key codes → Android key codes, for keys that don't produce text.
    static let fromMac: [UInt16: Int32] = [
        36: enter, 76: enter, 51: delete, 117: forwardDelete, 48: tab, 53: back,
        123: left, 124: right, 125: down, 126: up,
        115: moveHome, 119: moveEnd, 116: pageUp, 121: pageDown,
    ]
}

// MARK: - Window content

struct MirrorWindow: View {
    let serial: String?
    @EnvironmentObject var model: AppModel
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if let serial, let session = model.inAppSessions[serial] {
                MirrorScreen(session: session) { model.stopSession(serial: serial) }
            } else {
                Color.black
            }
        }
        .onChange(of: serial.flatMap { model.inAppSessions[$0] } == nil, initial: true) { _, gone in
            if gone { dismissWindow() }
        }
    }
}

private struct MirrorScreen: View {
    @ObservedObject var session: MirrorSession
    let close: () -> Void
    @State private var hovering = false

    private static let barHeight: CGFloat = 32

    var body: some View {
        VStack(spacing: 0) {
            // A slim bar to hold the window's buttons and drag it, like iPhone Mirroring's.
            HStack(spacing: 14) {
                Spacer().frame(width: 62)
                Text(session.device.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                Spacer()
                BarButton(symbol: "arrow.uturn.backward", help: "Back (Esc or right-click)") { session.press(keycode: AndroidKey.back) }
                BarButton(symbol: "circle", help: "Home") { session.press(keycode: AndroidKey.home) }
                BarButton(symbol: "square.on.square", help: "Recent apps") { session.press(keycode: AndroidKey.recents) }
                Menu {
                    Button("Rotate Screen") { session.rotate() }
                    Button("Turn Phone Screen Off") { session.setScreenPower(on: false) }
                    Button("Turn Phone Screen On") { session.setScreenPower(on: true) }
                    Divider()
                    Button("Stop Mirroring", action: close)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .foregroundStyle(.white.opacity(0.85))
            }
            .padding(.trailing, 12)
            .frame(height: Self.barHeight)
            .background(Color(white: 0.08))

            ZStack {
                PhoneSurface(session: session)

                if session.state == .starting {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.regular)
                        Text("Connecting to \(session.device.displayName)…")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }

                if session.inputBlocked {
                    VStack {
                        Spacer()
                        Text("The phone is blocking mouse and keyboard control. On Xiaomi phones, turn on Developer options › USB debugging (Security settings), then restart the phone.")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.orange.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                            .padding(10)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .background(Color.black)
        .ignoresSafeArea()
        .frame(minWidth: 220, minHeight: 300)
        .background(WindowSizer(videoSize: session.videoSize, barHeight: Self.barHeight))
    }
}

private struct BarButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Sizes the window to the phone's screen when the stream starts or the phone rotates,
/// and keeps that shape while the user resizes it.
private struct WindowSizer: NSViewRepresentable {
    let videoSize: CGSize
    let barHeight: CGFloat

    final class Coordinator { var lastShape: CGSize = .zero }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        guard videoSize.width > 0, videoSize.height > 0 else { return }
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            guard let window = view.window, coordinator.lastShape != videoSize else { return }
            coordinator.lastShape = videoSize
            let visible = (window.screen ?? NSScreen.main)?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
            let aspect = videoSize.width / videoSize.height
            var height = min(visible.height * 0.85, aspect < 1 ? 820 : 520)
            var width = height * aspect
            if width > visible.width * 0.9 {
                width = visible.width * 0.9
                height = width / aspect
            }
            window.isMovableByWindowBackground = false
            window.titlebarAppearsTransparent = true
            window.contentMinSize = CGSize(width: 200, height: 200 / aspect + barHeight)
            window.setContentSize(CGSize(width: width.rounded(), height: (height + barHeight).rounded()))
            window.contentAspectRatio = CGSize(width: width.rounded(), height: (height + barHeight).rounded())
        }
    }
}

// MARK: - The phone's screen

private struct PhoneSurface: NSViewRepresentable {
    let session: MirrorSession

    func makeNSView(context: Context) -> PhoneNSView { PhoneNSView(session: session) }
    func updateNSView(_ view: PhoneNSView, context: Context) {}
}

/// Shows the video layer and turns mouse, trackpad and keyboard events into touches and keys.
final class PhoneNSView: NSView {
    private let session: MirrorSession
    private var scrollRemainder = (h: 0.0, v: 0.0)

    init(session: MirrorSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = CGColor.black
        layer?.addSublayer(session.displayLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        session.displayLayer.frame = bounds
        CATransaction.commit()
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    /// Maps a point in this view to the phone's screen, or nil outside the picture.
    private func phonePoint(_ event: NSEvent, clamp: Bool) -> (x: Int, y: Int)? {
        let (w, h) = session.screenSize
        guard w > 0, h > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let picture = AVMakeRect(aspectRatio: CGSize(width: w, height: h), insideRect: bounds)
        guard clamp || picture.contains(p) else { return nil }
        let fx = min(max((p.x - picture.minX) / picture.width, 0), 1)
        let fy = min(max((picture.maxY - p.y) / picture.height, 0), 1)   // AppKit's y goes up
        return (min(Int(fx * CGFloat(w)), w - 1), min(Int(fy * CGFloat(h)), h - 1))
    }

    private var touching = false

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let p = phonePoint(event, clamp: false) else { return }
        touching = true
        session.touch(.down, x: p.x, y: p.y)
    }

    override func mouseDragged(with event: NSEvent) {
        guard touching, let p = phonePoint(event, clamp: true) else { return }
        session.touch(.move, x: p.x, y: p.y)
    }

    override func mouseUp(with event: NSEvent) {
        guard touching, let p = phonePoint(event, clamp: true) else { return }
        touching = false
        session.touch(.up, x: p.x, y: p.y)
    }

    override func rightMouseDown(with event: NSEvent) { session.backOrScreenOn() }
    override func otherMouseDown(with event: NSEvent) { session.press(keycode: AndroidKey.home) }

    override func scrollWheel(with event: NSEvent) {
        guard let p = phonePoint(event, clamp: true) else { return }
        // Trackpads report points; a mouse wheel reports notches. Android wants notches.
        let scale = event.hasPreciseScrollingDeltas ? 1.0 / 20.0 : 1.0
        scrollRemainder.h += -event.scrollingDeltaX * scale
        scrollRemainder.v += event.scrollingDeltaY * scale
        guard abs(scrollRemainder.h) >= 0.05 || abs(scrollRemainder.v) >= 0.05 else { return }
        session.scroll(x: p.x, y: p.y, horizontal: scrollRemainder.h, vertical: scrollRemainder.v)
        scrollRemainder = (0, 0)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods == .command, event.charactersIgnoringModifiers == "v" {
            if let text = NSPasteboard.general.string(forType: .string) { session.paste(text) }
            return
        }
        if mods.contains(.command) || mods.contains(.control) {
            super.keyDown(with: event)
            return
        }
        if let keycode = AndroidKey.fromMac[event.keyCode] {
            session.press(keycode: keycode, metaState: mods.contains(.shift) ? AndroidKey.metaShift : 0)
            return
        }
        if let text = event.characters, !text.isEmpty,
           text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
            session.type(text)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Cmd-V pastes into the phone instead of going to the Edit menu.
        if window?.firstResponder === self,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
           event.charactersIgnoringModifiers == "v" {
            keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
