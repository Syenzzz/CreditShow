import Foundation

public enum ProviderDiagnostics {
    private static let retryAfterRegex = try! NSRegularExpression(
        pattern: #"(retry[-_\s]?after|try again in|wait)\s*[:=]?\s*(\d+)\s*(s|sec|secs|seconds|m|min|mins|minutes)?"#,
        options: [.caseInsensitive]
    )
    private static let bearerRegex = try! NSRegularExpression(
        pattern: #"(bearer\s+)[a-z0-9._\-+/=]+"#,
        options: [.caseInsensitive]
    )
    private static let apiKeyRegex = try! NSRegularExpression(
        pattern: #"(sk-[a-z0-9_\-]{10,})"#,
        options: [.caseInsensitive]
    )

    public static func tryExtractRetryAfter(_ text: String?, nowUtc: Date) -> Date? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let ns = text as NSString
        guard let match = retryAfterRegex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              let value = Int(ns.substring(with: match.range(at: 2))),
              value > 0
        else {
            return nil
        }

        let unitRange = match.range(at: 3)
        let unit = unitRange.location != NSNotFound ? ns.substring(with: unitRange).lowercased() : ""
        let rawSeconds = unit.hasPrefix("m") ? value * 60 : value
        let clamped = min(3600, max(5, rawSeconds))
        return nowUtc.addingTimeInterval(TimeInterval(clamped))
    }

    public static func sanitizeSummary(_ raw: String?, maxLength: Int = 220) -> String {
        guard let raw else { return "" }
        let lines = raw
            .components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "" }

        var singleLine = lines.joined(separator: " ")
        singleLine = bearerRegex.stringByReplacingMatches(
            in: singleLine,
            options: [],
            range: NSRange(location: 0, length: (singleLine as NSString).length),
            withTemplate: "$1***"
        )
        singleLine = apiKeyRegex.stringByReplacingMatches(
            in: singleLine,
            options: [],
            range: NSRange(location: 0, length: (singleLine as NSString).length),
            withTemplate: "sk-***"
        )

        if singleLine.count <= maxLength {
            return singleLine
        }
        let endIdx = singleLine.index(singleLine.startIndex, offsetBy: max(0, maxLength - 1))
        return String(singleLine[..<endIdx]) + "…"
    }

    public static func looksLikeAuthError(_ text: String?) -> Bool {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let lower = text.lowercased()
        return lower.contains("please sign in")
            || lower.contains("not signed in")
            || lower.contains("not logged in")
            || lower.contains("please log in")
            || lower.contains("login required")
            || lower.contains("sign in to view")
            || lower.contains("authentication required")
            || lower.contains("unauthenticated")
            || lower.contains("401 unauthorized")
            || lower.contains("status 401")
            || lower.contains("failed: 401")
    }

    public static func looksLikeRateLimit(_ text: String?) -> Bool {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let lower = text.lowercased()
        return lower.contains("429")
            || lower.contains("too many requests")
            || lower.contains("rate_limit_exceeded")
            || lower.contains("retry-after")
    }
}
