import Foundation

public enum LaunchAgentManager {
    public static let defaultLabel = "com.syenzzz.creditshow"

    public static func defaultPlistURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(defaultLabel).plist")
    }

    public static func resolveExecutablePath(candidatePath: String? = nil) -> String? {
        let raw = (candidatePath ?? Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return nil }
        let standardized = URL(fileURLWithPath: raw).standardizedFileURL.path
        let fileName = URL(fileURLWithPath: standardized).lastPathComponent.lowercased()
        if fileName == "swift" || fileName == "xctest" {
            return nil
        }
        return standardized
    }

    public static func resolveAppBundlePath(executablePath: String?) -> String? {
        guard let executablePath, !executablePath.isEmpty else { return nil }
        var url = URL(fileURLWithPath: executablePath).standardizedFileURL
        for _ in 0..<5 {
            if url.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                return url.path
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return nil
    }

    public static func buildPlistDictionary(executablePath: String, label: String = defaultLabel) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": [executablePath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive"
        ]
    }

    public static func isEnabled(
        executablePath: String?,
        plistURL: URL = defaultPlistURL()
    ) -> Bool {
        guard let resolved = resolveExecutablePath(candidatePath: executablePath),
              let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = plist["ProgramArguments"] as? [String],
              let registered = args.first
        else {
            return false
        }
        return URL(fileURLWithPath: registered).standardizedFileURL.path == resolved
    }

    public static func setEnabled(
        _ enabled: Bool,
        executablePath: String?,
        plistURL: URL = defaultPlistURL(),
        label: String = defaultLabel,
        allowUnstablePath: Bool = false,
        requireExecutable: Bool = false,
        volumeInspector: AppLocationGuard.VolumeInspector? = nil
    ) -> (success: Bool, errorMessage: String?) {
        do {
            if enabled {
                guard let resolved = resolveExecutablePath(candidatePath: executablePath) else {
                    return (false, "当前启动方式不支持设置开机自启。")
                }
                if !allowUnstablePath {
                    let assessment = AppLocationGuard.assess(
                        executablePath: resolved,
                        requireExecutable: requireExecutable,
                        volumeInspector: volumeInspector
                    )
                    if !assessment.isStableForRegistration {
                        return (false, assessment.userMessage ?? "当前程序路径不稳定，请将 CreditShow.app 移至 /Applications 后再开启开机自启。")
                    }
                }
                let dict = buildPlistDictionary(executablePath: resolved, label: label)
                let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
                try AtomicJsonStore.saveRawData(data, to: plistURL)
                return (true, nil)
            } else {
                if FileManager.default.fileExists(atPath: plistURL.path) {
                    try FileManager.default.removeItem(at: plistURL)
                }
                return (true, nil)
            }
        } catch {
            return (false, "无法更新开机自启设置：\(error.localizedDescription)")
        }
    }
}
