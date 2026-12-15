import AppKit
import CreditShowCore
import Darwin
import Foundation

let cliArgs = Array(CommandLine.arguments.dropFirst())
let cliPaths = CreditShowPaths()

var idx = 0
while idx < cliArgs.count {
    let arg = cliArgs[idx]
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
    idx += 1
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
