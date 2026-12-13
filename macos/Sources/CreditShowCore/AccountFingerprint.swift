import CryptoKit
import Darwin
import Foundation

public enum AccountFingerprint {
    public static func compute(_ parts: [String?]) -> String? {
        let normalized = parts
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { $0.lowercased() }

        guard !normalized.isEmpty else {
            return nil
        }

        let joined = normalized.joined(separator: "\u{001F}")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    public static func computeScoped(_ scope: String, _ parts: [String?]) -> String? {
        let trimmedScope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedScope.isEmpty else {
            return nil
        }
        let hasAnyPart = parts.contains { part in
            guard let part else { return false }
            return !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard hasAnyPart else {
            return nil
        }

        var all: [String?] = [trimmedScope]
        all.append(contentsOf: parts)
        return compute(all)
    }

    public static func currentLogonSessionId() -> String {
        let user = NSUserName()
        let host = ProcessInfo.processInfo.hostName
        let bootId = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] ?? ""
        if !bootId.isEmpty {
            return "\(host)/\(user)/\(getuid())"
        }
        return "\(host)/\(user)/\(getuid())"
    }
}
