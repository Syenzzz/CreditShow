import Foundation

public final class AntigravityProvider: QuotaProvider, @unchecked Sendable {
    public static let defaultSource = "agy usage --json"
    public static let macOsInstallCommand = "curl -fsSL https://antigravity.google/cli/install.sh | bash"
    public static let officialInstallDocsUrl = "https://antigravity.google/docs/getting-started?tab=cli#setup"

    private let processRunner: ProcessRunning
    private let overrideExecutablePath: String?
    private let timeout: TimeInterval
    private let logonSessionProvider: @Sendable () -> String
    private let desktopAppDetector: @Sendable () -> Bool

    public init(
        processRunner: ProcessRunning? = nil,
        overrideExecutablePath: String? = nil,
        timeout: TimeInterval = 25,
        logonSessionProvider: @escaping @Sendable () -> String = AccountFingerprint.currentLogonSessionId,
        desktopAppDetector: @escaping @Sendable () -> Bool = { ExecutableLocator.isAntigravityDesktopAppInstalled() }
    ) {
        self.processRunner = processRunner ?? SystemProcessRunner()
        self.overrideExecutablePath = overrideExecutablePath
        self.timeout = timeout
        self.logonSessionProvider = logonSessionProvider
        self.desktopAppDetector = desktopAppDetector
    }

    public var service: ServiceId { .antigravity }
    public var displayName: String { "Antigravity" }
    public var sourceLabel: String { Self.defaultSource }
    public var isPassiveEventSource: Bool { false }

    public func fetch(nowUtc: Date) async -> ProviderSnapshot {
        guard let executable = ExecutableLocator.findAgyExecutable(overridePath: overrideExecutablePath) else {
            return Self.createMissingCliStatus(
                nowUtc: nowUtc,
                logonSessionId: logonSessionProvider(),
                desktopAppInstalled: desktopAppDetector()
            )
        }

        let result = await processRunner.run(fileName: executable, arguments: ["usage", "--json"], timeout: timeout)
        return Self.parseProcessResult(
            result,
            nowUtc: nowUtc,
            logonSessionId: logonSessionProvider(),
            desktopAppInstalled: desktopAppDetector()
        )
    }

    public static func parseProcessResult(
        _ result: ProcessRunResult,
        nowUtc: Date,
        logonSessionId: String? = nil,
        desktopAppInstalled: Bool = false
    ) -> ProviderSnapshot {
        if result.notFound {
            return createMissingCliStatus(nowUtc: nowUtc, logonSessionId: logonSessionId, desktopAppInstalled: desktopAppInstalled)
        }

        let combinedError = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? result.stdout : result.stderr
        if result.timedOut {
            return createStatus(state: .error, badge: "查询超时", detail: "agy usage --json 响应超时。", nowUtc: nowUtc, logonSessionId: logonSessionId)
        }

        if let jsonSlice = extractJsonObject(result.stdout) {
            do {
                return try parseUsageJson(jsonSlice, capturedAtUtc: nowUtc, logonSessionId: logonSessionId)
            } catch {
                if result.exitCode == 0 {
                    return createStatus(
                        state: .error,
                        badge: "解析失败",
                        detail: "agy usage 输出无法解析：\(ProviderDiagnostics.sanitizeSummary(error.localizedDescription))",
                        nowUtc: nowUtc,
                        logonSessionId: logonSessionId
                    )
                }
            }
        }

        let fallbackError = combinedError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? result.startError : combinedError
        return classifyFailure(fallbackError, nowUtc: nowUtc, logonSessionId: logonSessionId)
    }

    public static func parseUsageJson(
        _ json: String,
        capturedAtUtc: Date,
        logonSessionId: String? = nil
    ) throws -> ProviderSnapshot {
        guard let root = try JSONSerialization.jsonObject(with: Data(json.utf8), options: []) as? [String: Any] else {
            throw NSError(domain: "AntigravityProvider", code: 1, userInfo: [NSLocalizedDescriptionKey: "Root is not a JSON object"])
        }

        let status = JsonObjectHelper.string(root, keys: ["status"])
        let topError = extractErrorMessage(root)
        let badStatus = status != nil
            && status!.caseInsensitiveCompare("SUCCESS") != .orderedSame
            && status!.caseInsensitiveCompare("OK") != .orderedSame
        if badStatus || (topError != nil && !topError!.isEmpty) {
            let errMsg = topError ?? JsonObjectHelper.string(root, keys: ["response"]) ?? "agy usage 返回状态 \(status ?? "")"
            return classifyFailure(errMsg, nowUtc: capturedAtUtc, logonSessionId: logonSessionId)
        }

        var payload = root
        if let cmd = root["command"] as? [String: Any], let cmdData = cmd["data"] as? [String: Any] {
            payload = cmdData
        } else if let dataObj = root["data"] as? [String: Any] {
            payload = dataObj
        }

        let accountKey = extractAccountKey(root: root, payload: payload)
        let isAccountConfirmed = accountKey != nil && !accountKey!.isEmpty
        var planLabel = JsonObjectHelper.string(payload, keys: ["plan", "plan_name", "planType", "tier"])
            ?? JsonObjectHelper.string(root, keys: ["plan", "plan_name", "tier"])
        if planLabel?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("unknown") == .orderedSame {
            planLabel = nil
        }

        var groups: [QuotaGroupSnapshot] = []
        if let groupsArr = JsonObjectHelper.array(payload, keys: ["groups", "model_groups", "modelGroups"]) {
            groups.append(contentsOf: parseGroupsArray(groupsArr))
        } else if let modelsArr = JsonObjectHelper.array(payload, keys: ["models", "quotas"]) {
            groups.append(contentsOf: parseFlatModelsArray(modelsArr))
        } else if let bucketsArr = JsonObjectHelper.array(payload, keys: ["buckets", "windows", "limits"]) {
            let windows = deduplicateWindows(parseBucketsArray(bucketsArr))
            if !windows.isEmpty {
                groups.append(QuotaGroupSnapshot(id: "default", name: nil, windows: windows))
            }
        }

        groups = deduplicateSharedGroups(groups)
        let hasData = groups.contains { !$0.windows.isEmpty }
        return ProviderSnapshot(
            service: .antigravity,
            displayName: "Antigravity",
            sourceLabel: defaultSource,
            state: .ok,
            isPassiveEventSource: false,
            isStale: false,
            statusBadge: hasData ? nil : "无窗口",
            detailMessage: hasData ? nil : "agy usage --json 未返回额度分组。",
            accountKey: accountKey,
            isAccountConfirmed: isAccountConfirmed,
            logonSessionId: logonSessionId,
            planLabel: planLabel,
            capturedAtUtc: capturedAtUtc,
            lastAttemptAtUtc: capturedAtUtc,
            groups: groups
        )
    }

    private static func parseGroupsArray(_ groupsArr: [Any]) -> [QuotaGroupSnapshot] {
        var list: [QuotaGroupSnapshot] = []
        for (idx, item) in groupsArr.enumerated() {
            guard let groupEl = item as? [String: Any] else { continue }
            let name = JsonObjectHelper.string(groupEl, keys: ["name", "display_name", "displayName", "label", "title", "id"])
                ?? "模型组 \(idx + 1)"
            let id = JsonObjectHelper.string(groupEl, keys: ["id", "group_id", "groupId", "pool_id", "poolId"]) ?? name
            var description = JsonObjectHelper.string(groupEl, keys: ["description"])
            if (description == nil || description!.isEmpty), let memberModels = JsonObjectHelper.array(groupEl, keys: ["models"]) {
                let modelNames = memberModels.compactMap { entry -> String? in
                    if let s = entry as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return s
                    }
                    if let dict = entry as? [String: Any] {
                        return JsonObjectHelper.string(dict, keys: ["name", "display_name", "id"])
                    }
                    return nil
                }
                if !modelNames.isEmpty {
                    description = modelNames.joined(separator: "、")
                }
            }

            var windows: [QuotaWindowSnapshot] = []
            if let bucketsArr = JsonObjectHelper.array(groupEl, keys: ["buckets", "windows", "limits", "quotas"]) {
                windows.append(contentsOf: parseBucketsArray(bucketsArr))
            } else if let single = parseBucketObject(groupEl, fallbackId: id) {
                windows.append(single)
            }

            windows = deduplicateWindows(windows)
            guard !windows.isEmpty else { continue }

            list.append(QuotaGroupSnapshot(
                id: id,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                description: description?.trimmingCharacters(in: .whitespacesAndNewlines),
                windows: windows
            ))
        }
        return list
    }

    private static func parseFlatModelsArray(_ modelsArr: [Any]) -> [QuotaGroupSnapshot] {
        struct Entry {
            var name: String
            var models: [String]
            var windows: [QuotaWindowSnapshot]
        }

        var grouped: [String: Entry] = [:]
        var order: [String] = []

        for (idx, rawItem) in modelsArr.enumerated() {
            guard let item = rawItem as? [String: Any] else { continue }
            let modelName = JsonObjectHelper.string(item, keys: ["display_name", "displayName", "name", "model", "id"]) ?? "模型 \(idx + 1)"
            let poolKey = JsonObjectHelper.string(item, keys: ["pool_id", "poolId", "quota_id", "quotaId", "group_id", "groupId", "shared_pool"])
            let groupName = JsonObjectHelper.string(item, keys: ["group_name", "groupName", "group"])

            var windows: [QuotaWindowSnapshot] = []
            if let bucketsArr = JsonObjectHelper.array(item, keys: ["buckets", "windows", "limits"]) {
                windows.append(contentsOf: parseBucketsArray(bucketsArr))
            } else if let single = parseBucketObject(item, fallbackId: modelName) {
                windows.append(single)
            }

            windows = deduplicateWindows(windows)
            guard !windows.isEmpty else { continue }

            let key = (poolKey ?? groupName ?? "model:\(modelName)").lowercased()
            if grouped[key] == nil {
                grouped[key] = Entry(name: groupName ?? modelName, models: [], windows: [])
                order.append(key)
            }

            if !grouped[key]!.models.contains(where: { $0.caseInsensitiveCompare(modelName) == .orderedSame }) {
                grouped[key]!.models.append(modelName)
            }
            grouped[key]!.windows.append(contentsOf: windows)
        }

        return order.compactMap { key in
            guard let entry = grouped[key] else { return nil }
            var displayName = entry.name
            let desc = entry.models.count > 1 ? entry.models.joined(separator: "、") : nil
            if entry.models.count > 1 && entry.name.caseInsensitiveCompare(entry.models[0]) == .orderedSame {
                displayName = entry.models.joined(separator: " / ")
            }
            return QuotaGroupSnapshot(
                id: key,
                name: displayName,
                description: desc,
                windows: deduplicateWindows(entry.windows)
            )
        }
    }

    private static func parseBucketsArray(_ bucketsArr: [Any]) -> [QuotaWindowSnapshot] {
        var list: [QuotaWindowSnapshot] = []
        for (idx, item) in bucketsArr.enumerated() {
            guard let bucketEl = item as? [String: Any],
                  let window = parseBucketObject(bucketEl, fallbackId: "bucket-\(idx + 1)")
            else {
                continue
            }
            list.append(window)
        }
        return list
    }

    private static func parseBucketObject(_ el: [String: Any], fallbackId: String) -> QuotaWindowSnapshot? {
        let rawId = JsonObjectHelper.string(el, keys: ["pool_id", "poolId", "shared_limit_id", "sharedLimitId", "quota_id", "quotaId", "id"]) ?? fallbackId
        let windowToken = JsonObjectHelper.string(el, keys: ["window", "period", "interval", "cycle"])
        let name = JsonObjectHelper.string(el, keys: ["name", "display_name", "displayName", "label"])
        var explicitMins = JsonObjectHelper.int64(el, keys: ["window_duration_mins", "windowDurationMins", "duration_minutes", "durationMinutes"])
        if explicitMins == nil, let secs = JsonObjectHelper.int64(el, keys: ["window_seconds", "windowSeconds", "duration_seconds", "durationSeconds"]), secs > 0 {
            explicitMins = Int64((Double(secs) / 60.0).rounded(.toNearestOrAwayFromZero))
        }

        let classified = QuotaMath.classifyWindowDescriptor(
            explicitMinutes: explicitMins,
            windowToken: windowToken,
            idOrName: "\(rawId) \(name ?? "")"
        )
        let resetsAt = JsonObjectHelper.timestamp(el, keys: ["reset_time", "resetTime", "resets_at", "resetsAt", "refresh_time", "refreshTime"])

        let remainingFraction = JsonObjectHelper.double(el, keys: ["remaining_fraction", "remainingFraction"])
        let usedFraction = JsonObjectHelper.double(el, keys: ["used_fraction", "usedFraction"])
        let remainingPercent = JsonObjectHelper.double(el, keys: ["remaining_percent", "remainingPercent", "remaining_percentage", "remainingPercentage"])
        let usedPercent = JsonObjectHelper.double(el, keys: ["used_percent", "usedPercent", "used_percentage", "usedPercentage"])

        if remainingFraction != nil || usedFraction != nil || remainingPercent != nil || usedPercent != nil {
            let pct: Double
            let exhausted: Bool
            if let rf = remainingFraction {
                pct = QuotaMath.remainingFromFraction(rf)
                exhausted = rf <= 0.0
            } else if let uf = usedFraction {
                pct = QuotaMath.remainingFromUsedFraction(uf)
                exhausted = uf >= 1.0
            } else if let rp = remainingPercent {
                pct = QuotaMath.remainingFromRemainingPercent(rp)
                exhausted = rp <= 0.0
            } else {
                pct = QuotaMath.remainingFromUsedPercent(usedPercent!)
                exhausted = usedPercent! >= 100.0
            }

            return QuotaWindowSnapshot(
                windowKind: classified.kind,
                durationMinutes: classified.durationMinutes,
                customLabel: classified.customLabel,
                valueKind: .percentage,
                remainingPercent: pct,
                resetsAtUtc: resetsAt,
                isExhausted: exhausted,
                rawId: rawId
            )
        }

        let unit = JsonObjectHelper.string(el, keys: ["unit"])
        var remainingCount = JsonObjectHelper.int64(el, keys: ["remaining_count", "remainingCount", "remaining_requests", "remainingRequests", "remaining_messages", "remainingMessages", "remaining"])
        let totalCount = JsonObjectHelper.int64(el, keys: ["total_count", "totalCount", "limit", "max", "total", "quota"])
        let usedCount = JsonObjectHelper.int64(el, keys: ["used_count", "usedCount", "used_requests", "usedRequests", "used"])

        if unit?.caseInsensitiveCompare("percent") == .orderedSame || unit == "%" {
            let remNum = JsonObjectHelper.double(el, keys: ["remaining"])
            let usedNum = JsonObjectHelper.double(el, keys: ["used"])
            if remNum != nil || usedNum != nil {
                let pct = remNum != nil
                    ? QuotaMath.remainingFromRemainingPercent(remNum!)
                    : QuotaMath.remainingFromUsedPercent(usedNum!)
                return QuotaWindowSnapshot(
                    windowKind: classified.kind,
                    durationMinutes: classified.durationMinutes,
                    customLabel: classified.customLabel,
                    valueKind: .percentage,
                    remainingPercent: pct,
                    resetsAtUtc: resetsAt,
                    isExhausted: pct <= 0.0,
                    rawId: rawId
                )
            }
        }

        if remainingCount == nil, let total = totalCount, let used = usedCount {
            remainingCount = max(0, total - used)
        }

        if let remCount = remainingCount {
            let clamped = max(0, remCount)
            return QuotaWindowSnapshot(
                windowKind: classified.kind,
                durationMinutes: classified.durationMinutes,
                customLabel: classified.customLabel,
                valueKind: .count,
                remainingCount: clamped,
                totalCount: (totalCount != nil && totalCount! > 0) ? totalCount : nil,
                countUnit: unit,
                resetsAtUtc: resetsAt,
                isExhausted: clamped == 0,
                rawId: rawId
            )
        }

        if JsonObjectHelper.bool(el, keys: ["exhausted", "is_exhausted", "depleted"]) == true {
            return QuotaWindowSnapshot(
                windowKind: classified.kind,
                durationMinutes: classified.durationMinutes,
                customLabel: classified.customLabel,
                valueKind: .percentage,
                remainingPercent: 0,
                resetsAtUtc: resetsAt,
                isExhausted: true,
                rawId: rawId
            )
        }

        return nil
    }

    private static func deduplicateWindows(_ windows: [QuotaWindowSnapshot]) -> [QuotaWindowSnapshot] {
        var seenIds = Set<String>()
        var seenSignatures = Set<String>()
        var deduped: [QuotaWindowSnapshot] = []

        for w in windows {
            if let rawId = w.rawId, !rawId.isEmpty, !rawId.hasPrefix("bucket-") {
                if !seenIds.insert(rawId.lowercased()).inserted {
                    continue
                }
            }
            let sig = buildWindowSignature(w).lowercased()
            if !seenSignatures.insert(sig).inserted {
                continue
            }
            deduped.append(w)
        }
        return deduped
    }

    private static func deduplicateSharedGroups(_ groups: [QuotaGroupSnapshot]) -> [QuotaGroupSnapshot] {
        var byKey: [String: QuotaGroupSnapshot] = [:]
        var ordered: [String] = []

        for g in groups {
            let hasExplicitIds = !g.windows.isEmpty && g.windows.allSatisfy { w in
                guard let id = w.rawId, !id.isEmpty else { return false }
                return !id.hasPrefix("bucket-")
            }
            let key: String
            if hasExplicitIds {
                let ids = g.windows.compactMap { $0.rawId?.lowercased() }.sorted()
                key = "buckets:\(ids.joined(separator: "|"))"
            } else {
                key = "id:\(g.id.lowercased())"
            }

            if var existing = byKey[key] {
                if let name = g.name, !name.isEmpty, existing.name?.caseInsensitiveCompare(name) != .orderedSame {
                    existing.name = (existing.name == nil || existing.name!.isEmpty) ? name : "\(existing.name!) / \(name)"
                    existing.windows = deduplicateWindows(existing.windows + g.windows)
                    byKey[key] = existing
                }
            } else {
                byKey[key] = g
                ordered.append(key)
            }
        }

        return ordered.compactMap { byKey[$0] }
    }

    private static func buildWindowSignature(_ w: QuotaWindowSnapshot) -> String {
        let val: String
        if w.valueKind == .percentage {
            val = w.remainingPercent != nil ? String(format: "%.2f", w.remainingPercent!) : "null"
        } else {
            let rem = w.remainingCount != nil ? String(w.remainingCount!) : "null"
            let tot = w.totalCount != nil ? String(w.totalCount!) : "null"
            val = "\(rem)/\(tot)/\(QuotaMath.normalizeCountUnit(w.countUnit))"
        }
        let reset = w.resetsAtUtc != nil ? String(Int64(w.resetsAtUtc!.timeIntervalSince1970)) : "none"
        let dur = w.durationMinutes != nil ? String(w.durationMinutes!) : "none"
        return "\(w.windowKind.rawValue)|\(dur)|\(w.customLabel ?? "")|\(w.valueKind.rawValue)|\(val)|\(reset)"
    }

    private static func classifyFailure(_ rawError: String?, nowUtc: Date, logonSessionId: String?) -> ProviderSnapshot {
        let summary = ProviderDiagnostics.sanitizeSummary(rawError)
        let lower = summary.lowercased()
        if ProviderDiagnostics.looksLikeAuthError(summary) {
            return createStatus(state: .notSignedIn, badge: "未登录", detail: "Antigravity CLI 尚未登录，请在终端运行 agy 完成登录。", nowUtc: nowUtc, logonSessionId: logonSessionId)
        }
        if lower.contains("api key") || lower.contains("apikey") {
            return createStatus(state: .unavailable, badge: "不适用", detail: "Gemini API Key 登录不支持 agy usage 订阅额度查询。", nowUtc: nowUtc, logonSessionId: logonSessionId)
        }
        if ProviderDiagnostics.looksLikeRateLimit(summary) {
            let retryAfter = ProviderDiagnostics.tryExtractRetryAfter(summary, nowUtc: nowUtc) ?? nowUtc.addingTimeInterval(300)
            return createStatus(
                state: .rateLimited,
                badge: "已限流",
                detail: summary.isEmpty ? "Antigravity 查询触发限流。" : summary,
                nowUtc: nowUtc,
                logonSessionId: logonSessionId,
                retryAfterUtc: retryAfter
            )
        }
        return createStatus(
            state: .error,
            badge: "查询失败",
            detail: summary.isEmpty ? "未能读取 Antigravity 额度。" : summary,
            nowUtc: nowUtc,
            logonSessionId: logonSessionId
        )
    }

    private static func createMissingCliStatus(nowUtc: Date, logonSessionId: String?, desktopAppInstalled: Bool) -> ProviderSnapshot {
        let detail = desktopAppInstalled
            ? "桌面端未内置额度接口，请补装 agy CLI（与 App 共享登录与额度）。"
            : "未找到 agy CLI，安装后即可读取 Antigravity 额度。"
        return createStatus(state: .unavailable, badge: "未安装", detail: detail, nowUtc: nowUtc, logonSessionId: logonSessionId)
    }

    private static func createStatus(
        state: ProviderState,
        badge: String,
        detail: String,
        nowUtc: Date,
        logonSessionId: String?,
        retryAfterUtc: Date? = nil
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            service: .antigravity,
            displayName: "Antigravity",
            sourceLabel: defaultSource,
            state: state,
            isPassiveEventSource: false,
            isStale: false,
            statusBadge: badge,
            detailMessage: detail,
            accountKey: nil,
            isAccountConfirmed: false,
            logonSessionId: logonSessionId,
            capturedAtUtc: nil,
            lastAttemptAtUtc: nowUtc,
            retryAfterUtc: retryAfterUtc,
            groups: []
        )
    }

    private static func extractAccountKey(root: [String: Any], payload: [String: Any]) -> String? {
        var candidates: [String?] = [
            JsonObjectHelper.string(payload, keys: ["account_id", "accountId", "user_id", "userId", "email"]),
            JsonObjectHelper.string(root, keys: ["account_id", "accountId", "user_id", "userId", "email"])
        ]
        for container in [payload, root] {
            if let acct = container["account"] as? [String: Any] {
                candidates.append(JsonObjectHelper.string(acct, keys: ["id", "account_id", "user_id", "email"]))
            }
        }
        var seen = Set<String>()
        let unique = candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        guard !unique.isEmpty else { return nil }
        return AccountFingerprint.compute(["antigravity"] + unique)
    }

    private static func extractErrorMessage(_ root: [String: Any]) -> String? {
        guard let err = root["error"], !(err is NSNull) else { return nil }
        if let str = err as? String { return str }
        if let dict = err as? [String: Any] {
            return JsonObjectHelper.string(dict, keys: ["message", "detail", "error"]) ?? JsonObjectHelper.rawJsonString(dict)
        }
        return String(describing: err)
    }

    private static func extractJsonObject(_ stdout: String) -> String? {
        guard let start = stdout.firstIndex(of: "{"),
              let end = stdout.lastIndex(of: "}"),
              end > start
        else {
            return nil
        }
        return String(stdout[start...end])
    }
}
