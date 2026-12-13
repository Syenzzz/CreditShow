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
    public var hadStatusLine: Bool
    public var originalStatusLineRawJson: String?
    public var backedUpAtUtc: Date

    public init(hadStatusLine: Bool, originalStatusLineRawJson: String?, backedUpAtUtc: Date) {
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

    public static func install(paths: CreditShowPaths, bridgeExecutablePath: String) -> BridgeOperationResult {
        guard !bridgeExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              FileManager.default.fileExists(atPath: bridgeExecutablePath)
        else {
            return BridgeOperationResult(success: false, message: "未找到转接程序：\(bridgeExecutableName)")
        }

        var rootObj: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: paths.claudeSettingsPath.path) {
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

        if !alreadyManaged {
            let rawJson: String? = existingNode.flatMap { JsonObjectHelper.rawJsonString($0) }
            let backup = ClaudeStatusLineBackup(
                hadStatusLine: existingNode != nil,
                originalStatusLineRawJson: rawJson,
                backedUpAtUtc: Date()
            )
            do {
                try AtomicJsonStore.save(backup, to: paths.claudeStatusLineBackupPath)
            } catch {
                return BridgeOperationResult(success: false, message: "无法备份原有 Claude 状态栏配置：\(error.localizedDescription)")
            }
        }

        var newStatusLine = (existingNode as? [String: Any]) ?? [:]
        newStatusLine["type"] = "command"
        let quoted = "'\(bridgeExecutablePath.replacingOccurrences(of: "'", with: "'\\''"))'"
        newStatusLine["command"] = quoted

        if existingKey != "statusLine" {
            rootObj.removeValue(forKey: existingKey)
        }
        rootObj["statusLine"] = newStatusLine

        do {
            let jsonData = try JSONSerialization.data(withJSONObject: rootObj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try AtomicJsonStore.saveRawData(jsonData, to: paths.claudeSettingsPath)
        } catch {
            return BridgeOperationResult(success: false, message: "写入 Claude settings.json 失败：\(error.localizedDescription)")
        }

        return BridgeOperationResult(
            success: true,
            message: alreadyManaged ? "已更新 Claude 状态栏转接路径。" : "已接入 Claude 状态栏（原配置已备份）。"
        )
    }

    public static func uninstall(paths: CreditShowPaths) -> BridgeOperationResult {
        guard FileManager.default.fileExists(atPath: paths.claudeSettingsPath.path) else {
            try? FileManager.default.removeItem(at: paths.claudeStatusLineBackupPath)
            return BridgeOperationResult(success: true, message: "未检测到 Claude settings.json，无需还原。")
        }

        var rootObj: [String: Any]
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

        guard let existingKey = rootObj.keys.first(where: { $0.caseInsensitiveCompare("statusLine") == .orderedSame }),
              let statusLine = rootObj[existingKey] as? [String: Any],
              let command = statusLine["command"] as? String,
              isBridgeCommand(command)
        else {
            try? FileManager.default.removeItem(at: paths.claudeStatusLineBackupPath)
            return BridgeOperationResult(success: true, message: "保留当前 Claude 状态栏设置。")
        }

        if let backup = AtomicJsonStore.load(ClaudeStatusLineBackup.self, from: paths.claudeStatusLineBackupPath) {
            for k in rootObj.keys where k.caseInsensitiveCompare("statusLine") == .orderedSame {
                rootObj.removeValue(forKey: k)
            }
            if backup.hadStatusLine,
               let raw = backup.originalStatusLineRawJson,
               let restored = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
            {
                rootObj["statusLine"] = restored
            }
            do {
                let jsonData = try JSONSerialization.data(withJSONObject: rootObj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                try AtomicJsonStore.saveRawData(jsonData, to: paths.claudeSettingsPath)
                try? FileManager.default.removeItem(at: paths.claudeStatusLineBackupPath)
            } catch {
                return BridgeOperationResult(success: false, message: "还原 Claude settings.json 失败：\(error.localizedDescription)")
            }
            return BridgeOperationResult(success: true, message: backup.hadStatusLine ? "已还原原有 Claude 状态栏配置。" : "已移除 CreditShow 状态栏接入。")
        }

        rootObj.removeValue(forKey: existingKey)
        do {
            let jsonData = try JSONSerialization.data(withJSONObject: rootObj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try AtomicJsonStore.saveRawData(jsonData, to: paths.claudeSettingsPath)
        } catch {
            return BridgeOperationResult(success: false, message: "更新 Claude settings.json 失败：\(error.localizedDescription)")
        }
        return BridgeOperationResult(success: true, message: "已移除 CreditShow 状态栏接入。")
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
        logonSessionId: String? = nil
    ) -> (exitCode: Int32, stdout: Data, stderr: Data) {
        captureFromStdinBytes(stdinData, paths: paths, nowUtc: nowUtc, logonSessionId: logonSessionId)

        guard let originalCommand = readOriginalCommand(paths: paths),
              !originalCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !isBridgeCommand(originalCommand)
        else {
            return (0, Data(), Data())
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", originalCommand]

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let lock = NSLock()
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); outData = d; lock.unlock()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let d = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock(); errData = d; lock.unlock()
            group.leave()
        }

        do {
            try process.run()
        } catch {
            return (0, Data(), Data())
        }

        if !stdinData.isEmpty {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
        }
        try? stdinPipe.fileHandleForWriting.close()

        process.waitUntilExit()
        group.wait()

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
        guard let backup = AtomicJsonStore.load(ClaudeStatusLineBackup.self, from: paths.claudeStatusLineBackupPath),
              backup.hadStatusLine,
              let raw = backup.originalStatusLineRawJson,
              let root = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: []) as? [String: Any]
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
