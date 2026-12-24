import Foundation

public enum QuotaMath {
    public static let fiveHourMinutes: Int64 = 300
    public static let sevenDayMinutes: Int64 = 10080

    private static let minValidResetUtc = Date(timeIntervalSince1970: 31_536_000) // 1971-01-01T00:00:00Z
    private static let durationRegex: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: #"^(\d+)\s*(m|min|mins|minute|minutes|h|hr|hrs|hour|hours|d|day|days|w|wk|wks|week|weeks)$"#,
            options: [.caseInsensitive]
        )
    }()

    public static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.min(upper, Swift.max(lower, value))
    }

    public static func classifyColorBand(fraction: Double) -> QuotaColorBand {
        guard fraction.isFinite else { return .normal }
        let pct = clamp(fraction, min: 0.0, max: 1.0) * 100.0
        let rounded = Int(pct.rounded(.toNearestOrAwayFromZero))
        if rounded >= 50 {
            return .normal
        }
        return rounded >= 25 ? .warning : .low
    }

    public static func remainingFromUsedPercent(_ usedPercent: Double) -> Double {
        guard usedPercent.isFinite else { return 0 }
        return clamp(100.0 - usedPercent, min: 0.0, max: 100.0)
    }

    public static func remainingFromRemainingPercent(_ remainingPercent: Double) -> Double {
        guard remainingPercent.isFinite else { return 0 }
        return clamp(remainingPercent, min: 0.0, max: 100.0)
    }

    public static func remainingFromFraction(_ remainingFraction: Double) -> Double {
        guard remainingFraction.isFinite else { return 0 }
        return clamp(remainingFraction * 100.0, min: 0.0, max: 100.0)
    }

    public static func remainingFromUsedFraction(_ usedFraction: Double) -> Double {
        guard usedFraction.isFinite else { return 0 }
        return clamp((1.0 - usedFraction) * 100.0, min: 0.0, max: 100.0)
    }

    public static func classifyDurationMinutes(_ minutes: Int64?) -> QuotaWindowKind {
        switch minutes {
        case fiveHourMinutes:
            return .fiveHour
        case sevenDayMinutes:
            return .sevenDay
        default:
            return .custom
        }
    }

    public static func classifyWindowDescriptor(
        explicitMinutes: Int64?,
        windowToken: String?,
        idOrName: String?
    ) -> (kind: QuotaWindowKind, durationMinutes: Int64?, customLabel: String?) {
        if let mins = explicitMinutes, mins > 0 {
            let kind = classifyDurationMinutes(mins)
            let customLabel = kind == .custom ? formatDurationPeriod(durationMinutes: mins, customLabel: nil) : nil
            return (kind, mins, customLabel)
        }

        let normalized = (windowToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let matched = matchKnownWindow(normalized) {
            return matched
        }

        let fallback = (idOrName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if fallback.contains("five_hour") || fallback.contains("five-hour") || fallback.contains("five hour")
            || fallback.contains("5h") || fallback.contains("5_hour") || fallback.contains("5-hour")
        {
            return (.fiveHour, fiveHourMinutes, nil)
        }

        if fallback.contains("seven_day") || fallback.contains("seven-day") || fallback.contains("seven day")
            || fallback.contains("7d") || fallback.contains("7_day") || fallback.contains("7-day") || fallback.contains("weekly")
        {
            return (.sevenDay, sevenDayMinutes, nil)
        }

        if fallback.contains("daily") || fallback.contains("24h") || fallback.contains("1d") {
            return (.custom, 1440, "1 天")
        }

        if fallback.contains("monthly") || fallback.contains("30d") {
            return (.custom, 43200, "30 天")
        }

        let trimmedToken = windowToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedName = idOrName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = !trimmedToken.isEmpty ? trimmedToken : (!trimmedName.isEmpty ? trimmedName : "未标明周期")
        return (.custom, nil, label)
    }

    private static func matchKnownWindow(_ normalized: String) -> (QuotaWindowKind, Int64?, String?)? {
        guard !normalized.isEmpty else { return nil }

        switch normalized {
        case "5h", "5hr", "5hrs", "5_hour", "5-hour", "5 hour", "5 hours", "five_hour", "five-hour", "five hour", "session":
            return (.fiveHour, fiveHourMinutes, nil)
        case "7d", "7_day", "7-day", "7 day", "7 days", "seven_day", "seven-day", "seven day", "week", "weekly", "1w":
            return (.sevenDay, sevenDayMinutes, nil)
        case "day", "daily", "24h", "1d":
            return (.custom, 1440, "1 天")
        case "hour", "hourly", "1h":
            return (.custom, 60, "1 小时")
        case "month", "monthly", "30d":
            return (.custom, 43200, "30 天")
        default:
            break
        }

        let ns = normalized as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = durationRegex.firstMatch(in: normalized, options: [], range: range),
              let value = Int64(ns.substring(with: match.range(at: 1))),
              value > 0
        else {
            return nil
        }

        let unit = ns.substring(with: match.range(at: 2)).lowercased()
        let mins: Int64
        switch unit.first {
        case "m": mins = value
        case "h": mins = value * 60
        case "d": mins = value * 1440
        case "w": mins = value * 10080
        default: mins = 0
        }

        guard mins > 0 else { return nil }
        let kind = classifyDurationMinutes(mins)
        let customLabel = kind == .custom ? formatDurationPeriod(durationMinutes: mins, customLabel: nil) : nil
        return (kind, mins, customLabel)
    }

    public static func formatDurationPeriod(durationMinutes: Int64?, customLabel: String?) -> String {
        if let mins = durationMinutes, mins > 0 {
            if mins % 1440 == 0 {
                return "\(mins / 1440) 天"
            }
            if mins % 60 == 0 {
                return "\(mins / 60) 小时"
            }
            return "\(mins) 分钟"
        }

        let trimmed = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "未标明周期" : trimmed
    }

    public static func getWindowTitle(_ window: QuotaWindowSnapshot) -> String {
        switch window.windowKind {
        case .fiveHour:
            return "5 小时限额"
        case .sevenDay:
            return "周限额"
        case .custom:
            return formatCustomRemainingTitle(durationMinutes: window.durationMinutes, customLabel: window.customLabel)
        }
    }

    public static func formatCustomRemainingTitle(durationMinutes: Int64?, customLabel: String?) -> String {
        let period = formatDurationPeriod(durationMinutes: durationMinutes, customLabel: customLabel)
        return period.hasSuffix("剩余") ? period : "\(period)剩余"
    }

    public static func normalizeTimestamp(_ value: Date?) -> Date? {
        guard let value, value > minValidResetUtc else {
            return nil
        }
        return value
    }

    public static func parseUnixTimestamp(_ raw: Int64) -> Date? {
        guard raw > 0 else { return nil }
        let seconds: TimeInterval = raw >= 1_000_000_000_000 ? Double(raw) / 1000.0 : Double(raw)
        return normalizeTimestamp(Date(timeIntervalSince1970: seconds))
    }

    public static func parseUnixTimestampDouble(_ raw: Double) -> Date? {
        guard raw.isFinite, raw > 0 else { return nil }
        return parseUnixTimestamp(Int64(floor(raw)))
    }

    public static func parseIsoOrUnixString(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }

        if let unix = Int64(trimmed) {
            return parseUnixTimestamp(unix)
        }

        let isoWithFractional = ISO8601DateFormatter()
        isoWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = isoWithFractional.date(from: trimmed) {
            return normalizeTimestamp(parsed)
        }

        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]
        if let parsed = isoPlain.date(from: trimmed) {
            return normalizeTimestamp(parsed)
        }

        return nil
    }

    public static func hasPassedReset(window: QuotaWindowSnapshot, capturedAtUtc: Date?, nowUtc: Date) -> Bool {
        guard let reset = window.resetsAtUtc else { return false }
        return reset <= nowUtc && (capturedAtUtc == nil || capturedAtUtc! < reset)
    }

    public static func hasAnyPendingReset(snapshot: ProviderSnapshot, nowUtc: Date) -> Bool {
        for group in snapshot.groups {
            for window in group.windows {
                if hasPassedReset(window: window, capturedAtUtc: snapshot.capturedAtUtc, nowUtc: nowUtc) {
                    return true
                }
            }
        }
        return false
    }

    public static func formatCell(window: QuotaWindowSnapshot?, capturedAtUtc: Date?, nowUtc: Date) -> FormattedQuotaCell {
        guard let window else {
            return FormattedQuotaCell(
                text: "—",
                progressFraction: nil,
                isPendingReset: false,
                isMissing: true,
                isExhausted: false,
                isLow: false,
                isCritical: false
            )
        }

        if hasPassedReset(window: window, capturedAtUtc: capturedAtUtc, nowUtc: nowUtc) {
            return FormattedQuotaCell(
                text: "待更新",
                progressFraction: nil,
                isPendingReset: true,
                isMissing: false,
                isExhausted: false,
                isLow: false,
                isCritical: false
            )
        }

        if window.valueKind == .count {
            let unit = normalizeCountUnit(window.countUnit)
            guard let remainingCount = window.remainingCount else {
                if window.isExhausted {
                    return FormattedQuotaCell(
                        text: "剩 0 \(unit)",
                        progressFraction: 0.0,
                        isPendingReset: false,
                        isMissing: false,
                        isExhausted: true,
                        isLow: true,
                        isCritical: true
                    )
                }
                return FormattedQuotaCell(
                    text: "—",
                    progressFraction: nil,
                    isPendingReset: false,
                    isMissing: true,
                    isExhausted: false,
                    isLow: false,
                    isCritical: false
                )
            }

            let count = Swift.max(0, remainingCount)
            let progress: Double?
            if let total = window.totalCount, total > 0 {
                progress = clamp(Double(count) / Double(total), min: 0.0, max: 1.0)
            } else {
                progress = count == 0 ? 0.0 : nil
            }
            let exhausted = count == 0 || window.isExhausted
            let critical = exhausted || (progress != nil && progress! <= 0.10)
            let low = critical || (progress != nil && progress! <= 0.30)
            return FormattedQuotaCell(
                text: "剩 \(count) \(unit)",
                progressFraction: progress,
                isPendingReset: false,
                isMissing: false,
                isExhausted: exhausted,
                isLow: low,
                isCritical: critical
            )
        }

        guard let remainingPercent = window.remainingPercent else {
            if window.isExhausted {
                return FormattedQuotaCell(
                    text: "0%",
                    progressFraction: 0.0,
                    isPendingReset: false,
                    isMissing: false,
                    isExhausted: true,
                    isLow: true,
                    isCritical: true
                )
            }
            return FormattedQuotaCell(
                text: "—",
                progressFraction: nil,
                isPendingReset: false,
                isMissing: true,
                isExhausted: false,
                isLow: false,
                isCritical: false
            )
        }

        let pct = clamp(remainingPercent, min: 0.0, max: 100.0)
        if pct == 0.0 || window.isExhausted {
            return FormattedQuotaCell(
                text: "0%",
                progressFraction: 0.0,
                isPendingReset: false,
                isMissing: false,
                isExhausted: true,
                isLow: true,
                isCritical: true
            )
        }

        let text: String
        if pct < 1.0 {
            text = "<1%"
        } else {
            let rounded = Int(pct.rounded(.toNearestOrAwayFromZero))
            text = "\(rounded)%"
        }
        return FormattedQuotaCell(
            text: text,
            progressFraction: pct / 100.0,
            isPendingReset: false,
            isMissing: false,
            isExhausted: false,
            isLow: pct <= 30.0,
            isCritical: pct <= 10.0
        )
    }

    public static func normalizeCountUnit(_ rawUnit: String?) -> String {
        guard let trimmed = rawUnit?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return "次"
        }
        switch trimmed.lowercased() {
        case "count", "counts", "request", "requests", "req", "message", "messages", "msg", "call", "calls", "time", "times", "prompt", "prompts", "次":
            return "次"
        default:
            return trimmed
        }
    }

    public static func formatLocalTimestamp(
        _ utc: Date,
        nowUtc: Date,
        includeSeconds: Bool = false,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone

        let timeFmt = includeSeconds ? "HH:mm:ss" : "HH:mm"
        let localDay = calendar.startOfDay(for: utc)
        let nowDay = calendar.startOfDay(for: nowUtc)

        if localDay == nowDay {
            formatter.dateFormat = timeFmt
            return "今天 \(formatter.string(from: utc))"
        }

        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: nowDay), localDay == tomorrow {
            formatter.dateFormat = timeFmt
            return "明天 \(formatter.string(from: utc))"
        }

        let localYear = calendar.component(.year, from: utc)
        let nowYear = calendar.component(.year, from: nowUtc)
        if localYear == nowYear {
            formatter.dateFormat = "MM/dd \(timeFmt)"
            return formatter.string(from: utc)
        }

        formatter.dateFormat = "yyyy/MM/dd \(timeFmt)"
        return formatter.string(from: utc)
    }

    public static func formatCapturedBadge(
        _ capturedUtc: Date,
        nowUtc: Date,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone

        if calendar.startOfDay(for: capturedUtc) == calendar.startOfDay(for: nowUtc) {
            formatter.dateFormat = "HH:mm"
            return "上次 \(formatter.string(from: capturedUtc))"
        }

        formatter.dateFormat = "MM/dd HH:mm"
        return "上次 \(formatter.string(from: capturedUtc))"
    }

    public static func formatCountdown(resetUtc: Date, nowUtc: Date) -> String {
        let remaining = resetUtc.timeIntervalSince(nowUtc)
        if remaining <= 0 {
            return "已过重置时间"
        }

        let totalMinutes = Int(remaining / 60.0)
        if totalMinutes < 1 {
            return "不足 1 分钟"
        }

        let days = totalMinutes / 1440
        let hours = (totalMinutes % 1440) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return hours > 0 ? "\(days) 天 \(hours) 小时" : "\(days) 天"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours) 小时 \(minutes) 分钟" : "\(hours) 小时"
        }
        return "\(minutes) 分钟"
    }

    public static func defaultDisplayName(_ service: ServiceId) -> String {
        switch service {
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        }
    }

    public static func defaultSourceLabel(_ service: ServiceId) -> String {
        switch service {
        case .codex: return "codex app-server"
        case .claude: return "Claude Code 状态栏"
        case .antigravity: return "agy usage --json"
        }
    }
}
