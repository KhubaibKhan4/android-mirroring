import Foundation

/// Finds and runs the command-line tools the app wraps (adb, scrcpy, brew).
enum Tools {
    /// GUI apps don't inherit the shell's PATH, so look in the usual install places too.
    static let searchDirs: [String] = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "\(NSHomeDirectory())/Library/Android/sdk/platform-tools",
        "/usr/bin",
        "/bin",
    ]

    static func find(_ name: String) -> String? {
        let envDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init)
        for dir in searchDirs + envDirs {
            let path = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchDirs.joined(separator: ":") + ":" + (env["PATH"] ?? "")
        if let adb = find("adb") { env["ADB"] = adb }
        return env
    }

    /// Runs a command to completion off the main thread and returns its combined output.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 20) async -> (status: Int32, output: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runSync(executable, arguments, timeout: timeout))
            }
        }
    }

    /// Runs a command to completion on the calling thread.
    /// Output goes through a temp file, not a pipe: `adb` may fork its server daemon,
    /// which would keep a pipe open forever and hang the read.
    static func runSync(_ executable: String, _ arguments: [String], timeout: TimeInterval = 20) -> (status: Int32, output: String) {
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("androidmirroring-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: outURL) }
        guard let handle = try? FileHandle(forWritingTo: outURL) else {
            return (-1, "Could not create a temporary file.")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            try? handle.close()
            return (-1, error.localizedDescription)
        }

        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        try? handle.close()

        let output = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        return (process.terminationStatus, output)
    }

    /// The scrcpy-server file that ships with the installed scrcpy, and its version.
    /// The server only accepts a client that passes its exact version.
    static func scrcpyServer(scrcpyPath: String) -> (path: String, version: String)? {
        let real = (try? FileManager.default.destinationOfSymbolicLink(atPath: scrcpyPath))
            .map { URL(fileURLWithPath: $0, relativeTo: URL(fileURLWithPath: scrcpyPath).deletingLastPathComponent()).standardizedFileURL.path }
            ?? scrcpyPath
        let prefix = URL(fileURLWithPath: real).deletingLastPathComponent().deletingLastPathComponent().path
        let candidates = [
            ProcessInfo.processInfo.environment["SCRCPY_SERVER_PATH"],
            "\(prefix)/share/scrcpy/scrcpy-server",
            "/opt/homebrew/share/scrcpy/scrcpy-server",
            "/usr/local/share/scrcpy/scrcpy-server",
        ].compactMap { $0 }
        guard let server = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
        let output = runSync(scrcpyPath, ["--version"], timeout: 10).output
        guard let line = output.split(separator: "\n").first,
              line.hasPrefix("scrcpy "),
              let version = line.split(separator: " ").dropFirst().first else { return nil }
        return (server, String(version))
    }
}
