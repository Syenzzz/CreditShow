import AppKit
import CreditShowCore
import Darwin
import Foundation

signal(SIGPIPE, SIG_IGN)

let cliArgs = Array(CommandLine.arguments.dropFirst())
let cliPaths = CreditShowPaths()
let cliEnv = ProcessInfo.processInfo.environment
let hasIsolatedClaudeSettings = !(cliEnv["CREDITSHOW_CLAUDE_SETTINGS"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
let requestedAllowUnstableForTest = cliArgs.contains {
    $0.caseInsensitiveCompare("--allow-unstable-path-for-test") == .orderedSame
}

var idx = 0
while idx < cliArgs.count {
    let arg = cliArgs[idx]
    if arg.caseInsensitiveCompare("--install-claude-bridge") == .orderedSame {
        if requestedAllowUnstableForTest && !hasIsolatedClaudeSettings {
            fputs("拒绝执行：--allow-unstable-path-for-test 仅允许在显式设置 CREDITSHOW_CLAUDE_SETTINGS 隔离配置时使用。\n", stderr)
            exit(1)
        }
        let allowUnstable = requestedAllowUnstableForTest && hasIsolatedClaudeSettings
        let bridgePath = AppDelegate.resolveBridgeExecutablePath()
        let result = ClaudeStatusLineBridge.install(
            paths: cliPaths,
            bridgeExecutablePath: bridgePath,
            allowUnstablePath: allowUnstable
        )
        if !result.message.isEmpty {
            if result.success {
                print(result.message)
            } else {
                fputs("\(result.message)\n", stderr)
            }
        }
        exit(result.success ? 0 : 1)
    }
    if arg.caseInsensitiveCompare("--uninstall-claude-bridge") == .orderedSame {
        let result = ClaudeStatusLineBridge.uninstall(paths: cliPaths)
        if !result.message.isEmpty {
            if result.success {
                print(result.message)
            } else {
                fputs("\(result.message)\n", stderr)
            }
        }
        exit(result.success ? 0 : 1)
    }
    if arg.caseInsensitiveCompare("--render-previews") == .orderedSame {
        let outputPath: String
        if idx + 1 < cliArgs.count && !cliArgs[idx + 1].hasPrefix("-") {
            outputPath = cliArgs[idx + 1]
        } else {
            outputPath = FileManager.default.currentDirectoryPath + "/previews"
        }
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            do {
                let files = try PreviewRenderer.renderAll(to: URL(fileURLWithPath: outputPath, isDirectory: true))
                print("Rendered \(files.count) preview images to \(outputPath)")
                exit(0)
            } catch {
                fputs("Failed to render previews: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
    }
    if arg.caseInsensitiveCompare("--render-app-icon") == .orderedSame {
        guard idx + 1 < cliArgs.count && !cliArgs[idx + 1].hasPrefix("-") else {
            fputs("Missing output directory for --render-app-icon <iconset-dir>\n", stderr)
            exit(1)
        }
        let outputPath = cliArgs[idx + 1]
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            do {
                let files = try PreviewRenderer.renderAppIconSet(to: URL(fileURLWithPath: outputPath, isDirectory: true))
                print("Rendered \(files.count) app icon files to \(outputPath)")
                exit(0)
            } catch {
                fputs("Failed to render app icon set: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
    }
    idx += 1
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}
