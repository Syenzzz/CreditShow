import Foundation

public struct CodexRpcExchangeResult: Equatable, Sendable {
    public let accountResultJson: String?
    public let accountError: String?
    public let rateLimitsResultJson: String?
    public let rateLimitsError: String?
    public let notFound: Bool
    public let timedOut: Bool
    public let transportError: String?

    public init(
        accountResultJson: String? = nil,
        accountError: String? = nil,
        rateLimitsResultJson: String? = nil,
        rateLimitsError: String? = nil,
        notFound: Bool = false,
        timedOut: Bool = false,
        transportError: String? = nil
    ) {
        self.accountResultJson = accountResultJson
        self.accountError = accountError
        self.rateLimitsResultJson = rateLimitsResultJson
        self.rateLimitsError = rateLimitsError
        self.notFound = notFound
        self.timedOut = timedOut
        self.transportError = transportError
    }
}

public protocol CodexAppServerClient: Sendable {
    func readAccountAndRateLimits(timeout: TimeInterval) async -> CodexRpcExchangeResult
}

public final class StdioCodexAppServerClient: CodexAppServerClient, @unchecked Sendable {
    private let overrideExecutablePath: String?
    private let environment: [String: String]

    public init(
        overrideExecutablePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.overrideExecutablePath = overrideExecutablePath
        self.environment = environment
    }

    public func readAccountAndRateLimits(timeout: TimeInterval) async -> CodexRpcExchangeResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = self.runSync(timeout: timeout)
                continuation.resume(returning: result)
            }
        }
    }

    private func runSync(timeout: TimeInterval) -> CodexRpcExchangeResult {
        guard let executable = ExecutableLocator.findCodexExecutable(
            overridePath: overrideExecutablePath,
            environment: environment
        ) else {
            return CodexRpcExchangeResult(notFound: true, transportError: "未找到 codex 可执行文件")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server"]
        process.environment = ExecutableLocator.enrichedEnvironment(executablePath: executable, base: environment)

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stderrLock = NSLock()
        var stderrLines: [String] = []
        DispatchQueue.global(qos: .utility).async {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            if let text = String(data: data, encoding: .utf8) {
                let lines = text.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                stderrLock.lock()
                stderrLines = Array(lines.prefix(8))
                stderrLock.unlock()
            }
        }

        do {
            try process.run()
        } catch let error as NSError {
            let notFound = error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
            return CodexRpcExchangeResult(notFound: notFound, transportError: error.localizedDescription)
        }

        defer {
            try? stdinPipe.fileHandleForWriting.close()
            SystemProcessRunner.terminateProcess(process)
        }

        let timeoutFlagLock = NSLock()
        var didTimeout = false
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler {
            timeoutFlagLock.lock()
            didTimeout = true
            timeoutFlagLock.unlock()
            SystemProcessRunner.terminateProcess(process)
        }
        timer.resume()
        defer { timer.cancel() }

        func writeLine(_ text: String) {
            if let data = (text + "\n").data(using: .utf8) {
                try? stdinPipe.fileHandleForWriting.write(contentsOf: data)
            }
        }

        let clientVer = AppUpdater.currentVersion()
        let initReq = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"creditshow\",\"version\":\"\(clientVer)\"},\"capabilities\":{\"experimentalApi\":true}}}"
        writeLine(initReq)

        var accountResult: String?
        var accountError: String?
        var rateLimitsResult: String?
        var rateLimitsError: String?
        var initialized = false
        var hasAccountResponse = false
        var hasRateLimitsResponse = false

        var buffer = Data()
        let reader = stdoutPipe.fileHandleForReading
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty {
                break
            }
            buffer.append(chunk)

            var shouldStop = false
            while let newlineIdx = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[..<newlineIdx]
                buffer.removeSubrange(...newlineIdx)

                guard let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      line.hasPrefix("{"),
                      let rawObj = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: []),
                      let root = rawObj as? [String: Any],
                      let idNum = root["id"] as? NSNumber,
                      CFGetTypeID(idNum) != CFBooleanGetTypeID()
                else {
                    continue
                }

                let id = idNum.intValue
                if id == 1 && !initialized {
                    if let initErr = root["error"] {
                        return CodexRpcExchangeResult(transportError: Self.extractRpcError(initErr))
                    }
                    initialized = true
                    writeLine(#"{"jsonrpc":"2.0","method":"initialized","params":{}}"#)
                    writeLine(#"{"jsonrpc":"2.0","id":2,"method":"account/read","params":{"refreshToken":false}}"#)
                    writeLine(#"{"jsonrpc":"2.0","id":3,"method":"account/rateLimits/read"}"#)
                } else if id == 2 {
                    hasAccountResponse = true
                    if let res = root["result"], let jsonStr = JsonObjectHelper.rawJsonString(res) {
                        accountResult = jsonStr
                        if CodexProvider.parseAccountInfo(jsonStr).explicitlySignedOut {
                            shouldStop = true
                            break
                        }
                    } else if let err = root["error"] {
                        accountError = Self.extractRpcError(err)
                    }
                } else if id == 3 {
                    hasRateLimitsResponse = true
                    if let res = root["result"], let jsonStr = JsonObjectHelper.rawJsonString(res) {
                        rateLimitsResult = jsonStr
                    } else if let err = root["error"] {
                        rateLimitsError = Self.extractRpcError(err)
                    }
                }

                if hasAccountResponse && hasRateLimitsResponse {
                    shouldStop = true
                    break
                }
            }

            if shouldStop {
                break
            }
        }

        timeoutFlagLock.lock()
        let timedOut = didTimeout
        timeoutFlagLock.unlock()

        if timedOut && !hasRateLimitsResponse {
            return CodexRpcExchangeResult(
                accountResultJson: accountResult,
                accountError: accountError,
                rateLimitsResultJson: rateLimitsResult,
                rateLimitsError: rateLimitsError,
                timedOut: true
            )
        }

        var transportError: String?
        if !hasRateLimitsResponse {
            stderrLock.lock()
            let errJoined = stderrLines.joined(separator: " | ")
            stderrLock.unlock()
            transportError = errJoined.isEmpty ? "codex app-server 在返回额度前已退出" : errJoined
        }

        return CodexRpcExchangeResult(
            accountResultJson: accountResult,
            accountError: accountError,
            rateLimitsResultJson: rateLimitsResult,
            rateLimitsError: rateLimitsError,
            transportError: transportError
        )
    }

    private static func extractRpcError(_ errorElement: Any) -> String {
        if let dict = errorElement as? [String: Any], let msg = dict["message"] as? String, !msg.isEmpty {
            return msg
        }
        if let str = JsonObjectHelper.rawJsonString(errorElement) {
            return str
        }
        return String(describing: errorElement)
    }
}

public struct CodexAccountInfo: Equatable, Sendable {
    public let authType: String?
    public let stableId: String?
    public let email: String?
    public let planType: String?
    public let explicitlySignedOut: Bool

    public var isNonSubscriptionAuth: Bool {
        guard let authType = authType?.trimmingCharacters(in: .whitespacesAndNewlines), !authType.isEmpty else {
            return false
        }
        return authType.caseInsensitiveCompare("chatgpt") != .orderedSame
    }

    public init(
        authType: String? = nil,
        stableId: String? = nil,
        email: String? = nil,
        planType: String? = nil,
        explicitlySignedOut: Bool = false
    ) {
        self.authType = authType
        self.stableId = stableId
        self.email = email
        self.planType = planType
        self.explicitlySignedOut = explicitlySignedOut
    }
}

public final class CodexProvider: QuotaProvider, @unchecked Sendable {
    public static let defaultSource = "codex app-server"

    private let client: CodexAppServerClient
    private let timeout: TimeInterval
    private let logonSessionProvider: @Sendable () -> String

    public init(
        client: CodexAppServerClient? = nil,
        timeout: TimeInterval = 25,
        logonSessionProvider: @escaping @Sendable () -> String = AccountFingerprint.currentLogonSessionId
    ) {
        self.client = client ?? StdioCodexAppServerClient()
        self.timeout = timeout
        self.logonSessionProvider = logonSessionProvider
    }

    public var service: ServiceId { .codex }
    public var displayName: String { "Codex" }
    public var sourceLabel: String { Self.defaultSource }
    public var isPassiveEventSource: Bool { false }

    public func fetch(nowUtc: Date) async -> ProviderSnapshot {
        let exchange = await client.readAccountAndRateLimits(timeout: timeout)
        return Self.parseExchange(exchange, nowUtc: nowUtc, logonSessionId: logonSessionProvider())
    }

    public static func parseExchange(
        _ exchange: CodexRpcExchangeResult,
        nowUtc: Date,
        logonSessionId: String? = nil
    ) -> ProviderSnapshot {
        let accountInfo = parseAccountInfo(exchange.accountResultJson)

        if exchange.notFound {
            return createStatus(
                state: .unavailable,
                badge: "未安装",
                detail: "未找到 Codex CLI，请确认 codex 已安装并在 PATH 中。",
                accountInfo: accountInfo,
                nowUtc: nowUtc,
                logonSessionId: logonSessionId
            )
        }

        if accountInfo.explicitlySignedOut {
            return createStatus(
                state: .notSignedIn,
                badge: "未登录",
                detail: "Codex 尚未登录，请运行 codex 登录 ChatGPT 订阅账号。",
                accountInfo: CodexAccountInfo(),
                nowUtc: nowUtc,
                logonSessionId: logonSessionId
            )
        }

        if let rateJson = exchange.rateLimitsResultJson, !rateJson.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                return try parseRateLimitsJson(rateJson, accountInfo: accountInfo, capturedAtUtc: nowUtc, logonSessionId: logonSessionId)
            } catch {
                return createStatus(
                    state: .error,
                    badge: "解析失败",
                    detail: "Codex 返回结构无法解析：\(ProviderDiagnostics.sanitizeSummary(error.localizedDescription))",
                    accountInfo: accountInfo,
                    nowUtc: nowUtc,
                    logonSessionId: logonSessionId
                )
            }
        }

        let errorText = exchange.rateLimitsError ?? exchange.accountError ?? exchange.transportError
        if ProviderDiagnostics.looksLikeAuthError(errorText) {
            return createStatus(
                state: .notSignedIn,
                badge: "未登录",
                detail: "Codex 登录状态已失效，请重新登录。",
                accountInfo: CodexAccountInfo(),
                nowUtc: nowUtc,
                logonSessionId: logonSessionId
            )
        }

        if accountInfo.isNonSubscriptionAuth {
            return createStatus(
                state: .unavailable,
                badge: "非订阅登录",
                detail: "当前 Codex 登录方式为 \(accountInfo.authType ?? "")，不提供订阅额度窗口。",
                accountInfo: accountInfo,
                nowUtc: nowUtc,
                logonSessionId: logonSessionId
            )
        }

        if ProviderDiagnostics.looksLikeRateLimit(errorText) {
            let retryAfter = ProviderDiagnostics.tryExtractRetryAfter(errorText, nowUtc: nowUtc) ?? nowUtc.addingTimeInterval(300)
            return createStatus(
                state: .rateLimited,
                badge: "已限流",
                detail: "Codex 查询触发限流：\(ProviderDiagnostics.sanitizeSummary(errorText))",
                accountInfo: accountInfo,
                nowUtc: nowUtc,
                logonSessionId: logonSessionId,
                retryAfterUtc: retryAfter
            )
        }

        if exchange.timedOut {
            return createStatus(
                state: .error,
                badge: "查询超时",
                detail: "Codex app-server 响应超时。",
                accountInfo: accountInfo,
                nowUtc: nowUtc,
                logonSessionId: logonSessionId
            )
        }

        let summary = ProviderDiagnostics.sanitizeSummary(errorText)
        return createStatus(
            state: .error,
            badge: "查询失败",
            detail: summary.isEmpty ? "未能读取 Codex 额度。" : summary,
            accountInfo: accountInfo,
            nowUtc: nowUtc,
            logonSessionId: logonSessionId
        )
    }

    public static func parseRateLimitsJson(
        _ rateLimitsResultJson: String,
        accountInfo: CodexAccountInfo? = nil,
        capturedAtUtc: Date = Date(),
        logonSessionId: String? = nil
    ) throws -> ProviderSnapshot {
        let acct = accountInfo ?? CodexAccountInfo()
        guard let root = try JSONSerialization.jsonObject(with: Data(rateLimitsResultJson.utf8), options: []) as? [String: Any] else {
            throw NSError(domain: "CodexProvider", code: 1, userInfo: [NSLocalizedDescriptionKey: "Root is not a JSON object"])
        }

        let responseAccountId = JsonObjectHelper.string(root, keys: ["accountId"])
        let accountKey = computeAccountKey(acct, responseAccountId: responseAccountId)
        let isAccountConfirmed = accountKey != nil && !accountKey!.isEmpty
        let ordinaryUsageAllowed = JsonObjectHelper.bool(root, keys: ["ordinaryUsageAllowed"])

        var selectedBucket: [String: Any]?
        var planLabel = acct.planType

        if let byLimitId = root["rateLimitsByLimitId"] as? [String: Any] {
            for (name, value) in byLimitId {
                guard let bucket = value as? [String: Any] else { continue }
                let innerLimitId = JsonObjectHelper.string(bucket, keys: ["limitId"])
                if name.caseInsensitiveCompare("codex") == .orderedSame
                    || innerLimitId?.caseInsensitiveCompare("codex") == .orderedSame
                {
                    selectedBucket = bucket
                    break
                }
            }
        }

        if selectedBucket == nil, let legacyBucket = root["rateLimits"] as? [String: Any] {
            selectedBucket = legacyBucket
        }

        var groups: [QuotaGroupSnapshot] = []
        var reachedType: String?

        if let bucket = selectedBucket {
            planLabel = planLabel ?? JsonObjectHelper.string(bucket, keys: ["planType"])
            reachedType = JsonObjectHelper.string(bucket, keys: ["rateLimitReachedType"])
            let windows = parseBucketWindows(bucket)
            groups.append(QuotaGroupSnapshot(
                id: JsonObjectHelper.string(bucket, keys: ["limitId"]) ?? "codex",
                name: nil,
                windows: windows
            ))
        } else if let fallbackMap = root["rateLimitsByLimitId"] as? [String: Any] {
            for name in fallbackMap.keys.sorted() {
                guard let bucket = fallbackMap[name] as? [String: Any] else { continue }
                let windows = parseBucketWindows(bucket)
                guard !windows.isEmpty else { continue }
                planLabel = planLabel ?? JsonObjectHelper.string(bucket, keys: ["planType"])
                groups.append(QuotaGroupSnapshot(
                    id: name,
                    name: JsonObjectHelper.string(bucket, keys: ["limitName"]) ?? name,
                    windows: windows
                ))
            }
        }

        let hasData = groups.contains { !$0.windows.isEmpty }
        var detail: String?
        if ordinaryUsageAllowed == false {
            if let reached = reachedType?.trimmingCharacters(in: .whitespacesAndNewlines), !reached.isEmpty {
                detail = "服务端标记当前常规订阅额度已受限（\(reached)）。"
            } else {
                detail = "服务端标记当前常规订阅额度已受限。"
            }
        } else if !hasData {
            detail = "Codex 未返回可用额度窗口。"
        }

        return ProviderSnapshot(
            service: .codex,
            displayName: "Codex",
            sourceLabel: defaultSource,
            state: .ok,
            isPassiveEventSource: false,
            isStale: false,
            statusBadge: hasData ? nil : "无窗口",
            detailMessage: detail,
            accountKey: accountKey,
            isAccountConfirmed: isAccountConfirmed,
            logonSessionId: logonSessionId,
            planLabel: formatPlan(planLabel),
            capturedAtUtc: capturedAtUtc,
            lastAttemptAtUtc: capturedAtUtc,
            groups: groups
        )
    }

    public static func parseAccountInfo(_ accountResultJson: String?) -> CodexAccountInfo {
        guard let raw = accountResultJson, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let root = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: []) as? [String: Any]
        else {
            return CodexAccountInfo()
        }

        let requiresAuth = JsonObjectHelper.bool(root, keys: ["requiresOpenaiAuth"]) == true
        let rootAccountId = JsonObjectHelper.string(root, keys: ["accountId"])
        let userId = JsonObjectHelper.string(root, keys: ["userId"])
        let workspaceAccountId: String? = (root["workspaceRouting"] as? [String: Any])
            .flatMap { JsonObjectHelper.string($0, keys: ["chatgptAccountId"]) }

        guard let account = root["account"] as? [String: Any] else {
            return CodexAccountInfo(explicitlySignedOut: requiresAuth)
        }

        let type = JsonObjectHelper.string(account, keys: ["type"])
        let accountId = JsonObjectHelper.string(account, keys: ["accountId", "id", "userId"])
        let email = JsonObjectHelper.string(account, keys: ["email"])
        let planType = JsonObjectHelper.string(account, keys: ["planType"])
        return CodexAccountInfo(
            authType: type,
            stableId: workspaceAccountId ?? rootAccountId ?? accountId ?? userId,
            email: email,
            planType: planType,
            explicitlySignedOut: false
        )
    }

    private static func parseBucketWindows(_ bucket: [String: Any]) -> [QuotaWindowSnapshot] {
        var windows: [QuotaWindowSnapshot] = []
        for slotName in ["primary", "secondary"] {
            guard let slot = bucket[slotName] as? [String: Any],
                  let window = parseWindow(slot, slotName: slotName)
            else {
                continue
            }
            windows.append(window)
        }
        return windows
    }

    private static func parseWindow(_ slot: [String: Any], slotName: String) -> QuotaWindowSnapshot? {
        let usedPercent = JsonObjectHelper.double(slot, keys: ["usedPercent", "used_percent", "usedPercentage", "used_percentage"])
        let remainingPercent = JsonObjectHelper.double(slot, keys: ["remainingPercent", "remaining_percent", "remainingPercentage", "remaining_percentage"])
        guard usedPercent != nil || remainingPercent != nil else {
            return nil
        }

        let resolvedRemaining: Double
        if let rem = remainingPercent {
            resolvedRemaining = QuotaMath.remainingFromRemainingPercent(rem)
        } else {
            resolvedRemaining = QuotaMath.remainingFromUsedPercent(usedPercent!)
        }

        var durationMins = JsonObjectHelper.int64(slot, keys: ["windowDurationMins", "window_duration_mins", "durationMinutes", "duration_minutes"])
        if durationMins == nil, let seconds = JsonObjectHelper.int64(slot, keys: ["windowDurationSecs", "window_duration_secs", "limit_window_seconds"]), seconds > 0 {
            durationMins = Int64((Double(seconds) / 60.0).rounded(.toNearestOrAwayFromZero))
        }

        let validDuration = (durationMins != nil && durationMins! > 0) ? durationMins : nil
        let kind: QuotaWindowKind = validDuration != nil ? QuotaMath.classifyDurationMinutes(validDuration) : .custom
        let customLabel: String? = kind == .custom
            ? (validDuration != nil ? QuotaMath.formatDurationPeriod(durationMinutes: validDuration, customLabel: nil) : "未标明周期")
            : nil

        let resetsAt = JsonObjectHelper.timestamp(slot, keys: ["resetsAt", "resets_at"])
        let isExhausted = usedPercent != nil ? usedPercent! >= 100.0 : resolvedRemaining <= 0.0

        return QuotaWindowSnapshot(
            windowKind: kind,
            durationMinutes: validDuration,
            customLabel: customLabel,
            valueKind: .percentage,
            remainingPercent: resolvedRemaining,
            resetsAtUtc: resetsAt,
            isExhausted: isExhausted,
            rawId: slotName
        )
    }

    private static func createStatus(
        state: ProviderState,
        badge: String,
        detail: String,
        accountInfo: CodexAccountInfo,
        nowUtc: Date,
        logonSessionId: String?,
        retryAfterUtc: Date? = nil
    ) -> ProviderSnapshot {
        let accountKey = state == .notSignedIn ? nil : computeAccountKey(accountInfo)
        return ProviderSnapshot(
            service: .codex,
            displayName: "Codex",
            sourceLabel: defaultSource,
            state: state,
            isPassiveEventSource: false,
            isStale: false,
            statusBadge: badge,
            detailMessage: detail,
            accountKey: accountKey,
            isAccountConfirmed: accountKey != nil && !accountKey!.isEmpty,
            logonSessionId: logonSessionId,
            planLabel: formatPlan(accountInfo.planType),
            capturedAtUtc: nil,
            lastAttemptAtUtc: nowUtc,
            retryAfterUtc: retryAfterUtc,
            groups: []
        )
    }

    private static func formatPlan(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.caseInsensitiveCompare("unknown") != .orderedSame
        else {
            return nil
        }
        return trimmed
    }

    private static func computeAccountKey(_ acct: CodexAccountInfo, responseAccountId: String? = nil) -> String? {
        AccountFingerprint.computeScoped("codex", [acct.stableId, acct.email])
            ?? AccountFingerprint.computeScoped("codex", [responseAccountId])
    }
}
