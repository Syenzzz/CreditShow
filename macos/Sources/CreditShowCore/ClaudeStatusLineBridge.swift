import Foundation

public struct ClaudeBridgeSnapshotRecord: Codable, Equatable, Sendable {
    public var capturedAtUtc: Date?
    public var lastEventAtUtc: Date
    public var lastEventHadRateLimits: Bool
    public var accountKey: String?
    public var isAccountConfirmed: Bool
    public var logonSessionId: String?
    public var planLabel: String?
    public var windows: [QuotaWindowSnapshot]

    public init(
        capturedAtUtc: Date? = nil,
        lastEventAtUtc: Date,
        lastEventHadRateLimits: Bool,
        accountKey: String? = nil,
        isAccountConfirmed: Bool = false,
        logonSessionId: String? = nil,
        planLabel: String? = nil,
        windows: [QuotaWindowSnapshot] = []
    ) {
        self.capturedAtUtc = capturedAtUtc
        self.lastEventAtUtc = lastEventAtUtc
        self.lastEventHadRateLimits = lastEventHadRateLimits
        self.accountKey = accountKey
        self.isAccountConfirmed = isAccountConfirmed
        self.logonSessionId = logonSessionId
        self.planLabel = planLabel
        self.windows = windows
    }
}

public struct ClaudeStatusLineBackup: Codable, Equatable, Sendable {
    public var schemaVersion: Int?
    public var settingsPath: String?
    public var hadStatusLine: Bool
    public var originalStatusLineRawJson: String?
    public var backedUpAtUtc: Date

    public init(
        schemaVersion: Int? = 2,
        settingsPath: String? = nil,
        hadStatusLine: Bool,
        originalStatusLineRawJson: String?,
        backedUpAtUtc: Date
    ) {
        self.schemaVersion = schemaVersion
        self.settingsPath = settingsPath
        self.hadStatusLine = hadStatusLine
        self.originalStatusLineRawJson = originalStatusLineRawJson
        self.backedUpAtUtc = backedUpAtUtc
    }
}

public struct ClaudeEnvironmentInfo: Equatable, Sendable {
    public let settingsExists: Bool
    public let isBridgeInstalled: Bool
    public let hasExistingOtherStatusLine: Bool
    public let customBaseUrl: String?
    public let hasOAuthAccount: Bool
    public let accountKey: String?
    public let planLabel: String?
    public let hasBackup: Bool
}

public struct BridgeOperationResult: Equatable, Sendable {
    public let success: Bool
    public let message: String

    public init(success: Bool, message: String) {
        self.success = success
        self.message = message
    }
}

public enum ClaudeStatusLineBridge {
    public static let bridgeExecutableName = "CreditShowStatusLineBridge"
    public static let officialUsageUrl = "https://claude.ai/settings/usage"

    private static let knownExecutableNames: Set<String> = [
        "creditshowstatuslinebridge",
        "creditshow.statuslinebridge",
        "creditshow.statuslinebridge.exe"
    ]

    public static func isBridgeCommand(_ command: String?) -> Bool {
        guard var executable = command?.trimmingCharacters(in: .whitespacesAndNewlines), !executable.isEmpty else {
            return false
        }
        if executable.hasPrefix("& ") {
            executable = String(executable.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        executable = executable.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        // Unescape POSIX '\'' sequence if present
        let unescaped = executable.replacingOccurrences(of: "'\\''", with: "'")
        let lower = unescaped.lowercased()
        if knownExecutableNames.contains(lower) {
            return true
        }
        if unescaped.hasPrefix("/") || unescaped.contains("\\") {
            let fileName = URL(fileURLWithPath: unescaped.replacingOccurrences(of: "\\", with: "/")).lastPathComponent.lowercased()
            return knownExecutableNames.contains(fileName)
        }
        return false
    }

    public static func inspectEnvironment(paths: CreditShowPaths) -> ClaudeEnvironmentInfo {
        let settingsExists = FileManager.default.fileExists(atPath: paths.claudeSettingsPath.path)
        var isBridgeInstalled = false
        var hasOtherStatusLine = false
        var customBaseUrl: String?

        if settingsExists,
           let data = try? Data(contentsOf: paths.claudeSettingsPath),
           let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
        {
            if let sl = JsonObjectHelper.objectCaseInsensitive(root, key: "statusLine") as? [String: Any] {
                let cmd = sl["command"] as? String
                if isBridgeCommand(cmd) {
                    isBridgeInstalled = true
                } else if let cmd, !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    hasOtherStatusLine = true
                }
            }

            if let envEl = root["env"] as? [String: Any],
               let rawUrl = envEl["ANTHROPIC_BASE_URL"] as? String
            {
                customBaseUrl = sanitizeNonOfficialBaseUrl(rawUrl)
            }
        }

        var hasOAuth = false
        var accountKey: String?
        var planLabel: String?
        if let data = try? Data(contentsOf: paths.claudeUserStatePath),
           let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
           let oauth = root["oauthAccount"] as? [String: Any]
        {
            let accountUuid = JsonObjectHelper.string(oauth, keys: ["accountUuid", "account_uuid", "userId", "id"])
            let orgUuid = JsonObjectHelper.string(oauth, keys: ["organizationUuid", "organization_uuid"])
            let email = JsonObjectHelper.string(oauth, keys: ["emailAddress", "email"])
            planLabel = JsonObjectHelper.string(oauth, keys: ["subscriptionType", "billingType"])
            accountKey = AccountFingerprint.computeScoped("claude", [accountUuid, orgUuid, email])
            hasOAuth = accountKey != nil && !accountKey!.isEmpty
        }

        return ClaudeEnvironmentInfo(
            settingsExists: settingsExists,
            isBridgeInstalled: isBridgeInstalled,
            hasExistingOtherStatusLine: hasOtherStatusLine,
            customBaseUrl: customBaseUrl,
            hasOAuthAccount: hasOAuth,
            accountKey: accountKey,
            planLabel: planLabel,
            hasBackup: FileManager.default.fileExists(atPath: paths.claudeStatusLineBackupPath.path)
        )
    }

    public static let defaultPassthroughTimeout: TimeInterval = 5.0
    public static let recursionGuardEnvKey = "CREDITSHOW_BRIDGE_ACTIVE"

    private enum BackupValidationResult {
        case missing
        case corrupted(String)
        case valid(ClaudeStatusLineBackup, restoredNode: Any?)
    }

    private static func loadValidatedBackup(paths: CreditShowPaths) -> BackupValidationResult {
        let backupURL = paths.claudeStatusLineBackupPath
        guard FileManager.default.fileExists(atPath: backupURL.path) else {
            return .missing
        }
        guard let data = try? Data(contentsOf: backupURL) else {
            return .corrupted("无法读取 Claude 状态栏备份文件，已保留当前配置和备份。")
        }
        guard let backup = try? AtomicJsonStore.makeDecoder().decode(ClaudeStatusLineBackup.self, from: data) else {
            return .corrupted("Claude 状态栏备份文件已损坏，已保留当前配置和备份。")
        }

        if let recordedPath = backup.settingsPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !recordedPath.isEmpty
        {
            let expectedPath = paths.claudeSettingsPath.standardizedFileURL.resolvingSymlinksInPath().path
            let actualPath = URL(fileURLWithPath: recordedPath).standardizedFileURL.resolvingSymlinksInPath().path
            if expectedPath != actualPath {
                return .corrupted("Claude 状态栏备份所属配置路径不匹配，已保留当前配置和备份。")
            }
        }

        if backup.hadStatusLine {
            guard let raw = backup.originalStatusLineRawJson?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  let restored = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
            else {
                return .corrupted("Claude 原有状态栏备份内容损坏，无法恢复，已保留当前配置和备份。")
            }
            if let dict = restored as? [String: Any], isBridgeCommand(dict["command"] as? String) {
                return .corrupted("备份内容指向 CreditShow 自身，已保留当前配置和备份。")
            }
            return .valid(backup, restoredNode: restored)
        }

        return .valid(backup, restoredNode: nil)
    }

    public static func install(
        paths: CreditShowPaths,
        bridgeExecutablePath: String,
        allowUnstablePath: Bool = false,
        volumeInspector: AppLocationGuard.VolumeInspector? = nil
    ) -> BridgeOperationResult {
        let trimmedBridge = bridgeExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBridge.isEmpty,
              FileManager.default.isExecutableFile(atPath: trimmedBridge)
        else {
            return BridgeOperationResult(success: false, message: "未找到可执行的转接程序：\(bridgeExecutableName)")
        }

        if !allowUnstablePath {
            let assessment = AppLocationGuard.assess(
                executablePath: trimmedBridge,
                requireExecutable: true,
                volumeInspector: volumeInspector
            )
            if !assessment.isStableForRegistration {
                return BridgeOperationResult(
                    success: false,
                    message: assessment.userMessage ?? "当前程序位于临时目录或只读磁盘映像，请先将 CreditShow.app 移至 /Applications 后再接入 Claude 状态栏。"
                )
            }
        }

        let settingsSnapshot: FileStateSnapshot
        do {
            settingsSnapshot = try FileProtectionGuard.captureSnapshot(of: paths.claudeSettingsPath)
        } catch {
            return BridgeOperationResult(success: false, message: "无法检查 Claude settings.json 状态：\(error.localizedDescription)")
        }

        if settingsSnapshot.isSymlink {
            return BridgeOperationResult(
                success: false,
                message: "Claude settings.json 为符号链接，为保护原文件未做修改，请手动配置状态栏。"
            )
        }

        var rootObj: [String: Any] = [:]
        if settingsSnapshot.exists {
            do {
                let data = try Data(contentsOf: paths.claudeSettingsPath)
                let parsed = try JSONSerialization.jsonObject(with: data, options: [])
                guard let dict = parsed as? [String: Any] else {
                    return BridgeOperationResult(success: false, message: "Claude settings.json 根节点不是对象，未做修改。")
                }
                rootObj = dict
            } catch {
                return BridgeOperationResult(success: false, message: "Claude settings.json 解析失败，未做修改：\(error.localizedDescription)")
            }
        }

        let existingKey = rootObj.keys.first { $0.caseInsensitiveCompare("statusLine") == .orderedSame } ?? "statusLine"
        let existingNode = rootObj[existingKey]
        let existingCommand = (existingNode as? [String: Any])?["command"] as? String
        let alreadyManaged = isBridgeCommand(existingCommand)
        let existingBackupState = loadValidatedBackup(paths: paths)

        if !alreadyManaged {
            let rawJson: String?
            if let existingNode {
                guard let encoded = JsonObjectHelper.rawJsonString(existingNode) else {
                    return BridgeOperationResult(success: false, message: "无法序列化原有 Claude statusLine 配置，未做修改。")
                }
                rawJson = encoded
            } else {
                rawJson = nil
            }
            let backup = ClaudeStatusLineBackup(
                schemaVersion: 2,
                settingsPath: paths.claudeSettingsPath.standardizedFileURL.path,
                hadStatusLine: existingNode != nil,
                originalStatusLineRawJson: rawJson,
                backedUpAtUtc: Date()
            )
            do {
                let backupData = try AtomicJsonStore.makeEncoder().encode(backup)
                try FileProtectionGuard.saveAtomicallyGuarded(backupData, to: paths.claudeStatusLineBackupPath)
            } catch {
                return BridgeOperationResult(success: false, message: "无法备份原有 Claude 状态栏配置：\(error.localizedDescription)")
            }
        }

        var newStatusLine = (existingNode as? [String: Any]) ?? [:]
        newStatusLine["type"] = "command"
        let quoted = "'\(trimmedBridge.replacingOccurrences(of: "'", with: "'\\''"))'"
        newStatusLine["command"] = quoted

        if existingKey != "statusLine" {
            rootObj.removeValue(forKey: existingKey)
        }
        rootObj["statusLine"] = newStatusLine

        do {
            let jsonData = try JSONSerialization.data(withJSONObject: rootObj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try FileProtectionGuard.saveAtomicallyGuarded(
                jsonData,
                to: paths.claudeSettingsPath,
                expectedSnapshot: settingsSnapshot,
                defaultMode: 0o600
            ) { written in
                guard let parsed = try JSONSerialization.jsonObject(with: written, options: []) as? [String: Any],
                      let sl = parsed["statusLine"] as? [String: Any],
                      (sl["command"] as? String) == quoted
                else {
                    throw NSError(domain: "ClaudeStatusLineBridge", code: 101, userInfo: [
                        NSLocalizedDescriptionKey: "写回后的 Claude settings.json 校验失败。"
                    ])
                }
            }
        } catch {
            return BridgeOperationResult(success: false, message: "写入 Claude settings.json 失败：\(error.localizedDescription)")
        }

        if alreadyManaged {
            switch existingBackupState {
            case .valid:
                return BridgeOperationResult(success: true, message: "已更新 Claude 状态栏转接路径（原备份已保留）。")
            case .missing, .corrupted:
                return BridgeOperationResult(success: true, message: "已更新 Claude 状态栏转接路径（原备份缺失或不可用，未覆盖）。")
            }
        }
        return BridgeOperationResult(success: true, message: "已接入 Claude 状态栏（原配置已备份）。")
    }

    public static func uninstall(paths: CreditShowPaths) -> BridgeOperationResult {
        let settingsSnapshot: FileStateSnapshot
        do {
            settingsSnapshot = try FileProtectionGuard.captureSnapshot(of: paths.claudeSettingsPath)
        } catch {
            return BridgeOperationResult(success: false, message: "无法检查 Claude settings.json 状态：\(error.localizedDescription)")
        }

        if settingsSnapshot.isSymlink {
            return BridgeOperationResult(
                success: false,
                message: "Claude settings.json 为符号链接，已保留原文件与备份未做修改。"
            )
        }

        guard settingsSnapshot.exists else {
            return BridgeOperationResult(success: true, message: "未检测到 Claude settings.json，已保留现有备份。")
        }

        var rootObj: [String: Any]
        do {
            let data = try Data(contentsOf: paths.claudeSettingsPath)
            let parsed = try JSONSerialization.jsonObject(with: data, options: [])
            guard let dict = parsed as? [String: Any] else {
                return BridgeOperationResult(success: false, message: "Claude settings.json 根节点不是对象，已保留原配置和备份。")
            }
            rootObj = dict
        } catch {
            return BridgeOperationResult(success: false, message: "Claude settings.json 解析失败，已保留原配置和备份：\(error.localizedDescription)")
        }

        guard let existingKey = rootObj.keys.first(where: { $0.caseInsensitiveCompare("statusLine") == .orderedSame }),
              let statusLine = rootObj[existingKey] as? [String: Any],
              let command = statusLine["command"] as? String,
              isBridgeCommand(command)
        else {
            return BridgeOperationResult(success: true, message: "当前 Claude 状态栏未由 CreditShow 接管或已被用户修改，已保留当前配置和备份。")
        }

        let backupValidation = loadValidatedBackup(paths: paths)
        let backup: ClaudeStatusLineBackup
        let restoredNode: Any?
        switch backupValidation {
        case .missing:
            return BridgeOperationResult(
                success: false,
                message: "未找到原有 Claude 状态栏备份，为防止误删已保留当前配置。"
            )
        case .corrupted(let reason):
            return BridgeOperationResult(success: false, message: reason)
        case .valid(let validBackup, let node):
            backup = validBackup
            restoredNode = node
        }

        for k in rootObj.keys where k.caseInsensitiveCompare("statusLine") == .orderedSame {
            rootObj.removeValue(forKey: k)
        }
        if backup.hadStatusLine, let restoredNode {
            rootObj["statusLine"] = restoredNode
        }

        do {
            let jsonData = try JSONSerialization.data(withJSONObject: rootObj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try FileProtectionGuard.saveAtomicallyGuarded(
                jsonData,
                to: paths.claudeSettingsPath,
                expectedSnapshot: settingsSnapshot,
                defaultMode: 0o600
            ) { written in
                guard let parsed = try JSONSerialization.jsonObject(with: written, options: []) as? [String: Any] else {
                    throw NSError(domain: "ClaudeStatusLineBridge", code: 102, userInfo: [
                        NSLocalizedDescriptionKey: "还原后的 Claude settings.json 无法解析。"
                    ])
                }
                if backup.hadStatusLine {
                    guard parsed["statusLine"] != nil else {
                        throw NSError(domain: "ClaudeStatusLineBridge", code: 103, userInfo: [
                            NSLocalizedDescriptionKey: "还原后的 Claude settings.json 缺少 statusLine 节点。"
                        ])
                    }
                } else if parsed["statusLine"] != nil {
                    throw NSError(domain: "ClaudeStatusLineBridge", code: 104, userInfo: [
                        NSLocalizedDescriptionKey: "移除 statusLine 后校验失败。"
                    ])
                }
            }
            try? FileManager.default.removeItem(at: paths.claudeStatusLineBackupPath)
        } catch {
            return BridgeOperationResult(success: false, message: "还原 Claude settings.json 失败（备份已保留）：\(error.localizedDescription)")
        }

        return BridgeOperationResult(
            success: true,
            message: backup.hadStatusLine ? "已还原原有 Claude 状态栏配置。" : "已移除 CreditShow 状态栏接入。"
        )
    }

    public static func captureFromStdinBytes(
        _ stdinData: Data,
        paths: CreditShowPaths,
        nowUtc: Date,
        logonSessionId: String? = nil
    ) {
        guard !stdinData.isEmpty else { return }
        let env = inspectEnvironment(paths: paths)
        let session = logonSessionId ?? AccountFingerprint.currentLogonSessionId()
        let existing = AtomicJsonStore.load(ClaudeBridgeSnapshotRecord.self, from: paths.claudeBridgeSnapshotPath)
        if let updated = buildSanitizedRecord(
            stdinData: stdinData,
            existing: existing,
            accountKey: env.accountKey,
            isAccountConfirmed: env.hasOAuthAccount,
            planLabel: env.planLabel,
            logonSessionId: session,
            nowUtc: nowUtc
        ) {
            try? AtomicJsonStore.save(updated, to: paths.claudeBridgeSnapshotPath)
        }
    }

    /// Whitelist parser: keeps ONLY quota rate_limits windows and non-reversible account fingerprint.
    public static func buildSanitizedRecord(
        stdinData: Data,
        existing: ClaudeBridgeSnapshotRecord?,
        accountKey: String?,
        isAccountConfirmed: Bool,
        planLabel: String?,
        logonSessionId: String,
        nowUtc: Date
    ) -> ClaudeBridgeSnapshotRecord? {
        var bytes = stdinData
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            bytes = bytes.subdata(in: 3..<bytes.count)
        }

        guard let root = try? JSONSerialization.jsonObject(with: bytes, options: []) as? [String: Any] else {
            return nil
        }

        let windows: [QuotaWindowSnapshot]
        if let rateLimits = root["rate_limits"] as? [String: Any] {
            windows = parseRateLimitsObject(rateLimits)
        } else {
            windows = []
        }

        let sameAccount = existing != nil && !hasAccountMismatch(
            record: existing!,
            currentAccountKey: accountKey,
            currentAccountConfirmed: isAccountConfirmed,
            currentLogonSessionId: logonSessionId
        )

        if !windows.isEmpty {
            let isUnchanged = sameAccount
                && existing!.capturedAtUtc != nil
                && areWindowsEquivalent(existing!.windows, windows)
            return ClaudeBridgeSnapshotRecord(
                capturedAtUtc: isUnchanged ? existing!.capturedAtUtc : nowUtc,
                lastEventAtUtc: nowUtc,
                lastEventHadRateLimits: true,
                accountKey: accountKey,
                isAccountConfirmed: isAccountConfirmed && accountKey != nil && !accountKey!.isEmpty,
                logonSessionId: logonSessionId,
                planLabel: planLabel ?? (isUnchanged ? existing!.planLabel : nil),
                windows: windows
            )
        }

        let resolvedAccountKey = accountKey ?? (sameAccount ? existing!.accountKey : nil)
        return ClaudeBridgeSnapshotRecord(
            capturedAtUtc: sameAccount ? existing!.capturedAtUtc : nil,
            lastEventAtUtc: nowUtc,
            lastEventHadRateLimits: false,
            accountKey: resolvedAccountKey,
            isAccountConfirmed: (isAccountConfirmed || (sameAccount && existing!.isAccountConfirmed))
                && resolvedAccountKey != nil && !resolvedAccountKey!.isEmpty,
            logonSessionId: logonSessionId,
            planLabel: planLabel ?? (sameAccount ? existing!.planLabel : nil),
            windows: sameAccount ? existing!.windows : []
        )
    }

    public static func hasAccountMismatch(
        record: ClaudeBridgeSnapshotRecord,
        currentAccountKey: String?,
        currentAccountConfirmed: Bool,
        currentLogonSessionId: String
    ) -> Bool {
        let recordConfirmed = record.isAccountConfirmed && record.accountKey != nil && !record.accountKey!.isEmpty
        let currentConfirmed = currentAccountConfirmed && currentAccountKey != nil && !currentAccountKey!.isEmpty

        if recordConfirmed {
            return !currentConfirmed || record.accountKey != currentAccountKey
        }
        if currentConfirmed {
            return true
        }
        guard let recSession = record.logonSessionId, !recSession.isEmpty, !currentLogonSessionId.isEmpty else {
            return true
        }
        return recSession != currentLogonSessionId
    }

    public static func executeBridge(
        stdinData: Data,
        paths: CreditShowPaths,
        nowUtc: Date = Date(),
        logonSessionId: String? = nil,
        timeout: TimeInterval = defaultPassthroughTimeout,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (exitCode: Int32, stdout: Data, stderr: Data) {
        captureFromStdinBytes(stdinData, paths: paths, nowUtc: nowUtc, logonSessionId: logonSessionId)

        if environment[recursionGuardEnvKey] == "1" {
            return (0, Data(), Data())
        }

        guard let originalCommand = readOriginalCommand(paths: paths),
              !originalCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !isBridgeCommand(originalCommand)
        else {
            return (0, Data(), Data())
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", originalCommand]
        var childEnv = ExecutableLocator.enrichedEnvironment(base: environment)
        childEnv[recursionGuardEnvKey] = "1"
        process.environment = childEnv

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let lock = NSLock()
        var outData = Data()
        var errData = Data()
        let ioGroup = DispatchGroup()

        ioGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); outData = d; lock.unlock()
            ioGroup.leave()
        }
        ioGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); errData = d; lock.unlock()
            ioGroup.leave()
        }

        let doneSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            doneSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            try? stdinPipe.fileHandleForWriting.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            return (0, Data(), Data())
        }

        DispatchQueue.global(qos: .utility).async {
            if !stdinData.isEmpty {
                try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
            }
            try? stdinPipe.fileHandleForWriting.close()
        }

        let effectiveTimeout = max(0.05, timeout)
        let waitResult = doneSemaphore.wait(timeout: .now() + effectiveTimeout)
        if waitResult == .timedOut {
            SystemProcessRunner.terminateProcess(process)
            _ = ioGroup.wait(timeout: .now() + 0.5)
            lock.lock()
            let finalOut = outData
            let finalErr = errData
            lock.unlock()
            return (124, finalOut, finalErr)
        }

        _ = ioGroup.wait(timeout: .now() + 1.0)
        lock.lock()
        let finalOut = outData
        let finalErr = errData
        lock.unlock()
        return (process.terminationStatus, finalOut, finalErr)
    }

    public static func sanitizeNonOfficialBaseUrl(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme, let host = url.host else {
            return "自定义地址"
        }
        let lowerHost = host.lowercased()
        if lowerHost == "api.anthropic.com" || lowerHost == "claude.ai" || lowerHost.hasSuffix(".anthropic.com") {
            return nil
        }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    public static func clearSnapshotFile(paths: CreditShowPaths) {
        try? FileManager.default.removeItem(at: paths.claudeBridgeSnapshotPath)
    }

    private static func readOriginalCommand(paths: CreditShowPaths) -> String? {
        guard case .valid(let backup, let restoredNode) = loadValidatedBackup(paths: paths),
              backup.hadStatusLine,
              let root = restoredNode as? [String: Any]
        else {
            return nil
        }

        if let type = JsonObjectHelper.string(root, keys: ["type"]),
           type.caseInsensitiveCompare("command") != .orderedSame
        {
            return nil
        }
        return JsonObjectHelper.string(root, keys: ["command"])
    }

    private static func parseRateLimitsObject(_ rateLimits: [String: Any]) -> [QuotaWindowSnapshot] {
        var list: [QuotaWindowSnapshot] = []
        for key in rateLimits.keys.sorted() {
            guard let obj = rateLimits[key] as? [String: Any] else { continue }
            let usedPct = JsonObjectHelper.double(obj, keys: ["used_percentage", "usedPercentage", "used_percent", "usedPercent"])
            let remPct = JsonObjectHelper.double(obj, keys: ["remaining_percentage", "remainingPercentage", "remaining_percent", "remainingPercent"])
            let remFrac = JsonObjectHelper.double(obj, keys: ["remaining_fraction", "remainingFraction"])
            let usedFrac = JsonObjectHelper.double(obj, keys: ["used_fraction", "usedFraction"])
            guard usedPct != nil || remPct != nil || remFrac != nil || usedFrac != nil else { continue }

            let resolvedRemaining: Double
            let exhausted: Bool
            if let u = usedPct {
                resolvedRemaining = QuotaMath.remainingFromUsedPercent(u)
                exhausted = u >= 100.0
            } else if let r = remPct {
                resolvedRemaining = QuotaMath.remainingFromRemainingPercent(r)
                exhausted = r <= 0.0
            } else if let rf = remFrac {
                resolvedRemaining = QuotaMath.remainingFromFraction(rf)
                exhausted = rf <= 0.0
            } else {
                resolvedRemaining = QuotaMath.remainingFromUsedFraction(usedFrac!)
                exhausted = usedFrac! >= 1.0
            }

            let kind: QuotaWindowKind
            let durationMins: Int64?
            let customLabel: String?
            if key.caseInsensitiveCompare("five_hour") == .orderedSame {
                kind = .fiveHour
                durationMins = QuotaMath.fiveHourMinutes
                customLabel = nil
            } else if key.caseInsensitiveCompare("seven_day") == .orderedSame {
                kind = .sevenDay
                durationMins = QuotaMath.sevenDayMinutes
                customLabel = nil
            } else {
                kind = .custom
                durationMins = JsonObjectHelper.int64(obj, keys: ["window_duration_mins", "windowDurationMins"])
                customLabel = formatExtraClaudeWindowLabel(key)
            }

            let resetsAt = JsonObjectHelper.timestamp(obj, keys: ["resets_at", "resetsAt", "reset_time"])
            list.append(QuotaWindowSnapshot(
                windowKind: kind,
                durationMinutes: durationMins,
                customLabel: customLabel,
                valueKind: .percentage,
                remainingPercent: resolvedRemaining,
                resetsAtUtc: resetsAt,
                isExhausted: exhausted,
                rawId: key
            ))
        }
        return list
    }

    private static func formatExtraClaudeWindowLabel(_ key: String) -> String {
        let lower = key.lowercased()
        if lower.hasPrefix("seven_day_") {
            let suffix = String(key.dropFirst("seven_day_".count)).replacingOccurrences(of: "_", with: " ")
            return "7 天 (\(suffix))"
        }
        if lower.hasPrefix("five_hour_") {
            let suffix = String(key.dropFirst("five_hour_".count)).replacingOccurrences(of: "_", with: " ")
            return "5 小时 (\(suffix))"
        }
        return key.replacingOccurrences(of: "_", with: " ")
    }

    private static func areWindowsEquivalent(_ left: [QuotaWindowSnapshot], _ right: [QuotaWindowSnapshot]) -> Bool {
        guard left.count == right.count else { return false }
        let sortKey: (QuotaWindowSnapshot) -> String = { w in
            "\(w.windowKind.rawValue)|\(w.rawId ?? "")|\(w.durationMinutes ?? -1)|\(w.customLabel ?? "")|\(w.valueKind.rawValue)|\(w.remainingPercent ?? -1)|\(w.remainingCount ?? -1)|\(w.totalCount ?? -1)|\(w.countUnit ?? "")|\(w.resetsAtUtc?.timeIntervalSince1970 ?? -1)|\(w.isExhausted)"
        }
        return left.map(sortKey).sorted() == right.map(sortKey).sorted()
    }
}
