import Darwin
import Foundation

public struct ProcessRunResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    public let notFound: Bool
    public let startError: String?

    public init(
        exitCode: Int32,
        stdout: String,
        stderr: String,
        timedOut: Bool = false,
        notFound: Bool = false,
        startError: String? = nil
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.notFound = notFound
        self.startError = startError
    }
}

public protocol ProcessRunning: Sendable {
    func run(fileName: String, arguments: [String], timeout: TimeInterval) async -> ProcessRunResult
}

public final class SystemProcessRunner: ProcessRunning, @unchecked Sendable {
    public init() {}

    public func run(fileName: String, arguments: [String], timeout: TimeInterval) async -> ProcessRunResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Self.runSync(fileName: fileName, arguments: arguments, timeout: timeout)
                continuation.resume(returning: result)
            }
        }
    }

    private static func runSync(fileName: String, arguments: [String], timeout: TimeInterval) -> ProcessRunResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: fileName)
        process.arguments = arguments
        process.environment = ExecutableLocator.enrichedEnvironment(executablePath: fileName)

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let lock = NSLock()
        var outData = Data()
        var errData = Data()
        let outGroup = DispatchGroup()

        outGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock()
            outData = data
            lock.unlock()
            outGroup.leave()
        }

        outGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock()
            errData = data
            lock.unlock()
            outGroup.leave()
        }

        let doneSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            doneSemaphore.signal()
        }

        do {
            try process.run()
        } catch let error as NSError {
            try? stdinPipe.fileHandleForWriting.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            let notFound = error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
                || error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError
            return ProcessRunResult(exitCode: -1, stdout: "", stderr: "", notFound: notFound, startError: error.localizedDescription)
        }

        try? stdinPipe.fileHandleForWriting.close()

        let waitResult = doneSemaphore.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            terminateProcess(process)
            _ = outGroup.wait(timeout: .now() + 1.0)
            lock.lock()
            let stdout = String(data: outData, encoding: .utf8) ?? ""
            let stderr = String(data: errData, encoding: .utf8) ?? ""
            lock.unlock()
            return ProcessRunResult(exitCode: -1, stdout: stdout, stderr: stderr, timedOut: true)
        }

        _ = outGroup.wait(timeout: .now() + 2.0)
        lock.lock()
        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""
        lock.unlock()
        return ProcessRunResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }

    public static func terminateProcess(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(0.35)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }
}

public enum ExecutableLocator {
    public static func defaultMacBinDirectories(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        var dirs: [String] = [
            home.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            home.appendingPathComponent(".npm-global/bin").path,
            home.appendingPathComponent(".volta/bin").path,
            home.appendingPathComponent(".bun/bin").path,
            home.appendingPathComponent(".cargo/bin").path,
            home.appendingPathComponent(".asdf/shims").path,
            home.appendingPathComponent(".local/share/mise/shims").path,
            home.appendingPathComponent(".fnm/aliases/default/bin").path
        ]

        let nvmNodeRoot = home.appendingPathComponent(".nvm/versions/node")
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: nvmNodeRoot.path) {
            let sorted = entries.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            for entry in sorted {
                let binDir = nvmNodeRoot.appendingPathComponent(entry).appendingPathComponent("bin").path
                if FileManager.default.fileExists(atPath: binDir) {
                    dirs.append(binDir)
                    break
                }
            }
        }

        return dirs
    }

    public static func enrichedEnvironment(
        executablePath: String? = nil,
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = base
        let existing = (env["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
        var segments: [String] = []
        var seen = Set<String>()

        if let executablePath {
            let dir = URL(fileURLWithPath: executablePath).deletingLastPathComponent().path
            if !dir.isEmpty && seen.insert(dir).inserted {
                segments.append(dir)
            }
        }

        for seg in existing where seen.insert(seg).inserted {
            segments.append(seg)
        }

        for dir in defaultMacBinDirectories() where FileManager.default.fileExists(atPath: dir) && seen.insert(dir).inserted {
            segments.append(dir)
        }

        env["PATH"] = segments.joined(separator: ":")
        if let codexHome = normalizeExplicitPath(env["CODEX_HOME"]) {
            env["CODEX_HOME"] = codexHome
        }
        if let claudeConfigDir = normalizeExplicitPath(env["CLAUDE_CONFIG_DIR"]) {
            env["CLAUDE_CONFIG_DIR"] = claudeConfigDir
        }
        return env
    }

    public static func findOnSearchPaths(_ commandName: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let pathEntries = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
            .filter { !$0.isEmpty }

        for dir in pathEntries + defaultMacBinDirectories() {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(commandName).path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func findCodexExecutable(
        overridePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if let explicit = normalizeExplicitPath(overridePath) {
            return FileManager.default.isExecutableFile(atPath: explicit) ? explicit : nil
        }
        if let envOverride = normalizeExplicitPath(environment["CREDITSHOW_CODEX_PATH"]) {
            return FileManager.default.isExecutableFile(atPath: envOverride) ? envOverride : nil
        }

        if let found = findOnSearchPaths("codex", environment: environment) {
            return found
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let appCandidates = [
            "/Applications/Codex.app/Contents/Resources/codex",
            home.appendingPathComponent("Applications/Codex.app/Contents/Resources/codex").path
        ]
        return appCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func findAgyExecutable(
        overridePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if let explicit = normalizeExplicitPath(overridePath) {
            return FileManager.default.isExecutableFile(atPath: explicit) ? explicit : nil
        }
        if let envOverride = normalizeExplicitPath(environment["CREDITSHOW_AGY_PATH"]) {
            return FileManager.default.isExecutableFile(atPath: envOverride) ? envOverride : nil
        }

        if let found = findOnSearchPaths("agy", environment: environment) {
            return found
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let extraCandidates = [
            home.appendingPathComponent(".local/bin/agy").path,
            home.appendingPathComponent(".agy/bin/agy").path,
            home.appendingPathComponent("Library/Application Support/agy/bin/agy").path,
            "/Applications/Antigravity.app/Contents/Resources/app/bin/agy"
        ]
        return extraCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func isAntigravityDesktopAppInstalled(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: "/Applications/Antigravity.app", isDirectory: &isDir), isDir.boolValue {
            return true
        }
        let userApp = home.appendingPathComponent("Applications/Antigravity.app").path
        if FileManager.default.fileExists(atPath: userApp, isDirectory: &isDir), isDir.boolValue {
            return true
        }
        return false
    }

    public static func findClaudeExecutable(
        overridePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if let explicit = normalizeExplicitPath(overridePath) {
            return FileManager.default.isExecutableFile(atPath: explicit) ? explicit : nil
        }
        if let envOverride = normalizeExplicitPath(environment["CREDITSHOW_CLAUDE_PATH"]) {
            return FileManager.default.isExecutableFile(atPath: envOverride) ? envOverride : nil
        }

        if let found = findOnSearchPaths("claude", environment: environment) {
            return found
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let extraCandidates = [
            home.appendingPathComponent(".local/bin/claude").path,
            home.appendingPathComponent(".claude/local/claude").path
        ]
        return extraCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func normalizeExplicitPath(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\""))),
              !trimmed.isEmpty
        else {
            return nil
        }
        return (trimmed as NSString).expandingTildeInPath
    }
}

enum JsonObjectHelper {
    static func string(_ obj: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let str = obj[key] as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return str
                }
            }
        }
        return nil
    }

    static func bool(_ obj: [String: Any], keys: [String]) -> Bool? {
        for key in keys {
            if let num = obj[key] as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue
            }
        }
        return nil
    }

    static func double(_ obj: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let num = obj[key] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                return num.doubleValue
            }
        }
        return nil
    }

    static func int64(_ obj: [String: Any], keys: [String]) -> Int64? {
        for key in keys {
            if let num = obj[key] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                let dbl = num.doubleValue
                if dbl.isFinite {
                    return Int64(dbl.rounded(.toNearestOrAwayFromZero))
                }
            }
        }
        return nil
    }

    static func timestamp(_ obj: [String: Any], keys: [String]) -> Date? {
        for key in keys {
            guard let raw = obj[key] else { continue }
            if let str = raw as? String, let parsed = QuotaMath.parseIsoOrUnixString(str) {
                return parsed
            }
            if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                let dbl = num.doubleValue
                if let parsed = QuotaMath.parseUnixTimestampDouble(dbl) {
                    return parsed
                }
            }
        }
        return nil
    }

    static func array(_ obj: [String: Any], keys: [String]) -> [Any]? {
        for key in keys {
            if let arr = obj[key] as? [Any] {
                return arr
            }
        }
        return nil
    }

    static func objectCaseInsensitive(_ obj: [String: Any], key: String) -> Any? {
        if let direct = obj[key] {
            return direct
        }
        for (k, v) in obj where k.caseInsensitiveCompare(key) == .orderedSame {
            return v
        }
        return nil
    }

    static func rawJsonString(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [])
        else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
