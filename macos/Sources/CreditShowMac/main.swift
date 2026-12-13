import AppKit
import CreditShowCore
import Foundation

let cliArgs = Array(CommandLine.arguments.dropFirst())
let cliPaths = CreditShowPaths()

for arg in cliArgs {
    if arg.caseInsensitiveCompare("--install-claude-bridge") == .orderedSame {
        let bridgePath = AppDelegate.resolveBridgeExecutablePath()
        let result = ClaudeStatusLineBridge.install(paths: cliPaths, bridgeExecutablePath: bridgePath)
        if !result.message.isEmpty {
            print(result.message)
        }
        exit(result.success ? 0 : 1)
    }
    if arg.caseInsensitiveCompare("--uninstall-claude-bridge") == .orderedSame {
        let result = ClaudeStatusLineBridge.uninstall(paths: cliPaths)
        if !result.message.isEmpty {
            print(result.message)
        }
        exit(result.success ? 0 : 1)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
