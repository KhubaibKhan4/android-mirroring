import AVFoundation
import CoreMedia
import Foundation

/// Streams a phone's screen into this app and sends touch and keyboard input back.
///
/// It runs the scrcpy-server that ships with the installed scrcpy on the phone, then speaks
/// the scrcpy protocol directly: one TCP socket (through `adb forward`) carries H.264 video,
/// a second carries control messages. Video is decoded by AVSampleBufferDisplayLayer.
final class MirrorSession: ObservableObject, @unchecked Sendable {
    enum State: Equatable { case starting, running, ended }

    struct Options {
        var maxSize = 1600
        var turnScreenOff = false
        var stayAwake = true
    }

    @Published private(set) var state: State = .starting
    @Published private(set) var videoSize: CGSize = .zero
    @Published private(set) var inputBlocked = false

    let device: AndroidDevice
    let displayLayer = AVSampleBufferDisplayLayer()
    /// Called once, on the main thread, when the session ends. The string explains a failure.
    var onEnd: ((String?) -> Void)?

    private let adb: String
    private let serverPath: String
    private let serverVersion: String
    private let options: Options

    private let lock = NSLock()
    private var stopped = false
    private var screenWidth = 0
    private var screenHeight = 0
    private var port = 0
    private var serverProcess: Process?
    private var serverLog = ""
    private var video: TCPSocket?
    private var control: TCPSocket?
    private let controlQueue = DispatchQueue(label: "androidmirroring.control")
    private lazy var decoder = H264Decoder(renderer: displayLayer.sampleBufferRenderer)

    init(device: AndroidDevice, adb: String, serverPath: String, serverVersion: String, options: Options) {
        self.device = device
        self.adb = adb
        self.serverPath = serverPath
        self.serverVersion = serverVersion
        self.options = options
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = CGColor.black
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "androidmirroring.video"
        thread.start()
    }

    func stop() { finish(nil) }

    // MARK: - Connection

    private func run() {
        let serial = device.serial

        let push = Tools.runSync(adb, ["-s", serial, "push", serverPath, "/data/local/tmp/scrcpy-server.jar"], timeout: 60)
        guard push.status == 0 else {
            finish("Couldn't copy the mirroring service to the phone. \(lastLine(push.output))")
            return
        }

        let scid = UInt32.random(in: 1...0x7fff_ffff)
        let socketName = String(format: "scrcpy_%08x", scid)
        // tcp:0 lets adb pick a free local port and print it.
        let forward = Tools.runSync(adb, ["-s", serial, "forward", "tcp:0", "localabstract:\(socketName)"])
        guard let localPort = Int(forward.output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            finish("Couldn't open a connection to the phone. \(lastLine(forward.output))")
            return
        }
        lock.withLock { port = localPort }

        var params = [
            "scid=\(String(format: "%08x", scid))",
            "log_level=info",
            "audio=false",
            "tunnel_forward=true",
            "max_fps=60",
        ]
        if options.maxSize > 0 { params.append("max_size=\(options.maxSize)") }
        if device.isWireless { params.append("video_bit_rate=4000000") }
        if options.stayAwake && !device.isWireless { params.append("stay_awake=true") }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: adb)
        process.arguments = ["-s", serial, "shell",
                             "CLASSPATH=/data/local/tmp/scrcpy-server.jar", "app_process", "/",
                             "com.genymobile.scrcpy.Server", serverVersion] + params
        process.environment = Tools.environment
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            self?.serverOutput(String(decoding: data, as: UTF8.self))
        }
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            let log = self.lock.withLock { self.serverLog }
            let error = log.split(separator: "\n").last(where: { $0.contains("ERROR") || $0.contains("Exception") })
            self.finish(error.map { "The phone stopped mirroring: \($0)" } ?? "The phone stopped mirroring.")
        }
        do {
            try process.run()
        } catch {
            finish("Couldn't start mirroring: \(error.localizedDescription)")
            return
        }
        lock.withLock { serverProcess = process }

        // The server needs a moment to start; adb accepts the TCP connection right away
        // but closes it until the server listens, so retry until the dummy byte arrives.
        var videoSocket: TCPSocket?
        for _ in 0..<100 {
            if isStopped { return }
            if let socket = TCPSocket(port: UInt16(localPort)) {
                if socket.read(1) != nil { videoSocket = socket; break }
                socket.close()
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard let videoSocket, let controlSocket = TCPSocket(port: UInt16(localPort)) else {
            finish("The phone didn't start mirroring. Make sure it's unlocked and try again.")
            return
        }
        lock.withLock {
            video = videoSocket
            control = controlSocket
        }
        if isStopped { return }

        guard videoSocket.read(64) != nil,               // device name
              let codec = videoSocket.read(4) else {
            finish("The phone closed the connection.")
            return
        }
        guard codec == Data("h264".utf8) else {
            finish("The phone sent video this app can't play.")
            return
        }

        // Drain messages the phone sends on the control socket (clipboard updates).
        Thread { while controlSocket.readSome() { } }.start()

        streamVideo(from: videoSocket)
    }

    private func streamVideo(from socket: TCPSocket) {
        var firstFrame = true
        while !isStopped {
            guard let header = socket.read(12) else { break }
            if header[0] & 0x80 != 0 {
                // Session packet: the screen size, sent at start and on rotation.
                let width = Int(header.be32(at: 4)), height = Int(header.be32(at: 8))
                lock.withLock { screenWidth = width; screenHeight = height }
                DispatchQueue.main.async { self.videoSize = CGSize(width: width, height: height) }
                continue
            }
            let flags = header.be64(at: 0)
            let length = Int(header.be32(at: 8))
            guard length > 0, length < 64 << 20, let payload = socket.read(length) else { break }
            let rendered = decoder.decode(payload, isConfig: flags & (1 << 62) != 0)
            if rendered && firstFrame {
                firstFrame = false
                DispatchQueue.main.async { self.state = .running }
                if options.turnScreenOff { send(Data([10, 0])) }   // SET_DISPLAY_POWER off
            }
            if decoder.needsReset {
                decoder.needsReset = false
                send(Data([17]))                                    // RESET_VIDEO: ask for a keyframe
            }
        }
        finish(isStopped ? nil : "The connection to the phone was lost.")
    }

    private func serverOutput(_ text: String) {
        lock.withLock {
            serverLog += text
            if serverLog.count > 20_000 { serverLog = String(serverLog.suffix(10_000)) }
        }
        if text.contains("INJECT_EVENTS") {
            DispatchQueue.main.async { self.inputBlocked = true }
        }
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func finish(_ error: String?) {
        let resources: (Process?, TCPSocket?, TCPSocket?, Int)? = lock.withLock {
            if stopped { return nil }
            stopped = true
            return (serverProcess, video, control, port)
        }
        guard let (process, videoSocket, controlSocket, localPort) = resources else { return }
        videoSocket?.close()
        controlSocket?.close()
        process?.terminationHandler = nil
        if process?.isRunning == true { process?.terminate() }
        let adb = adb, serial = device.serial
        if localPort > 0 {
            DispatchQueue.global().async { _ = Tools.runSync(adb, ["-s", serial, "forward", "--remove", "tcp:\(localPort)"]) }
        }
        DispatchQueue.main.async {
            self.state = .ended
            self.displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
            self.onEnd?(error)
            self.onEnd = nil
        }
    }

    private func lastLine(_ text: String) -> String {
        text.split(separator: "\n").last.map(String.init) ?? ""
    }

    // MARK: - Input

    /// Screen size the phone is currently streaming; input coordinates are in this space.
    var screenSize: (width: Int, height: Int) { lock.withLock { (screenWidth, screenHeight) } }

    enum TouchAction: UInt8 { case down = 0, up = 1, move = 2 }

    func touch(_ action: TouchAction, x: Int, y: Int) {
        let (w, h) = screenSize
        guard w > 0 else { return }
        var msg = Data([2, action.rawValue])
        msg.appendBE(UInt64.max - 1)                      // generic finger, so apps see a touch
        msg.appendBE(UInt32(bitPattern: Int32(x)))
        msg.appendBE(UInt32(bitPattern: Int32(y)))
        msg.appendBE(UInt16(w))
        msg.appendBE(UInt16(h))
        msg.appendBE(UInt16(action == .up ? 0 : 0xffff))  // pressure
        msg.appendBE(UInt32(0))                           // action button
        msg.appendBE(UInt32(0))                           // buttons
        send(msg)
    }

    /// Scroll amounts are in wheel notches; positive vertical scrolls up.
    func scroll(x: Int, y: Int, horizontal: Double, vertical: Double) {
        let (w, h) = screenSize
        guard w > 0 else { return }
        func fixed(_ value: Double) -> UInt16 {
            let norm = max(-1, min(1, value / 16))
            return UInt16(bitPattern: Int16(clamping: Int(norm * 32768)))
        }
        var msg = Data([3])
        msg.appendBE(UInt32(bitPattern: Int32(x)))
        msg.appendBE(UInt32(bitPattern: Int32(y)))
        msg.appendBE(UInt16(w))
        msg.appendBE(UInt16(h))
        msg.appendBE(fixed(horizontal))
        msg.appendBE(fixed(vertical))
        msg.appendBE(UInt32(0))
        send(msg)
    }

    /// Presses and releases an Android key (KEYCODE_* value).
    func press(keycode: Int32, metaState: Int32 = 0) {
        for action: UInt8 in [0, 1] {
            var msg = Data([0, action])
            msg.appendBE(UInt32(bitPattern: keycode))
            msg.appendBE(UInt32(0))
            msg.appendBE(UInt32(bitPattern: metaState))
            send(msg)
        }
    }

    func type(_ text: String) {
        // At most 300 bytes per message, split on a character boundary.
        var chunk = ""
        func flush() {
            guard !chunk.isEmpty else { return }
            let bytes = Data(chunk.utf8)
            var msg = Data([1])
            msg.appendBE(UInt32(bytes.count))
            msg.append(bytes)
            send(msg)
            chunk = ""
        }
        for ch in text {
            if chunk.utf8.count + String(ch).utf8.count > 300 { flush() }
            chunk.append(ch)
        }
        flush()
    }

    /// Sets the phone's clipboard and pastes it into the focused field.
    func paste(_ text: String) {
        let bytes = Data(text.utf8.prefix((1 << 18) - 14))
        var msg = Data([9])
        msg.appendBE(UInt64(0))
        msg.append(1)
        msg.appendBE(UInt32(bytes.count))
        msg.append(bytes)
        send(msg)
    }

    /// Back, or wakes the screen if it's off (what scrcpy does on right-click).
    func backOrScreenOn() {
        send(Data([4, 0]))
        send(Data([4, 1]))
    }

    func rotate() { send(Data([11])) }

    func setScreenPower(on: Bool) { send(Data([10, on ? 1 : 0])) }

    private func send(_ data: Data) {
        controlQueue.async { [weak self] in
            guard let self, let socket = self.lock.withLock({ self.control }) else { return }
            _ = socket.write(data)
        }
    }
}

// MARK: - H.264 → AVSampleBufferDisplayLayer

final class H264Decoder {
    private let renderer: AVSampleBufferVideoRenderer
    private var sps: Data?
    private var pps: Data?
    private var format: CMVideoFormatDescription?
    private var waitingForKeyframe = true
    /// Set when the renderer failed and a keyframe is needed to recover.
    var needsReset = false

    init(renderer: AVSampleBufferVideoRenderer) {
        self.renderer = renderer
    }

    /// Returns true if a frame was handed to the renderer.
    func decode(_ packet: Data, isConfig: Bool) -> Bool {
        var frameUnits: [Data] = []
        var parametersChanged = false
        for unit in Self.nalUnits(in: packet) {
            switch unit[unit.startIndex] & 0x1f {
            case 7: if unit != sps { sps = unit; parametersChanged = true }
            case 8: if unit != pps { pps = unit; parametersChanged = true }
            case 9: break                                   // access unit delimiter
            default: frameUnits.append(unit)
            }
        }
        if parametersChanged, let sps, let pps {
            format = Self.makeFormat(sps: sps, pps: pps)
            waitingForKeyframe = true
        }
        guard !isConfig, !frameUnits.isEmpty, let format else { return false }

        let isKeyframe = frameUnits.contains { $0[$0.startIndex] & 0x1f == 5 }
        if renderer.status == .failed {
            renderer.flush()
            waitingForKeyframe = true
            needsReset = true
        }
        if waitingForKeyframe && !isKeyframe { return false }
        waitingForKeyframe = false

        guard let sample = Self.makeSample(units: frameUnits, format: format) else { return false }
        renderer.enqueue(sample)
        return true
    }

    /// Splits an Annex B byte stream (00 00 01 / 00 00 00 01 start codes) into NAL units.
    static func nalUnits(in data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var starts: [Int] = []
        var i = 0
        while i + 2 < bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                starts.append(i + 3)
                i += 3
            } else {
                i += 1
            }
        }
        var units: [Data] = []
        for (k, start) in starts.enumerated() {
            var end = k + 1 < starts.count ? starts[k + 1] - 3 : bytes.count
            // A 4-byte start code leaves a zero at the end of the previous unit.
            while k + 1 < starts.count, end > start, bytes[end - 1] == 0 { end -= 1 }
            if end > start { units.append(Data(bytes[start..<end])) }
        }
        return units
    }

    private static func makeFormat(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var format: CMVideoFormatDescription?
        sps.withUnsafeBytes { spsBuffer in
            pps.withUnsafeBytes { ppsBuffer in
                let pointers = [spsBuffer.bindMemory(to: UInt8.self).baseAddress!,
                                ppsBuffer.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        return format
    }

    private static func makeSample(units: [Data], format: CMVideoFormatDescription) -> CMSampleBuffer? {
        // AVCC: each NAL unit prefixed with its 4-byte big-endian length.
        var avcc = Data(capacity: units.reduce(0) { $0 + $1.count + 4 })
        for unit in units {
            avcc.appendBE(UInt32(unit.count))
            avcc.append(unit)
        }
        let length = avcc.count

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = avcc.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == noErr else { return nil }

        var sample: CMSampleBuffer?
        var sampleSize = length
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }

        // Show each frame as soon as it's decoded: this is live video, not a timed movie.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

// MARK: - Sockets and bytes

/// A blocking TCP connection to localhost.
final class TCPSocket: @unchecked Sendable {
    private let fd: Int32

    init?(port: UInt16) {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { Darwin.close(fd); return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Reads exactly `count` bytes, or returns nil if the connection closes first.
    func read(_ count: Int) -> Data? {
        var data = Data(count: count)
        var received = 0
        while received < count {
            let n = data.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + received, count - received, 0) }
            if n <= 0 { return nil }
            received += n
        }
        return data
    }

    /// Reads whatever is available and discards it; false once the connection closes.
    func readSome() -> Bool {
        var buffer = [UInt8](repeating: 0, count: 4096)
        return recv(fd, &buffer, buffer.count, 0) > 0
    }

    func write(_ data: Data) -> Bool {
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBytes { send(fd, $0.baseAddress! + sent, data.count - sent, 0) }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }

    private let closeLock = NSLock()
    private var closed = false

    /// Safe to call more than once and from any thread.
    func close() {
        let shouldClose = closeLock.withLock { () -> Bool in
            if closed { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
    }
}

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    func be32(at offset: Int) -> UInt32 {
        self[startIndex + offset..<startIndex + offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    func be64(at offset: Int) -> UInt64 {
        self[startIndex + offset..<startIndex + offset + 8].reduce(0) { $0 << 8 | UInt64($1) }
    }
}
