import CreditShowCore
import Foundation
import XCTest

final class CreditShowCoreTests: XCTestCase {
    private let baseNow = Date(timeIntervalSince1970: 1_796_875_200) // 2026-12-10T04:00:00Z
    private let cst = TimeZone(secondsFromGMT: 8 * 3600)!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CreditShowMacTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testCodexParsesUsedPercentSwappedWindowsAndExhausted() throws {
        let json = """
        {
          "accountId": "acct-demo-001",
          "rateLimitsByLimitId": {
            "codex": {
              "limitId": "codex",
              "planType": "plus",
              "primary": { "usedPercent": 28, "windowDurationMins": 300, "resetsAt": 1796886000 },
              "secondary": { "usedPercent": 52, "windowDurationMins": 10080, "resetsAt": 1797480000 }
            }
          }
        }
        """
        let snap = try CodexProvider.parseRateLimitsJson(json, capturedAtUtc: baseNow)
        XCTAssertEqual(snap.state, .ok)
        XCTAssertTrue(snap.isAccountConfirmed)
        XCTAssertNotNil(snap.accountKey)
        XCTAssertFalse(snap.accountKey!.contains("acct-demo-001"))
        XCTAssertEqual(snap.planLabel, "plus")

        let windows = snap.groups[0].windows
        let w5 = windows.first { $0.windowKind == .fiveHour }
        let w7 = windows.first { $0.windowKind == .sevenDay }
        XCTAssertEqual(QuotaMath.formatCell(window: w5, capturedAtUtc: snap.capturedAtUtc, nowUtc: baseNow).text, "72%")
        XCTAssertEqual(QuotaMath.formatCell(window: w7, capturedAtUtc: snap.capturedAtUtc, nowUtc: baseNow).text, "48%")

        let exhaustedJson = """
        {
          "rateLimits": {
            "primary": { "usedPercent": 100, "windowDurationMins": 300 },
            "secondary": { "usedPercent": 99.6, "windowDurationMins": 10080 }
          }
        }
        """
        let exSnap = try CodexProvider.parseRateLimitsJson(exhaustedJson, capturedAtUtc: baseNow)
        let ex5 = QuotaMath.formatCell(window: exSnap.groups[0].windows.first { $0.windowKind == .fiveHour }, capturedAtUtc: exSnap.capturedAtUtc, nowUtc: baseNow)
        let ex7 = QuotaMath.formatCell(window: exSnap.groups[0].windows.first { $0.windowKind == .sevenDay }, capturedAtUtc: exSnap.capturedAtUtc, nowUtc: baseNow)
        XCTAssertEqual(ex5.text, "0%")
        XCTAssertTrue(ex5.isExhausted)
        XCTAssertEqual(ex7.text, "<1%")
        XCTAssertFalse(ex7.isExhausted)

        let signedOut = CodexProvider.parseExchange(
            CodexRpcExchangeResult(accountResultJson: #"{"account":null,"requiresOpenaiAuth":true}"#),
            nowUtc: baseNow
        )
        XCTAssertEqual(signedOut.state, .notSignedIn)

        let apiKey = CodexProvider.parseExchange(
            CodexRpcExchangeResult(accountResultJson: #"{"account":{"type":"apiKey"},"requiresOpenaiAuth":false}"#, rateLimitsError: "not supported"),
            nowUtc: baseNow
        )
        XCTAssertEqual(apiKey.state, .unavailable)
    }

    func testAntigravityParsesSharedGroupsCountsAndFilters1970Placeholder() throws {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "data": {
              "groups": [
                {
                  "id": "gemini",
                  "name": "Gemini Models",
                  "buckets": [
                    { "id": "gemini-5h", "window": "5h", "remaining_fraction": 0.85, "reset_time": "2026-12-10T09:00:00Z" },
                    { "id": "gemini-5h", "window": "5h", "remaining_fraction": 0.85, "reset_time": "2026-12-10T09:00:00Z" },
                    { "id": "gemini-7d", "window": "7d", "remaining_fraction": 0.96, "reset_time": "2026-12-17T04:00:00Z" }
                  ]
                },
                {
                  "id": "third-party",
                  "name": "Claude / GPT",
                  "buckets": [
                    { "id": "tp-5h", "window": "5h", "remaining_fraction": 1.0, "reset_time": "1970-01-01T00:00:00Z" },
                    { "id": "tp-7d", "window": "7d", "remaining_fraction": 0.0, "reset_time": "2026-12-17T04:00:00Z" }
                  ]
                }
              ]
            }
          }
        }
        """
        let snap = try AntigravityProvider.parseUsageJson(json, capturedAtUtc: baseNow)
        XCTAssertEqual(snap.state, .ok)
        XCTAssertFalse(snap.isAccountConfirmed)
        XCTAssertEqual(snap.groups.count, 2)
        XCTAssertEqual(snap.groups[0].windows.count, 2)
        XCTAssertEqual(QuotaMath.formatCell(window: snap.groups[0].windows[0], capturedAtUtc: snap.capturedAtUtc, nowUtc: baseNow).text, "85%")
        XCTAssertNil(snap.groups[1].windows[0].resetsAtUtc)
        XCTAssertEqual(QuotaMath.formatCell(window: snap.groups[1].windows[0], capturedAtUtc: snap.capturedAtUtc, nowUtc: baseNow).text, "100%")
        XCTAssertEqual(QuotaMath.formatCell(window: snap.groups[1].windows[1], capturedAtUtc: snap.capturedAtUtc, nowUtc: baseNow).text, "0%")

        let missingWithApp = AntigravityProvider.parseProcessResult(
            ProcessRunResult(exitCode: -1, stdout: "", stderr: "", notFound: true),
            nowUtc: baseNow,
            desktopAppInstalled: true
        )
        XCTAssertEqual(missingWithApp.state, .unavailable)
        XCTAssertEqual(missingWithApp.statusBadge, "未安装")
        XCTAssertTrue(missingWithApp.detailMessage?.contains("桌面端") == true)
    }

    func testClaudeBridgeStripsPrivateFieldsPassthroughAndUninstall() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dataDir = tmp.appendingPathComponent("data", isDirectory: true)
        let settingsPath = tmp.appendingPathComponent("settings.json")
        let userStatePath = tmp.appendingPathComponent(".claude.json")
        let origScript = tmp.appendingPathComponent("orig_status.sh")
        let capturedStdin = tmp.appendingPathComponent("stdin.txt")
        let fakeBridge = tmp.appendingPathComponent("CreditShowStatusLineBridge")

        try "#!/bin/sh\ncat > '\(capturedStdin.path)'\necho ORIG-STATUS-OK\necho ORIG-STDERR-LINE 1>&2\nexit 7\n"
            .write(to: origScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: origScript.path)
        try "#!/bin/sh\nexit 0\n".write(to: fakeBridge, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBridge.path)

        let initialSettings = """
        {
          "theme": "dark",
          "statusLine": {
            "type": "command",
            "command": "'\(origScript.path)'",
            "padding": 2
          }
        }
        """
        try initialSettings.write(to: settingsPath, atomically: true, encoding: .utf8)
        try #"{"oauthAccount":{"accountUuid":"u-1","organizationUuid":"o-1","subscriptionType":"pro"}}"#
            .write(to: userStatePath, atomically: true, encoding: .utf8)

        let paths = CreditShowPaths(dataDirectory: dataDir, claudeSettingsPath: settingsPath, claudeUserStatePath: userStatePath)

        let install1 = ClaudeStatusLineBridge.install(paths: paths, bridgeExecutablePath: fakeBridge.path)
        XCTAssertTrue(install1.success, install1.message)
        let install2 = ClaudeStatusLineBridge.install(paths: paths, bridgeExecutablePath: fakeBridge.path)
        XCTAssertTrue(install2.success, install2.message)

        let env = ClaudeStatusLineBridge.inspectEnvironment(paths: paths)
        XCTAssertTrue(env.isBridgeInstalled)
        XCTAssertTrue(env.hasOAuthAccount)
        XCTAssertEqual(env.planLabel, "pro")

        let payload = """
        {
          "session_id": "secret-session",
          "cwd": "/Users/dev/secret-project",
          "transcript_path": "/tmp/transcript.jsonl",
          "rate_limits": {
            "five_hour": { "used_percentage": 28, "resets_at": 1796886000 },
            "seven_day": { "used_percentage": 65, "resets_at": 1797480000 }
          }
        }
        """
        let captureTime = Date(timeIntervalSince1970: 1_796_884_320) // 06:32 UTC = 14:32 UTC+8
        let res = ClaudeStatusLineBridge.executeBridge(
            stdinData: Data(payload.utf8),
            paths: paths,
            nowUtc: captureTime,
            logonSessionId: "session-1"
        )
        XCTAssertEqual(res.exitCode, 7)
        XCTAssertTrue(String(data: res.stdout, encoding: .utf8)?.contains("ORIG-STATUS-OK") == true)
        XCTAssertTrue(String(data: res.stderr, encoding: .utf8)?.contains("ORIG-STDERR-LINE") == true)
        XCTAssertTrue((try String(contentsOf: capturedStdin)).contains("used_percentage"))

        let savedRaw = try String(contentsOf: paths.claudeBridgeSnapshotPath, encoding: .utf8)
        XCTAssertFalse(savedRaw.contains("secret-session"))
        XCTAssertFalse(savedRaw.contains("secret-project"))
        XCTAssertFalse(savedRaw.contains("transcript.jsonl"))

        let provider = ClaudeProvider(paths: paths, logonSessionProvider: { "session-1" }, timeZoneProvider: { self.cst })
        let reset5h = Date(timeIntervalSince1970: 1_796_886_000)
        let beforeReset = provider.readSnapshot(nowUtc: reset5h.addingTimeInterval(-600))
        XCTAssertEqual(beforeReset.statusBadge, "上次 14:32")
        XCTAssertEqual(QuotaMath.formatCell(window: beforeReset.groups[0].windows.first { $0.windowKind == .fiveHour }, capturedAtUtc: beforeReset.capturedAtUtc, nowUtc: reset5h.addingTimeInterval(-600)).text, "72%")

        let afterReset = provider.readSnapshot(nowUtc: reset5h.addingTimeInterval(300))
        XCTAssertTrue(afterReset.isStale)
        XCTAssertEqual(QuotaMath.formatCell(window: afterReset.groups[0].windows.first { $0.windowKind == .fiveHour }, capturedAtUtc: afterReset.capturedAtUtc, nowUtc: reset5h.addingTimeInterval(300)).text, "待更新")

        let uninstall = ClaudeStatusLineBridge.uninstall(paths: paths)
        XCTAssertTrue(uninstall.success)
        let restored = try String(contentsOf: settingsPath, encoding: .utf8)
        XCTAssertTrue(restored.contains(origScript.path))
    }

    func testWindowPlacementSettingsAndLaunchAgent() throws {
        let primary = RectBounds(left: 0, top: 25, width: 1440, height: 875)
        let resolved = WindowPlacementHelper.resolvePlacement(
            savedLeft: nil,
            savedTop: nil,
            windowWidth: 100,
            windowHeight: 158,
            snapToEdge: true,
            preferredEdge: .right,
            workAreas: [primary],
            primaryWorkArea: primary
        )
        XCTAssertEqual(resolved.edge, .right)
        XCTAssertEqual(resolved.left, primary.right - 100 + WindowPlacementHelper.shadowMargin, accuracy: 0.1)

        var settings = AppSettings()
        XCTAssertEqual(settings.normalizedVisibleServices(), [.codex, .antigravity])
        settings = settings.withServiceVisibility(.codex, visible: false)
        XCTAssertEqual(settings.normalizedVisibleServices(), [.antigravity])
        settings = settings.withServiceVisibility(.antigravity, visible: false)
        XCTAssertEqual(settings.normalizedVisibleServices(), [.antigravity], "at least one service must remain visible")

        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let plistURL = tmp.appendingPathComponent("com.syenzzz.creditshow.plist")
        let exePath = "/Applications/CreditShow.app/Contents/MacOS/CreditShow"
        let en = LaunchAgentManager.setEnabled(true, executablePath: exePath, plistURL: plistURL)
        XCTAssertTrue(en.success)
        XCTAssertTrue(LaunchAgentManager.isEnabled(executablePath: exePath, plistURL: plistURL))
        let dis = LaunchAgentManager.setEnabled(false, executablePath: exePath, plistURL: plistURL)
        XCTAssertTrue(dis.success)
        XCTAssertFalse(LaunchAgentManager.isEnabled(executablePath: exePath, plistURL: plistURL))
    }

    func testAppUpdaterSelectsMacUniversalAndRejectsWindowsAssets() throws {
        XCTAssertTrue(AppUpdater.isNewerVersion(current: "1.0.3", candidate: "1.1.0"))
        XCTAssertTrue(AppUpdater.isNewerVersion(current: "1.1.0-beta.1", candidate: "1.1.0"))
        XCTAssertFalse(AppUpdater.isNewerVersion(current: "1.1.0", candidate: "1.1.0"))

        let releaseJson = """
        {
          "tag_name": "v1.1.0",
          "name": "CreditShow v1.1.0",
          "body": "macOS support",
          "html_url": "https://github.com/Syenzzz/CreditShow/releases/tag/v1.1.0",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "CreditShow-v1.1.0-win-x64.zip",
              "size": 50000000,
              "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
              "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.1.0/CreditShow-v1.1.0-win-x64.zip"
            },
            {
              "name": "CreditShow-v1.1.0-macos-universal.zip",
              "size": 3145728,
              "digest": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
              "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.1.0/CreditShow-v1.1.0-macos-universal.zip"
            }
          ]
        }
        """
        let parsed = AppUpdater.parseLatestReleaseJson(data: Data(releaseJson.utf8), arch: "arm64")
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.assetName, "CreditShow-v1.1.0-macos-universal.zip")
        XCTAssertEqual(parsed?.expectedSha256, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")

        let winOnlyJson = """
        {
          "tag_name": "v1.0.3",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "CreditShow-v1.0.3-win-x64.zip",
              "size": 50000000,
              "browser_download_url": "https://github.com/Syenzzz/CreditShow/releases/download/v1.0.3/CreditShow-v1.0.3-win-x64.zip"
            }
          ]
        }
        """
        let winOnly = AppUpdater.parseLatestReleaseJson(data: Data(winOnlyJson.utf8), arch: "arm64")
        XCTAssertNotNil(winOnly)
        XCTAssertNil(winOnly?.downloadUrl, "macOS updater must never select Windows zip")
    }
}
