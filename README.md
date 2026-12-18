<p align="center">
  <img src="docs/images/banner.png" alt="Android Mirroring: your Android phone, in a window on your Mac" width="100%">
</p>

<p align="center">
  <a href="https://github.com/KhubaibKhan4/android-mirroring/releases/latest"><img src="https://img.shields.io/github/v/release/KhubaibKhan4/android-mirroring?color=3ddc84&label=download" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-111?logo=apple" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-universal-111" alt="Universal app">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-111" alt="MIT license"></a>
</p>

**Android Mirroring** is a small native Mac app that shows your Android phone in a window on your Mac, like iPhone Mirroring does for iPhones. Click to tap, drag to swipe, scroll with your trackpad and type with your keyboard. It works over a USB cable or Wi-Fi, and it lives in your menu bar.

<p align="center">
  <a href="https://github.com/KhubaibKhan4/android-mirroring/releases/download/v1.0.0/android-mirroring-promo.mp4"><img src="docs/images/video-poster.jpg" alt="Watch the 30-second tour of Android Mirroring, with sound" width="100%"></a>
</p>

<p align="center">
  <img src="docs/images/features.png" alt="Plug in or go wireless. Use it like a phone. Always one click away." width="100%">
</p>

## Download

1. Download **`Android-Mirroring.zip`** from the [latest release](https://github.com/KhubaibKhan4/android-mirroring/releases/latest).
2. Unzip it and move **Android Mirroring** to your **Applications** folder.
3. The first time, **right-click the app and choose Open**, then click **Open** again. The app isn't notarized by Apple, so a normal double-click is blocked on first launch. If macOS still refuses, run:
   ```bash
   xattr -dr com.apple.quarantine "/Applications/Android Mirroring.app"
   ```

Requires macOS 15 or later. Runs natively on Apple Silicon and Intel Macs.

## One-time setup

Android Mirroring uses two free tools: [scrcpy](https://github.com/Genymobile/scrcpy) (its on-phone streaming service) and `adb` (Android's debugging tool). If they're missing, the app offers an **Install with Homebrew** button, or you can run:

```bash
brew install scrcpy
```

```bash
brew install --cask android-platform-tools
```

If you already have Android Studio, the app finds its copy of `adb` on its own.

## Connect your phone

**With a USB cable**

1. On your phone, open **Settings › About phone** and tap **Build number** seven times to turn on Developer options.
2. In **Settings › Developer options**, turn on **USB debugging**.
3. Plug the phone into your Mac and tap **Allow** on the phone.
4. Click **Start Mirroring**.

To go wireless afterwards, choose **… › Switch to Wi-Fi** on the phone's card and unplug the cable.

**Over Wi-Fi (Android 11 or later)**

1. On your phone, open **Developer options › Wireless debugging** and turn it on.
2. In the app, click **Connect over Wi-Fi…**
3. **Pair (first time only):** on the phone, tap **Pair device with pairing code**. Enter the IP address & port and the code from that dialog, and click **Pair**.
4. **Connect:** enter the IP address & port shown on the main **Wireless debugging** screen (it's a different port from the pairing one), and click **Connect**.

When macOS asks whether Android Mirroring may find devices on your local network, click **Allow**. If you missed it, turn it on in **System Settings › Privacy & Security › Local Network**.

## Using it

| On your Mac | On your phone |
| --- | --- |
| Click | Tap |
| Click and drag | Swipe |
| Trackpad or mouse wheel | Scroll |
| Type | Type into the focused field |
| <kbd>⌘</kbd> <kbd>V</kbd> | Paste your Mac's clipboard |
| <kbd>Esc</kbd> or right-click | Back |
| Middle-click | Home |
| Arrow keys, <kbd>Return</kbd>, <kbd>Delete</kbd>, <kbd>Tab</kbd> | The same keys |

The bar at the top of the window has **Back**, **Home** and **Recent apps** buttons. Its **…** menu can rotate the phone, turn its screen off or on, and stop mirroring.

**Settings** (<kbd>⌘</kbd> <kbd>,</kbd>) let you start mirroring as soon as a phone connects, pick the video resolution, turn the phone's screen off while mirroring, and keep it awake while plugged in.

**Phone audio:** the in-app window shows video only. To hear your phone on your Mac, turn on **Settings › Use scrcpy's separate window instead**. The phone then opens in scrcpy's own window, with audio.

## Troubleshooting

- **The phone shows "Offline" or Wi-Fi says "No route to host":** macOS is blocking the app from your local network. Turn on Android Mirroring in **System Settings › Privacy & Security › Local Network**.
- **The screen shows but clicks do nothing, and an orange note appears:** the phone is blocking control from the computer. On **Xiaomi, Redmi and POCO** phones, also turn on **Developer options › USB debugging (Security settings)**, then restart the phone.
- **Pairing fails:** the pairing code changes every time the dialog opens. Keep the dialog open while you pair, and use the port shown in the dialog, not the one on the main screen.
- **Wi-Fi is laggy:** some office and campus networks are slow between devices. A USB cable is always the most reliable option.

## Build from source

You need Xcode (or its command line tools) on macOS 15 or later.

```bash
git clone https://github.com/KhubaibKhan4/android-mirroring.git
```

```bash
cd android-mirroring && ./build.sh
```

The app is built to `build/Android Mirroring.app`. It's an ordinary Swift package, so you can also open `Package.swift` in Xcode.

The promo video is made from [`docs/video-src/promo.html`](docs/video-src/promo.html): run `node docs/video-src/render.mjs out.mp4` (needs Google Chrome and ffmpeg).

### How it works

The app pushes the `scrcpy-server` that comes with your installed scrcpy to the phone and starts it through `adb`. It then talks to that server directly, over a socket tunnelled by `adb forward`:

- **Video:** the phone streams H.264, which the app decodes with macOS's built-in hardware decoder (`AVSampleBufferDisplayLayer`).
- **Input:** clicks, drags, scrolls and key presses are sent back as scrcpy control messages.

| File | What it does |
| --- | --- |
| [`MirrorSession.swift`](Sources/AndroidMirroring/MirrorSession.swift) | Starts the server, reads the video stream, sends input |
| [`MirrorView.swift`](Sources/AndroidMirroring/MirrorView.swift) | The phone window, mouse and keyboard handling |
| [`AppModel.swift`](Sources/AndroidMirroring/AppModel.swift) | Finds phones, pairs and connects over Wi-Fi |
| [`Views.swift`](Sources/AndroidMirroring/Views.swift) | Main window, Wi-Fi sheet, settings, menu bar |

## Credits

Built on [scrcpy](https://github.com/Genymobile/scrcpy) by Genymobile and contributors (Apache License 2.0). Android Mirroring doesn't include scrcpy; it uses the copy you install.

Android Mirroring is an independent project. It isn't affiliated with, endorsed by or sponsored by Google or Apple. Android is a trademark of Google LLC. iPhone and Mac are trademarks of Apple Inc.

## License

[MIT](LICENSE)
