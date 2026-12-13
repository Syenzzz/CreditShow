import CreditShowCore
import Foundation

let stdinData = FileHandle.standardInput.readDataToEndOfFile()
let paths = CreditShowPaths()
let result = ClaudeStatusLineBridge.executeBridge(
    stdinData: stdinData,
    paths: paths,
    nowUtc: Date()
)

if !result.stdout.isEmpty {
    try? FileHandle.standardOutput.write(contentsOf: result.stdout)
}
if !result.stderr.isEmpty {
    try? FileHandle.standardError.write(contentsOf: result.stderr)
}

exit(result.exitCode)
