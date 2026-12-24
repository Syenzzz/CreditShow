@testable import CreditShowCore
import Darwin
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
        let switched = RefreshCoordinator.mergeSnapshot(previous: snap, incoming: apiKey, nowUtc: baseNow)
        XCTAssertEqual(switched.state, .unavailable)
        XCTAssertFalse(switched.hasQuotaData)
        XCTAssertNil(switched.capturedAtUtc)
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

        let install1 = ClaudeStatusLineBridge.install(paths: paths, bridgeExecutablePath: fakeBridge.path, allowUnstablePath: true)
        XCTAssertTrue(install1.success, install1.message)
        let install2 = ClaudeStatusLineBridge.install(paths: paths, bridgeExecutablePath: fakeBridge.path, allowUnstablePath: true)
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

        let preview = WindowPlacementHelper.detectPreviewEdge(
            centerX: 710, centerY: primary.top + 110, bodyThickness: 44, currentPreview: .top,
            workAreas: [primary], primaryWorkArea: primary
        )
        XCTAssertEqual(preview.edge, .top)
        let released = WindowPlacementHelper.snapAfterDragOriented(
            centerX: 710, centerY: primary.top + 110, verticalWindowWidth: 100, verticalWindowHeight: 158,
            horizontalWindowWidth: 158, horizontalWindowHeight: 100, snapToEdge: true, currentlyHorizontal: true,
            workAreas: [primary], primaryWorkArea: primary, previewEdge: preview.edge
        )
        XCTAssertEqual(released.edge, .top)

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

    // MARK: - Shared Fixtures & Beta Hardening Tests

    private func sharedFixturesDirectory(filePath: StaticString = #filePath) -> URL {
        URL(fileURLWithPath: "\(filePath)")
            .deletingLastPathComponent() // CreditShowCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("tests", isDirectory: true)
            .appendingPathComponent("SharedFixtures", isDirectory: true)
    }

    private func loadSharedFixtureObject(_ fileName: String) throws -> [String: Any] {
        let url = sharedFixturesDirectory().appendingPathComponent(fileName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Missing shared fixture: \(url.path)")
        let data = try Data(contentsOf: url)
        let raw = try JSONSerialization.jsonObject(with: data, options: [])
        guard let dict = raw as? [String: Any] else {
            throw NSError(domain: "CreditShowCoreTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Fixture \(fileName) root is not a JSON object"
            ])
        }
        return dict
    }

    private static func makeMockResponse(from spec: [String: Any]) throws -> MockHTTPResponse {
        let statusCode = (spec["statusCode"] as? NSNumber)?.intValue ?? 404
        let finalUrl: URL?
        if let rawFinal = spec["finalUrl"] as? String, !rawFinal.isEmpty {
            finalUrl = URL(string: rawFinal)
        } else {
            finalUrl = nil
        }

        let body: Data
        if let text = spec["bodyText"] as? String {
            body = Data(text.utf8)
        } else if let obj = spec["bodyJson"], !(obj is NSNull) {
            body = try JSONSerialization.data(withJSONObject: obj, options: [])
        } else {
            body = Data()
        }
        return MockHTTPResponse(statusCode: statusCode, body: body, finalUrl: finalUrl)
    }

    private static func parseDockEdge(_ raw: String) -> DockEdge {
        switch raw {
        case "none": return .none
        case "left": return .left
        case "right": return .right
        case "top": return .top
        case "bottom": return .bottom
        default:
            XCTFail("Unknown DockEdge in fixture: \(raw)")
            return .none
        }
    }

    private static func posixMode(at url: URL) -> UInt16? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        return UInt16(st.st_mode & 0o777)
    }

    private static func shellSingleQuote(_ raw: String) -> String {
        "'\(raw.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    // MARK: P0-1 Shared Fixture (HTTP Mock via URLProtocol)

    func testSharedUpdaterStableFilterFixture() async throws {
        let root = try loadSharedFixtureObject("updater-stable-filter.json")

        let semverComparisons = try XCTUnwrap(root["semverComparisons"] as? [[String: Any]])
        XCTAssertFalse(semverComparisons.isEmpty)
        for item in semverComparisons {
            let current = try XCTUnwrap(item["current"] as? String)
            let candidate = try XCTUnwrap(item["candidate"] as? String)
            let expectedNewer = try XCTUnwrap(item["expectedNewer"] as? Bool)
            XCTAssertEqual(
                AppUpdater.isNewerVersion(current: current, candidate: candidate),
                expectedNewer,
                "SemVer comparison \(current) -> \(candidate)"
            )
        }

        let vBeta1 = try XCTUnwrap(AppVersion.parse("1.1.0-beta.1"))
        let vBeta2 = try XCTUnwrap(AppVersion.parse("1.1.0-beta.2"))
        let vBeta10 = try XCTUnwrap(AppVersion.parse("1.1.0-beta.10"))
        let vStable = try XCTUnwrap(AppVersion.parse("1.1.0"))
        XCTAssertTrue(vBeta1.isPreRelease)
        XCTAssertFalse(vStable.isPreRelease)
        XCTAssertTrue(vBeta1 < vBeta2)
        XCTAssertTrue(vBeta2 < vBeta10)
        XCTAssertTrue(vBeta10 < vStable)

        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 11)

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockUpdaterURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        for testCase in cases {
            let id = try XCTUnwrap(testCase["id"] as? String)
            let currentVersion = try XCTUnwrap(testCase["currentVersion"] as? String)
            let manifestSpec = try XCTUnwrap(testCase["manifest"] as? [String: Any])
            let apiSpec = try XCTUnwrap(testCase["api"] as? [String: Any])
            let webSpec = try XCTUnwrap(testCase["webRedirect"] as? [String: Any])

            let host = "mock-\(UUID().uuidString.lowercased()).creditshow.local"
            let manifestUrl = "https://\(host)/releases/latest/download/latest.json"
            let apiUrl = "https://\(host)/repos/Syenzzz/CreditShow/releases/latest"
            let webUrl = "https://\(host)/Syenzzz/CreditShow/releases/latest"

            let registeredUrls = [manifestUrl, apiUrl, webUrl]
            MockUpdaterURLProtocol.store.register(url: manifestUrl, response: try Self.makeMockResponse(from: manifestSpec))
            MockUpdaterURLProtocol.store.register(url: apiUrl, response: try Self.makeMockResponse(from: apiSpec))
            MockUpdaterURLProtocol.store.register(url: webUrl, response: try Self.makeMockResponse(from: webSpec))
            defer { MockUpdaterURLProtocol.store.unregister(urls: registeredUrls) }

            let updater = AppUpdater(
                session: session,
                apiUrl: apiUrl,
                webLatestUrl: webUrl,
                latestManifestUrl: manifestUrl,
                currentArch: "arm64"
            )
            let result = await updater.checkForUpdates(currentVersion: currentVersion)

            let expectedStatusRaw = try XCTUnwrap(testCase["expectedStatus"] as? String)
            let expectedStatus: UpdateCheckStatus
            switch expectedStatusRaw {
            case "upToDate": expectedStatus = .upToDate
            case "updateAvailable": expectedStatus = .updateAvailable
            case "failed": expectedStatus = .failed
            default:
                XCTFail("[\(id)] Unexpected expectedStatus: \(expectedStatusRaw)")
                continue
            }

            XCTAssertEqual(result.status, expectedStatus, "[\(id)] status mismatch")
            let expectedTag = testCase["expectedTag"] as? String
            let expectedVersion = testCase["expectedVersion"] as? String
            XCTAssertEqual(result.release?.tagName, expectedTag, "[\(id)] release tag mismatch")
            XCTAssertEqual(result.release?.version, expectedVersion, "[\(id)] release version mismatch")
        }
    }

    // MARK: Shared Fixture - Antigravity poolKey & Filtering + Standalone Claude

    func testSharedAntigravityPoolAndFilterFixture() throws {
        let root = try loadSharedFixtureObject("antigravity-pool-and-filter.json")
        let capturedRaw = try XCTUnwrap(root["capturedAtUtc"] as? String)
        let capturedAt = try XCTUnwrap(QuotaMath.parseIsoOrUnixString(capturedRaw))

        // 1. Same-name distinct pools stay distinct with distinct poolKeys
        let distinctSec = try XCTUnwrap(root["sameNameDistinctPools"] as? [String: Any])
        let distinctUsageData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(distinctSec["usageJson"]), options: [])
        let distinctUsageStr = try XCTUnwrap(String(data: distinctUsageData, encoding: .utf8))
        let distinctSnap = try AntigravityProvider.parseUsageJson(distinctUsageStr, capturedAtUtc: capturedAt)
        let expectedDistinctKeys = try XCTUnwrap(distinctSec["expectedPoolKeys"] as? [String])
        XCTAssertEqual(distinctSnap.groups.map(AntigravityProvider.poolKey), expectedDistinctKeys)
        XCTAssertEqual(Set(distinctSnap.groups.map(AntigravityProvider.poolKey)).count, 2)

        // 2. Shared pool merge (out-of-order buckets) + non-bucket id fallback + Claude/GPT exclusion
        let mergeSec = try XCTUnwrap(root["sharedPoolMergeAndFilter"] as? [String: Any])
        let mergeUsageData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(mergeSec["usageJson"]), options: [])
        let mergeUsageStr = try XCTUnwrap(String(data: mergeUsageData, encoding: .utf8))
        let mergeSnap = try AntigravityProvider.parseUsageJson(mergeUsageStr, capturedAtUtc: capturedAt)

        XCTAssertEqual(mergeSnap.groups.first?.name, mergeSec["expectedMergedGroupName"] as? String)
        XCTAssertEqual(mergeSnap.groups.first?.windows.count, (mergeSec["expectedMergedWindowCount"] as? NSNumber)?.intValue)
        let expectedParsedKeys = try XCTUnwrap(mergeSec["expectedParsedPoolKeys"] as? [String])
        XCTAssertEqual(mergeSnap.groups.map(AntigravityProvider.poolKey), expectedParsedKeys)

        let isClaudeGpt: (String?) -> Bool = { label in
            guard let lower = label?.lowercased() else { return false }
            return lower.contains("claude") || lower.contains("gpt")
        }
        let displayed = mergeSnap.groups.filter { group in
            !group.windows.isEmpty && !isClaudeGpt(group.id) && !isClaudeGpt(group.name)
        }
        let excluded = mergeSnap.groups.filter { group in
            isClaudeGpt(group.id) || isClaudeGpt(group.name)
        }
        let expectedDisplayedKeys = try XCTUnwrap(mergeSec["expectedDisplayedPoolKeys"] as? [String])
        let expectedExcludedKeys = try XCTUnwrap(mergeSec["expectedExcludedPoolKeys"] as? [String])
        XCTAssertEqual(displayed.map(AntigravityProvider.poolKey), expectedDisplayedKeys)
        XCTAssertEqual(excluded.map(AntigravityProvider.poolKey), expectedExcludedKeys)

        // 3. Standalone Claude provider stays unaffected
        let claudeSec = try XCTUnwrap(root["standaloneClaude"] as? [String: Any])
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let paths = CreditShowPaths(
            dataDirectory: tmp.appendingPathComponent("data", isDirectory: true),
            claudeSettingsPath: tmp.appendingPathComponent("settings.json"),
            claudeUserStatePath: tmp.appendingPathComponent(".claude.json")
        )
        let userStateData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(claudeSec["userStateJson"]), options: [])
        try userStateData.write(to: paths.claudeUserStatePath)
        try #"{"statusLine":{"type":"command","command":"'/Applications/CreditShow.app/Contents/MacOS/CreditShowStatusLineBridge'"}}"#
            .write(to: paths.claudeSettingsPath, atomically: true, encoding: .utf8)
        let payloadData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(claudeSec["statusLinePayloadJson"]), options: [])
        ClaudeStatusLineBridge.captureFromStdinBytes(payloadData, paths: paths, nowUtc: capturedAt, logonSessionId: "shared-session")

        let readAt = capturedAt.addingTimeInterval(60)
        let claudeSnap = ClaudeProvider(paths: paths, logonSessionProvider: { "shared-session" }, timeZoneProvider: { self.cst })
            .readSnapshot(nowUtc: readAt)
        XCTAssertEqual(claudeSnap.service, .claude)
        XCTAssertEqual(claudeSnap.state, .ok)
        XCTAssertEqual(claudeSnap.groups.count, 1)
        let w5 = claudeSnap.groups[0].windows.first { $0.windowKind == .fiveHour }
        let w7 = claudeSnap.groups[0].windows.first { $0.windowKind == .sevenDay }
        XCTAssertEqual(
            QuotaMath.formatCell(window: w5, capturedAtUtc: claudeSnap.capturedAtUtc, nowUtc: readAt).text,
            claudeSec["expectedFiveHourText"] as? String
        )
        XCTAssertEqual(
            QuotaMath.formatCell(window: w7, capturedAtUtc: claudeSnap.capturedAtUtc, nowUtc: readAt).text,
            claudeSec["expectedSevenDayText"] as? String
        )
    }

    // MARK: Shared Fixture - Multi-Screen Placement & previewEdge

    func testSharedPlacementMultiscreenFixture() throws {
        let root = try loadSharedFixtureObject("placement-multiscreen.json")
        let areasObj = try XCTUnwrap(root["workAreas"] as? [String: [String: Any]])

        func readRect(_ dict: [String: Any]) throws -> RectBounds {
            RectBounds(
                left: try XCTUnwrap((dict["left"] as? NSNumber)?.doubleValue),
                top: try XCTUnwrap((dict["top"] as? NSNumber)?.doubleValue),
                width: try XCTUnwrap((dict["width"] as? NSNumber)?.doubleValue),
                height: try XCTUnwrap((dict["height"] as? NSNumber)?.doubleValue)
            )
        }

        var areasByKey: [String: RectBounds] = [:]
        for (k, v) in areasObj {
            areasByKey[k] = try readRect(v)
        }
        let primary = try XCTUnwrap(areasByKey["primary"])
        let allAreas = [
            primary,
            try XCTUnwrap(areasByKey["upperNegativeY"]),
            try XCTUnwrap(areasByKey["leftNegativeX"])
        ]

        let geom = try XCTUnwrap(root["windowGeometry"] as? [String: Any])
        let vW = try XCTUnwrap((geom["verticalWidth"] as? NSNumber)?.doubleValue)
        let vH = try XCTUnwrap((geom["verticalHeight"] as? NSNumber)?.doubleValue)
        let hW = try XCTUnwrap((geom["horizontalWidth"] as? NSNumber)?.doubleValue)
        let hH = try XCTUnwrap((geom["horizontalHeight"] as? NSNumber)?.doubleValue)
        let bodyThickness = try XCTUnwrap((geom["bodyThickness"] as? NSNumber)?.doubleValue)

        let dragCases = try XCTUnwrap(root["dragPreviewCases"] as? [[String: Any]])
        XCTAssertFalse(dragCases.isEmpty)
        for c in dragCases {
            let id = try XCTUnwrap(c["id"] as? String)
            let cx = try XCTUnwrap((c["centerX"] as? NSNumber)?.doubleValue)
            let cy = try XCTUnwrap((c["centerY"] as? NSNumber)?.doubleValue)
            let currentPreview = Self.parseDockEdge(try XCTUnwrap(c["currentPreview"] as? String))
            let currentlyHorizontal = try XCTUnwrap(c["currentlyHorizontal"] as? Bool)
            let snapToEdge = try XCTUnwrap(c["snapToEdge"] as? Bool)

            let preview = WindowPlacementHelper.detectPreviewEdge(
                centerX: cx,
                centerY: cy,
                bodyThickness: bodyThickness,
                currentPreview: currentPreview,
                workAreas: allAreas,
                primaryWorkArea: primary
            )
            XCTAssertEqual(preview.edge, Self.parseDockEdge(try XCTUnwrap(c["expectedPreviewEdge"] as? String)), "[\(id)] preview edge")
            XCTAssertEqual(preview.distance, try XCTUnwrap((c["expectedPreviewDistance"] as? NSNumber)?.doubleValue), accuracy: 0.01, "[\(id)] preview distance")

            let snapped = WindowPlacementHelper.snapAfterDragOriented(
                centerX: cx,
                centerY: cy,
                verticalWindowWidth: vW,
                verticalWindowHeight: vH,
                horizontalWindowWidth: hW,
                horizontalWindowHeight: hH,
                snapToEdge: snapToEdge,
                currentlyHorizontal: currentlyHorizontal,
                workAreas: allAreas,
                primaryWorkArea: primary,
                previewEdge: preview.edge
            )
            XCTAssertEqual(snapped.edge, Self.parseDockEdge(try XCTUnwrap(c["expectedSnapEdge"] as? String)), "[\(id)] snap edge")
            XCTAssertEqual(snapped.isHorizontal, try XCTUnwrap(c["expectedHorizontal"] as? Bool), "[\(id)] snap horizontal")
            XCTAssertEqual(snapped.left, try XCTUnwrap((c["expectedLeft"] as? NSNumber)?.doubleValue), accuracy: 0.01, "[\(id)] snap left")
            XCTAssertEqual(snapped.top, try XCTUnwrap((c["expectedTop"] as? NSNumber)?.doubleValue), accuracy: 0.01, "[\(id)] snap top")
        }

        let resolveCases = try XCTUnwrap(root["resolveCases"] as? [[String: Any]])
        XCTAssertFalse(resolveCases.isEmpty)
        for c in resolveCases {
            let id = try XCTUnwrap(c["id"] as? String)
            let keys = try XCTUnwrap(c["workAreaKeys"] as? [String])
            let areas = try keys.map { try XCTUnwrap(areasByKey[$0]) }
            let resolved = WindowPlacementHelper.resolvePlacement(
                savedLeft: try XCTUnwrap((c["savedLeft"] as? NSNumber)?.doubleValue),
                savedTop: try XCTUnwrap((c["savedTop"] as? NSNumber)?.doubleValue),
                windowWidth: try XCTUnwrap((c["windowWidth"] as? NSNumber)?.doubleValue),
                windowHeight: try XCTUnwrap((c["windowHeight"] as? NSNumber)?.doubleValue),
                snapToEdge: try XCTUnwrap(c["snapToEdge"] as? Bool),
                preferredEdge: Self.parseDockEdge(try XCTUnwrap(c["preferredEdge"] as? String)),
                workAreas: areas,
                primaryWorkArea: primary
            )
            XCTAssertEqual(resolved.edge, Self.parseDockEdge(try XCTUnwrap(c["expectedEdge"] as? String)), "[\(id)] resolved edge")
            XCTAssertEqual(resolved.left, try XCTUnwrap((c["expectedLeft"] as? NSNumber)?.doubleValue), accuracy: 0.01, "[\(id)] resolved left")
            XCTAssertEqual(resolved.top, try XCTUnwrap((c["expectedTop"] as? NSNumber)?.doubleValue), accuracy: 0.01, "[\(id)] resolved top")
        }
    }

    // MARK: P0-2 Version Resolution & Trusted Release URL

    func testAppUpdaterVersionResolutionAndTrustedReleasePageUrl() {
        XCTAssertEqual(
            AppUpdater.currentVersion(infoDictionary: [
                "CreditShowVersion": "1.1.0-beta.1",
                "CFBundleShortVersionString": "1.1.0"
            ]),
            "1.1.0-beta.1"
        )
        XCTAssertEqual(
            AppUpdater.currentVersion(infoDictionary: [
                "CreditShowVersion": "v1.2.0-rc.2",
                "CFBundleShortVersionString": "1.2.0"
            ]),
            "1.2.0-rc.2"
        )
        XCTAssertEqual(
            AppUpdater.currentVersion(infoDictionary: [
                "CFBundleShortVersionString": "1.0.3"
            ]),
            "1.0.3"
        )
        XCTAssertEqual(
            AppUpdater.currentVersion(infoDictionary: [
                "CreditShowVersion": "not-a-semver",
                "CFBundleShortVersionString": "1.0.3"
            ]),
            "1.0.3"
        )
        XCTAssertEqual(AppUpdater.currentVersion(infoDictionary: [:]), "1.0.3")

        // Trusted GitHub release URLs allowed
        let validTagUrl = "https://github.com/Syenzzz/CreditShow/releases/tag/v1.1.0"
        XCTAssertEqual(AppUpdater.trustedReleasePageUrl(validTagUrl).absoluteString, validTagUrl)
        let validRootUrl = "https://github.com/Syenzzz/CreditShow/releases"
        XCTAssertEqual(AppUpdater.trustedReleasePageUrl(validRootUrl).absoluteString, validRootUrl)

        // Untrusted URLs fall back to canonical latest release page
        let untrustedUrls: [String?] = [
            nil,
            "",
            "http://github.com/Syenzzz/CreditShow/releases/tag/v1.1.0",
            "https://evil.example/Syenzzz/CreditShow/releases/tag/v1.1.0",
            "https://github.com/OtherOwner/CreditShow/releases/tag/v1.1.0",
            "https://github.com/Syenzzz/CreditShow-evil/releases/tag/v1.1.0",
            "https://github.com/Syenzzz/CreditShow/issues/1",
            "file:///Applications/CreditShow.app",
            "javascript:alert(1)"
        ]
        for raw in untrustedUrls {
            XCTAssertEqual(
                AppUpdater.trustedReleasePageUrl(raw).absoluteString,
                AppUpdater.latestReleaseWebUrl,
                "Untrusted URL must fall back: \(raw ?? "nil")"
            )
        }

        // parseLatestReleaseJson sanitizes untrusted html_url
        let spoofedJson = """
        {
          "tag_name": "v1.1.0",
          "html_url": "https://evil.example/CreditShow/releases/tag/v1.1.0",
          "draft": false,
          "prerelease": false,
          "assets": []
        }
        """
        let parsed = AppUpdater.parseLatestReleaseJson(data: Data(spoofedJson.utf8), arch: "arm64")
        XCTAssertEqual(parsed?.releasePageUrl, AppUpdater.latestReleaseWebUrl)
    }

    // MARK: P0-3 Automatic Replacement Guardrails (Manual Install Only in Beta)

    func testMacBetaRejectsAutomaticDownloadReplacementAndScriptWrite() async throws {
        XCTAssertFalse(AppUpdater.isAutomaticReplacementEnabled)

        let tmp = try makeTempDir()
        defer {
            // Ensure read-only dir is restored before cleanup
            let roDir = tmp.appendingPathComponent("readonly-apps", isDirectory: true)
            _ = chmod(roDir.path, 0o755)
            try? FileManager.default.removeItem(at: tmp)
        }

        let updatesRoot = tmp.appendingPathComponent("updates", isDirectory: true)
        let roParent = tmp.appendingPathComponent("readonly-apps", isDirectory: true)
        let roApp = roParent.appendingPathComponent("CreditShow.app", isDirectory: true)
        let markerFile = roApp.appendingPathComponent("sentinel.txt")
        try FileManager.default.createDirectory(at: roApp, withIntermediateDirectories: true)
        try "original-app-sentinel".write(to: markerFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(chmod(roParent.path, 0o555), 0)

        let tempTargetApp = tmp.appendingPathComponent("temp-run/CreditShow.app", isDirectory: true)
        let updater = AppUpdater()

        let releaseWithSha = ReleaseUpdateInfo(
            tagName: "v1.2.0",
            version: "1.2.0",
            title: "CreditShow v1.2.0",
            releaseNotes: "Manual install test",
            releasePageUrl: "https://github.com/Syenzzz/CreditShow/releases/tag/v1.2.0",
            downloadUrl: "https://github.com/Syenzzz/CreditShow/releases/download/v1.2.0/CreditShow-v1.2.0-macos-universal.zip",
            assetName: "CreditShow-v1.2.0-macos-universal.zip",
            assetSizeBytes: 1024,
            expectedSha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            publishedAtUtc: baseNow
        )
        let releaseMissingSha = ReleaseUpdateInfo(
            tagName: "v1.2.0",
            version: "1.2.0",
            title: "CreditShow v1.2.0",
            releaseNotes: "Missing SHA",
            releasePageUrl: "https://github.com/Syenzzz/CreditShow/releases/tag/v1.2.0",
            downloadUrl: "https://github.com/Syenzzz/CreditShow/releases/download/v1.2.0/CreditShow-v1.2.0-macos-universal.zip",
            assetName: "CreditShow-v1.2.0-macos-universal.zip",
            assetSizeBytes: 1024,
            expectedSha256: nil,
            publishedAtUtc: baseNow
        )

        let scenarios: [(String, ReleaseUpdateInfo, String)] = [
            ("read-only target directory", releaseWithSha, roApp.path),
            ("temporary target location", releaseWithSha, tempTargetApp.path),
            ("missing sha256 digest", releaseMissingSha, roApp.path)
        ]

        for (label, release, targetPath) in scenarios {
            do {
                _ = try await updater.downloadAndPrepareUpdate(
                    release: release,
                    updatesRootDirectory: updatesRoot,
                    targetAppBundlePath: targetPath
                )
                XCTFail("downloadAndPrepareUpdate must throw in beta (\(label))")
            } catch let error as NSError {
                XCTAssertEqual(error.domain, "AppUpdater", label)
                XCTAssertEqual(error.code, 20, label)
            }
        }

        // Script write must be rejected and no file created
        let scriptURL = updatesRoot.appendingPathComponent("apply-update.sh")
        do {
            try AppUpdater.writeApplyUpdateScript(to: scriptURL)
            XCTFail("writeApplyUpdateScript must throw in beta")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "AppUpdater")
            XCTAssertEqual(error.code, 22)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: scriptURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: updatesRoot.path))

        // Launching prepared update (including non-launchable new bundle) must throw without modifying target
        let unlaunchablePrepared = PreparedMacUpdate(
            sourceBundlePath: tmp.appendingPathComponent("broken-new/CreditShow.app").path,
            targetBundlePath: roApp.path,
            scriptPath: scriptURL.path,
            cleanupDirectory: updatesRoot.path,
            isAppBundle: true
        )
        do {
            try AppUpdater.launchPreparedUpdate(unlaunchablePrepared)
            XCTFail("launchPreparedUpdate must throw in beta")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, "AppUpdater")
            XCTAssertEqual(error.code, 21)
        }

        XCTAssertEqual(try String(contentsOf: markerFile, encoding: .utf8), "original-app-sentinel")
    }

    // MARK: P0-4 Claude Bridge Safety, Edge Cases & Protection

    func testClaudeBridgeSafetyEdgeCasesAndProtection() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. Default allowUnstablePath=false rejects temp dir, read-only volume, DMG volume, and AppTranslocation
        let unstableDir = tmp.appendingPathComponent("unstable-check", isDirectory: true)
        try FileManager.default.createDirectory(at: unstableDir, withIntermediateDirectories: true)
        let unstableSettings = unstableDir.appendingPathComponent("settings.json")
        let unstableBridge = unstableDir.appendingPathComponent("CreditShowStatusLineBridge")
        try "#!/bin/sh\nexit 0\n".write(to: unstableBridge, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unstableBridge.path)
        let untouchedContent = #"{"theme":"dark","statusLine":{"type":"command","command":"echo keep-me"}}"#
        try untouchedContent.write(to: unstableSettings, atomically: true, encoding: .utf8)
        let unstablePaths = CreditShowPaths(
            dataDirectory: unstableDir.appendingPathComponent("data", isDirectory: true),
            claudeSettingsPath: unstableSettings,
            claudeUserStatePath: unstableDir.appendingPathComponent(".claude.json")
        )

        let rejectTemp = ClaudeStatusLineBridge.install(paths: unstablePaths, bridgeExecutablePath: unstableBridge.path)
        XCTAssertFalse(rejectTemp.success, "temp directory bridge must be rejected by default")
        XCTAssertEqual(try String(contentsOf: unstableSettings, encoding: .utf8), untouchedContent)

        let rejectReadOnly = ClaudeStatusLineBridge.install(
            paths: unstablePaths,
            bridgeExecutablePath: "/bin/sh",
            allowUnstablePath: false,
            volumeInspector: { _ in AppLocationVolumeAttributes(isReadOnly: true) }
        )
        XCTAssertFalse(rejectReadOnly.success, "read-only volume must be rejected")

        let rejectDmg = ClaudeStatusLineBridge.install(
            paths: unstablePaths,
            bridgeExecutablePath: "/bin/sh",
            allowUnstablePath: false,
            volumeInspector: { _ in AppLocationVolumeAttributes(isEjectable: true) }
        )
        XCTAssertFalse(rejectDmg.success, "ejectable DMG volume must be rejected")

        let translocDir = tmp.appendingPathComponent("AppTranslocation/1234/d/CreditShow.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: translocDir, withIntermediateDirectories: true)
        let translocBridge = translocDir.appendingPathComponent("CreditShowStatusLineBridge")
        try "#!/bin/sh\nexit 0\n".write(to: translocBridge, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: translocBridge.path)
        let rejectTransloc = ClaudeStatusLineBridge.install(paths: unstablePaths, bridgeExecutablePath: translocBridge.path)
        XCTAssertFalse(rejectTransloc.success, "AppTranslocation path must be rejected")
        XCTAssertEqual(try String(contentsOf: unstableSettings, encoding: .utf8), untouchedContent)

        // 2. Chinese + spaces + single-quote paths, written command execution, passthrough (stdin/stdout/stderr/exitCode), POSIX 0o640 preservation, and restore
        let specialDir = tmp.appendingPathComponent("测试 目录 'bridge'", isDirectory: true)
        try FileManager.default.createDirectory(at: specialDir, withIntermediateDirectories: true)
        let specialSettings = specialDir.appendingPathComponent("settings.json")
        let specialUserState = specialDir.appendingPathComponent(".claude.json")
        let origScript = specialDir.appendingPathComponent("orig 'status' 脚本.sh")
        let origStdinCapture = specialDir.appendingPathComponent("orig 'stdin'.txt")
        let bridgeA = specialDir.appendingPathComponent("CreditShowStatusLineBridge")
        let bridgeStdinCapture = specialDir.appendingPathComponent("bridge 'stdin'.txt")

        let origBody = """
        #!/bin/sh
        cat > \(Self.shellSingleQuote(origStdinCapture.path))
        echo "CHINESE-ORIG-OK"
        echo "CHINESE-ORIG-ERR" 1>&2
        exit 9
        """
        try origBody.write(to: origScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: origScript.path)

        let fakeBridgeBody = """
        #!/bin/sh
        cat > \(Self.shellSingleQuote(bridgeStdinCapture.path))
        echo "WRITTEN-CMD-OK"
        echo "WRITTEN-CMD-ERR" 1>&2
        exit 11
        """
        try fakeBridgeBody.write(to: bridgeA, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bridgeA.path)

        let origCmd = Self.shellSingleQuote(origScript.path)
        let initialDict: [String: Any] = [
            "theme": "dark",
            "statusLine": [
                "type": "command",
                "command": origCmd,
                "padding": 2
            ]
        ]
        try JSONSerialization.data(withJSONObject: initialDict, options: [.prettyPrinted, .sortedKeys]).write(to: specialSettings)
        XCTAssertEqual(chmod(specialSettings.path, 0o640), 0)
        try #"{"oauthAccount":{"accountUuid":"u-zh","organizationUuid":"o-zh","subscriptionType":"pro"}}"#
            .write(to: specialUserState, atomically: true, encoding: .utf8)

        let specialPaths = CreditShowPaths(
            dataDirectory: specialDir.appendingPathComponent("data", isDirectory: true),
            claudeSettingsPath: specialSettings,
            claudeUserStatePath: specialUserState
        )

        let insSpecial = ClaudeStatusLineBridge.install(paths: specialPaths, bridgeExecutablePath: bridgeA.path, allowUnstablePath: true)
        XCTAssertTrue(insSpecial.success, insSpecial.message)
        XCTAssertEqual(Self.posixMode(at: specialSettings), 0o640, "install must preserve POSIX mode 0o640")

        // Verify the exact written statusLine.command executes cleanly under /bin/sh -c
        let installedRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: specialSettings)) as? [String: Any])
        let installedSL = try XCTUnwrap(installedRoot["statusLine"] as? [String: Any])
        let writtenCmd = try XCTUnwrap(installedSL["command"] as? String)
        let payload = #"{"session_id":"secret","rate_limits":{"five_hour":{"used_percentage":25,"resets_at":1796886000}}}"#

        let shellProc = Process()
        shellProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        shellProc.arguments = ["-c", writtenCmd]
        let inPipe = Pipe(); let outPipe = Pipe(); let errPipe = Pipe()
        shellProc.standardInput = inPipe
        shellProc.standardOutput = outPipe
        shellProc.standardError = errPipe
        try shellProc.run()
        try inPipe.fileHandleForWriting.write(contentsOf: Data(payload.utf8))
        try inPipe.fileHandleForWriting.close()
        let shellOut = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let shellErr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        shellProc.waitUntilExit()
        XCTAssertEqual(shellProc.terminationStatus, 11)
        XCTAssertTrue(shellOut.contains("WRITTEN-CMD-OK"), shellOut)
        XCTAssertTrue(shellErr.contains("WRITTEN-CMD-ERR"), shellErr)
        XCTAssertTrue((try String(contentsOf: bridgeStdinCapture, encoding: .utf8)).contains("used_percentage"))

        // Verify bridge passthrough invokes the original Chinese/space/quote command preserving stdin/stdout/stderr/exitCode
        let passthroughRes = ClaudeStatusLineBridge.executeBridge(
            stdinData: Data(payload.utf8),
            paths: specialPaths,
            nowUtc: baseNow,
            logonSessionId: "zh-session"
        )
        XCTAssertEqual(passthroughRes.exitCode, 9)
        XCTAssertTrue(String(data: passthroughRes.stdout, encoding: .utf8)?.contains("CHINESE-ORIG-OK") == true)
        XCTAssertTrue(String(data: passthroughRes.stderr, encoding: .utf8)?.contains("CHINESE-ORIG-ERR") == true)
        XCTAssertTrue((try String(contentsOf: origStdinCapture, encoding: .utf8)).contains("used_percentage"))

        // 3. Repeat install & app relocation repair never overwrite the first backup
        let backupBeforeMove = try Data(contentsOf: specialPaths.claudeStatusLineBackupPath)
        let movedDir = tmp.appendingPathComponent("moved-app", isDirectory: true)
        try FileManager.default.createDirectory(at: movedDir, withIntermediateDirectories: true)
        let bridgeB = movedDir.appendingPathComponent("CreditShowStatusLineBridge")
        try "#!/bin/sh\nexit 0\n".write(to: bridgeB, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bridgeB.path)

        let repeatInstall = ClaudeStatusLineBridge.install(paths: specialPaths, bridgeExecutablePath: bridgeA.path, allowUnstablePath: true)
        XCTAssertTrue(repeatInstall.success, repeatInstall.message)
        let movedInstall = ClaudeStatusLineBridge.install(paths: specialPaths, bridgeExecutablePath: bridgeB.path, allowUnstablePath: true)
        XCTAssertTrue(movedInstall.success, movedInstall.message)
        XCTAssertEqual(try Data(contentsOf: specialPaths.claudeStatusLineBackupPath), backupBeforeMove, "original backup must never be overwritten")

        let afterMoveRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: specialSettings)) as? [String: Any])
        let afterMoveCmd = try XCTUnwrap((afterMoveRoot["statusLine"] as? [String: Any])?["command"] as? String)
        XCTAssertTrue(afterMoveCmd.contains(bridgeB.path), "command path updated after relocation")

        // Uninstall restores exact original command and preserves POSIX mode 0o640
        let uninstSpecial = ClaudeStatusLineBridge.uninstall(paths: specialPaths)
        XCTAssertTrue(uninstSpecial.success, uninstSpecial.message)
        XCTAssertEqual(Self.posixMode(at: specialSettings), 0o640, "uninstall must preserve POSIX mode 0o640")
        let restoredRoot = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: specialSettings)) as? [String: Any])
        XCTAssertEqual((restoredRoot["statusLine"] as? [String: Any])?["command"] as? String, origCmd)
        XCTAssertEqual(restoredRoot["theme"] as? String, "dark")
        XCTAssertFalse(FileManager.default.fileExists(atPath: specialPaths.claudeStatusLineBackupPath.path))

        // 4. Install without prior statusLine -> uninstall removes statusLine cleanly
        let noPriorDir = tmp.appendingPathComponent("no-prior", isDirectory: true)
        try FileManager.default.createDirectory(at: noPriorDir, withIntermediateDirectories: true)
        let noPriorSettings = noPriorDir.appendingPathComponent("settings.json")
        try #"{"theme":"light"}"#.write(to: noPriorSettings, atomically: true, encoding: .utf8)
        let noPriorPaths = CreditShowPaths(
            dataDirectory: noPriorDir.appendingPathComponent("data", isDirectory: true),
            claudeSettingsPath: noPriorSettings,
            claudeUserStatePath: noPriorDir.appendingPathComponent(".claude.json")
        )
        XCTAssertTrue(ClaudeStatusLineBridge.install(paths: noPriorPaths, bridgeExecutablePath: bridgeB.path, allowUnstablePath: true).success)
        XCTAssertTrue(ClaudeStatusLineBridge.uninstall(paths: noPriorPaths).success)
        let noPriorRestored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: noPriorSettings)) as? [String: Any])
        XCTAssertNil(noPriorRestored["statusLine"])
        XCTAssertEqual(noPriorRestored["theme"] as? String, "light")
        XCTAssertFalse(FileManager.default.fileExists(atPath: noPriorPaths.claudeStatusLineBackupPath.path))

        // 5. Missing backup / corrupted backup / corrupted originalStatusLineRawJson / settingsPath mismatch
        let guardDir = tmp.appendingPathComponent("backup-guards", isDirectory: true)
        try FileManager.default.createDirectory(at: guardDir, withIntermediateDirectories: true)
        let guardSettings = guardDir.appendingPathComponent("settings.json")
        let guardPaths = CreditShowPaths(
            dataDirectory: guardDir.appendingPathComponent("data", isDirectory: true),
            claudeSettingsPath: guardSettings,
            claudeUserStatePath: guardDir.appendingPathComponent(".claude.json")
        )
        try #"{"theme":"dark"}"#.write(to: guardSettings, atomically: true, encoding: .utf8)
        XCTAssertTrue(ClaudeStatusLineBridge.install(paths: guardPaths, bridgeExecutablePath: bridgeB.path, allowUnstablePath: true).success)
        let settingsWhileManaged = try Data(contentsOf: guardSettings)

        // 5a. Missing backup -> refuse removal and return failure
        try FileManager.default.removeItem(at: guardPaths.claudeStatusLineBackupPath)
        let missingRes = ClaudeStatusLineBridge.uninstall(paths: guardPaths)
        XCTAssertFalse(missingRes.success, "uninstall with missing backup must fail")
        XCTAssertEqual(try Data(contentsOf: guardSettings), settingsWhileManaged)

        // 5b. Corrupted backup JSON -> keep settings and backup, return failure
        let corruptBackupBytes = Data("{not-json".utf8)
        try corruptBackupBytes.write(to: guardPaths.claudeStatusLineBackupPath)
        let corruptRes = ClaudeStatusLineBridge.uninstall(paths: guardPaths)
        XCTAssertFalse(corruptRes.success, "uninstall with corrupt backup JSON must fail")
        XCTAssertEqual(try Data(contentsOf: guardSettings), settingsWhileManaged)
        XCTAssertEqual(try Data(contentsOf: guardPaths.claudeStatusLineBackupPath), corruptBackupBytes)

        // 5c. Corrupted originalStatusLineRawJson -> keep settings and backup, return failure
        let badRawBackup = ClaudeStatusLineBackup(
            schemaVersion: 2,
            settingsPath: guardSettings.standardizedFileURL.path,
            hadStatusLine: true,
            originalStatusLineRawJson: "{broken-node",
            backedUpAtUtc: baseNow
        )
        let badRawBytes = try AtomicJsonStore.makeEncoder().encode(badRawBackup)
        try badRawBytes.write(to: guardPaths.claudeStatusLineBackupPath)
        let badRawRes = ClaudeStatusLineBridge.uninstall(paths: guardPaths)
        XCTAssertFalse(badRawRes.success, "uninstall with corrupt originalStatusLineRawJson must fail")
        XCTAssertEqual(try Data(contentsOf: guardSettings), settingsWhileManaged)
        XCTAssertEqual(try Data(contentsOf: guardPaths.claudeStatusLineBackupPath), badRawBytes)

        // 5d. Mismatched settingsPath -> keep settings and backup, return failure
        let mismatchBackup = ClaudeStatusLineBackup(
            schemaVersion: 2,
            settingsPath: tmp.appendingPathComponent("other-profile/settings.json").standardizedFileURL.path,
            hadStatusLine: false,
            originalStatusLineRawJson: nil,
            backedUpAtUtc: baseNow
        )
        let mismatchBytes = try AtomicJsonStore.makeEncoder().encode(mismatchBackup)
        try mismatchBytes.write(to: guardPaths.claudeStatusLineBackupPath)
        let mismatchRes = ClaudeStatusLineBridge.uninstall(paths: guardPaths)
        XCTAssertFalse(mismatchRes.success, "uninstall with mismatched settingsPath must fail")
        XCTAssertEqual(try Data(contentsOf: guardSettings), settingsWhileManaged)
        XCTAssertEqual(try Data(contentsOf: guardPaths.claudeStatusLineBackupPath), mismatchBytes)

        // 6. User edits statusLine.command midway -> uninstall preserves user edit and backup
        let editDir = tmp.appendingPathComponent("user-edit", isDirectory: true)
        try FileManager.default.createDirectory(at: editDir, withIntermediateDirectories: true)
        let editSettings = editDir.appendingPathComponent("settings.json")
        let editPaths = CreditShowPaths(
            dataDirectory: editDir.appendingPathComponent("data", isDirectory: true),
            claudeSettingsPath: editSettings,
            claudeUserStatePath: editDir.appendingPathComponent(".claude.json")
        )
        try #"{"statusLine":{"type":"command","command":"echo orig"}}"#.write(to: editSettings, atomically: true, encoding: .utf8)
        XCTAssertTrue(ClaudeStatusLineBridge.install(paths: editPaths, bridgeExecutablePath: bridgeB.path, allowUnstablePath: true).success)
        let userCustomJson = #"{"statusLine":{"type":"command","command":"echo user-custom-status","padding":3}}"#
        try userCustomJson.write(to: editSettings, atomically: true, encoding: .utf8)
        let editUninstall = ClaudeStatusLineBridge.uninstall(paths: editPaths)
        XCTAssertTrue(editUninstall.success, editUninstall.message)
        XCTAssertEqual(try String(contentsOf: editSettings, encoding: .utf8), userCustomJson)
        XCTAssertTrue(FileManager.default.fileExists(atPath: editPaths.claudeStatusLineBackupPath.path), "backup preserved when user edited command")

        // 7. Symlink settings.json -> both install and uninstall refuse modification and preserve target
        let symDir = tmp.appendingPathComponent("symlink-guard", isDirectory: true)
        try FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)
        let realTarget = symDir.appendingPathComponent("real_settings.json")
        let symlinkSettings = symDir.appendingPathComponent("settings.json")
        let symOriginalContent = #"{"theme":"dark","statusLine":{"type":"command","command":"echo real-target"}}"#
        try symOriginalContent.write(to: realTarget, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: symlinkSettings, withDestinationURL: realTarget)
        let symPaths = CreditShowPaths(
            dataDirectory: symDir.appendingPathComponent("data", isDirectory: true),
            claudeSettingsPath: symlinkSettings,
            claudeUserStatePath: symDir.appendingPathComponent(".claude.json")
        )
        let symInstall = ClaudeStatusLineBridge.install(paths: symPaths, bridgeExecutablePath: bridgeB.path, allowUnstablePath: true)
        XCTAssertFalse(symInstall.success, "install must reject symlink settings.json")
        XCTAssertTrue(FileProtectionGuard.isSymlink(at: symlinkSettings))
        XCTAssertEqual(try String(contentsOf: realTarget, encoding: .utf8), symOriginalContent)

        let symManagedContent = #"{"statusLine":{"type":"command","command":"'/Applications/CreditShow.app/Contents/MacOS/CreditShowStatusLineBridge'"}}"#
        try symManagedContent.write(to: realTarget, atomically: true, encoding: .utf8)
        let symUninstall = ClaudeStatusLineBridge.uninstall(paths: symPaths)
        XCTAssertFalse(symUninstall.success, "uninstall must reject symlink settings.json")
        XCTAssertTrue(FileProtectionGuard.isSymlink(at: symlinkSettings))
        XCTAssertEqual(try String(contentsOf: realTarget, encoding: .utf8), symManagedContent)

        // 8. Original command timeout (sleep 3 with timeout=0.25) -> exit code 124 without hanging
        let timeoutDir = tmp.appendingPathComponent("timeout-guard", isDirectory: true)
        try FileManager.default.createDirectory(at: timeoutDir, withIntermediateDirectories: true)
        let timeoutSettings = timeoutDir.appendingPathComponent("settings.json")
        let timeoutPaths = CreditShowPaths(
            dataDirectory: timeoutDir.appendingPathComponent("data", isDirectory: true),
            claudeSettingsPath: timeoutSettings,
            claudeUserStatePath: timeoutDir.appendingPathComponent(".claude.json")
        )
        try #"{"statusLine":{"type":"command","command":"exec sleep 3"}}"#.write(to: timeoutSettings, atomically: true, encoding: .utf8)
        XCTAssertTrue(ClaudeStatusLineBridge.install(paths: timeoutPaths, bridgeExecutablePath: bridgeB.path, allowUnstablePath: true).success)
        let start = Date()
        let timeoutRes = ClaudeStatusLineBridge.executeBridge(
            stdinData: Data("{}".utf8),
            paths: timeoutPaths,
            nowUtc: baseNow,
            logonSessionId: "timeout-session",
            timeout: 0.25
        )
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(timeoutRes.exitCode, 124, "timed out passthrough command must return 124")
        XCTAssertLessThan(elapsed, 2.5, "timed out command must terminate promptly")

        // 9. Recursion guard (CREDITSHOW_BRIDGE_ACTIVE=1) short-circuits without executing original command
        let recDir = tmp.appendingPathComponent("recursion-guard", isDirectory: true)
        try FileManager.default.createDirectory(at: recDir, withIntermediateDirectories: true)
        let recMarker = recDir.appendingPathComponent("should-not-exist.txt")
        let recSettings = recDir.appendingPathComponent("settings.json")
        let recPaths = CreditShowPaths(
            dataDirectory: recDir.appendingPathComponent("data", isDirectory: true),
            claudeSettingsPath: recSettings,
            claudeUserStatePath: recDir.appendingPathComponent(".claude.json")
        )
        let recCmd = "touch \(Self.shellSingleQuote(recMarker.path)) && echo RECURSED"
        let recSettingsData = try JSONSerialization.data(withJSONObject: [
            "statusLine": ["type": "command", "command": recCmd]
        ], options: [])
        try recSettingsData.write(to: recSettings)
        XCTAssertTrue(ClaudeStatusLineBridge.install(paths: recPaths, bridgeExecutablePath: bridgeB.path, allowUnstablePath: true).success)

        let recRes = ClaudeStatusLineBridge.executeBridge(
            stdinData: Data(payload.utf8),
            paths: recPaths,
            nowUtc: baseNow,
            logonSessionId: "rec-session",
            environment: [ClaudeStatusLineBridge.recursionGuardEnvKey: "1"]
        )
        XCTAssertEqual(recRes.exitCode, 0)
        XCTAssertTrue(recRes.stdout.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recMarker.path), "original command must not execute when recursion guard env is set")
    }

    // MARK: P0-5 Single Instance Lock, Location Guard, Startup Defaults

    func testSingleInstanceLockLocationGuardAndStartupDefaults() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. SingleInstanceLock: acquire -> alreadyRunning -> release -> re-acquire -> failed on non-directory
        let lockDir = tmp.appendingPathComponent("lock-data", isDirectory: true)
        let first = SingleInstanceLock.acquire(in: lockDir)
        let firstHandle: SingleInstanceLockHandle
        switch first {
        case .acquired(let handle):
            firstHandle = handle
        case .alreadyRunning:
            return XCTFail("First lock acquisition should succeed, got alreadyRunning")
        case .failed(let code, let message):
            return XCTFail("First lock acquisition failed (\(code)): \(message)")
        }

        let second = SingleInstanceLock.acquire(in: lockDir)
        switch second {
        case .alreadyRunning:
            break
        case .acquired(let h):
            h.release()
            XCTFail("Second lock acquisition while held must report alreadyRunning")
        case .failed(let code, let message):
            XCTFail("Expected alreadyRunning, got failed (\(code)): \(message)")
        }

        firstHandle.release()

        let third = SingleInstanceLock.acquire(in: lockDir)
        switch third {
        case .acquired(let handle):
            handle.release()
        case .alreadyRunning:
            XCTFail("Re-acquisition after release should succeed")
        case .failed(let code, let message):
            XCTFail("Re-acquisition after release failed (\(code)): \(message)")
        }

        // Non-writable / invalid directory (pointing dataDirectory at an existing regular file reliably fails even as root)
        let blockerFile = tmp.appendingPathComponent("not-a-directory")
        try Data("blocker".utf8).write(to: blockerFile)
        let failedLock = SingleInstanceLock.acquire(in: blockerFile)
        switch failedLock {
        case .failed(_, let message):
            XCTAssertFalse(message.isEmpty)
        case .acquired(let h):
            h.release()
            XCTFail("Lock acquisition against a regular file path must fail, never succeed")
        case .alreadyRunning:
            XCTFail("I/O failure must return .failed, not .alreadyRunning")
        }

        // 2. AppLocationGuard.assess across stable, temp, AppTranslocation, read-only, DMG, non-executable
        let normalAssessment = AppLocationGuard.assess(
            executablePath: "/bin/sh",
            requireExecutable: true,
            volumeInspector: { _ in AppLocationVolumeAttributes() }
        )
        XCTAssertTrue(normalAssessment.isStableForRegistration)
        XCTAssertTrue(normalAssessment.reasons.isEmpty)

        let tempExe = tmp.appendingPathComponent("CreditShow")
        try "#!/bin/sh\nexit 0\n".write(to: tempExe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempExe.path)
        let tempAssessment = AppLocationGuard.assess(
            executablePath: tempExe.path,
            requireExecutable: true,
            volumeInspector: { _ in AppLocationVolumeAttributes() }
        )
        XCTAssertFalse(tempAssessment.isStableForRegistration)
        XCTAssertTrue(tempAssessment.reasons.contains(.temporaryDirectory))

        let translocAssessment = AppLocationGuard.assess(
            executablePath: "/private/var/folders/aa/bb/X/AppTranslocation/UUID-123/d/CreditShow.app/Contents/MacOS/CreditShow",
            requireExecutable: false,
            volumeInspector: { _ in AppLocationVolumeAttributes() }
        )
        XCTAssertFalse(translocAssessment.isStableForRegistration)
        XCTAssertTrue(translocAssessment.reasons.contains(.appTranslocation))

        let roAssessment = AppLocationGuard.assess(
            executablePath: "/Applications/CreditShow.app/Contents/MacOS/CreditShow",
            requireExecutable: false,
            volumeInspector: { _ in AppLocationVolumeAttributes(isReadOnly: true) }
        )
        XCTAssertFalse(roAssessment.isStableForRegistration)
        XCTAssertTrue(roAssessment.reasons.contains(.readOnlyVolume))

        let dmgAssessment = AppLocationGuard.assess(
            executablePath: "/Volumes/CreditShow/CreditShow.app/Contents/MacOS/CreditShow",
            requireExecutable: false,
            volumeInspector: { _ in AppLocationVolumeAttributes(isReadOnly: true, isEjectable: true) }
        )
        XCTAssertFalse(dmgAssessment.isStableForRegistration)
        XCTAssertTrue(dmgAssessment.reasons.contains(.removableOrDiskImage))
        XCTAssertTrue(dmgAssessment.reasons.contains(.readOnlyVolume))

        let nonExecFile = tmp.appendingPathComponent("plain.txt")
        try "hello".write(to: nonExecFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExecFile.path)
        let nonExecAssessment = AppLocationGuard.assess(
            executablePath: nonExecFile.path,
            requireExecutable: true,
            volumeInspector: { _ in AppLocationVolumeAttributes() }
        )
        XCTAssertFalse(nonExecAssessment.isStableForRegistration)
        XCTAssertTrue(nonExecAssessment.reasons.contains(.notExecutable))

        // 3. AppSettings defaults launchAtStartup == false, preserves explicit true in legacy JSON
        XCTAssertFalse(AppSettings().launchAtStartup)
        let emptyDecoded = try AtomicJsonStore.makeDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(emptyDecoded.launchAtStartup)
        let legacyTrue = try AtomicJsonStore.makeDecoder().decode(AppSettings.self, from: Data(#"{"launchAtStartup":true}"#.utf8))
        XCTAssertTrue(legacyTrue.launchAtStartup)

        // 4. LaunchAgentManager.setEnabled rejects unstable paths without writing plist
        let plistURL = tmp.appendingPathComponent("com.syenzzz.creditshow.plist")
        let tempLaunch = LaunchAgentManager.setEnabled(true, executablePath: tempExe.path, plistURL: plistURL)
        XCTAssertFalse(tempLaunch.success)
        XCTAssertNotNil(tempLaunch.errorMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))

        let dmgLaunch = LaunchAgentManager.setEnabled(
            true,
            executablePath: "/Volumes/CreditShow/CreditShow.app/Contents/MacOS/CreditShow",
            plistURL: plistURL,
            volumeInspector: { _ in AppLocationVolumeAttributes(isEjectable: true) }
        )
        XCTAssertFalse(dmgLaunch.success)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))
    }

    // MARK: P1-1 Order Drag Calculator

    func testOrderDragCalculatorSlotsBoundsAndDisplacements() {
        let original: [ServiceId] = [.codex, .antigravity, .claude]

        // Spec requirement: rowHeight=34, rowSpacing=4, drag row 0 downward by 0/20/21/40/60pt -> slots 0/1/1/1/2
        let expectedDown: [(Double, Int, [ServiceId])] = [
            (0, 0, [.codex, .antigravity, .claude]),
            (20, 1, [.antigravity, .codex, .claude]),
            (21, 1, [.antigravity, .codex, .claude]),
            (40, 1, [.antigravity, .codex, .claude]),
            (60, 2, [.antigravity, .claude, .codex])
        ]
        for (dy, expectedSlot, expectedOrder) in expectedDown {
            let m = OrderDragCalculator.compute(
                originalOrder: original,
                draggingService: .codex,
                startIndex: 0,
                translationY: dy,
                rowHeight: 34,
                rowSpacing: 4
            )
            XCTAssertEqual(m.slot, expectedSlot, "translationY=\(dy)")
            XCTAssertEqual(m.previewOrder, expectedOrder, "previewOrder at translationY=\(dy)")
        }

        // Reverse drag upward from index 2 back toward 0
        let up1 = OrderDragCalculator.compute(originalOrder: original, draggingService: .claude, startIndex: 2, translationY: -20, rowHeight: 34, rowSpacing: 4)
        XCTAssertEqual(up1.slot, 1)
        XCTAssertEqual(up1.previewOrder, [.codex, .claude, .antigravity])
        let up2 = OrderDragCalculator.compute(originalOrder: original, draggingService: .claude, startIndex: 2, translationY: -60, rowHeight: 34, rowSpacing: 4)
        XCTAssertEqual(up2.slot, 0)
        XCTAssertEqual(up2.previewOrder, [.claude, .codex, .antigravity])

        // Fast jump across 2 rows and out-of-bounds clamping
        let fastDown = OrderDragCalculator.compute(originalOrder: original, draggingService: .codex, startIndex: 0, translationY: 76, rowHeight: 34, rowSpacing: 4)
        XCTAssertEqual(fastDown.slot, 2)
        XCTAssertEqual(fastDown.clampedY, 76, accuracy: 0.001)

        let clampHigh = OrderDragCalculator.compute(originalOrder: original, draggingService: .codex, startIndex: 0, translationY: 500, rowHeight: 34, rowSpacing: 4)
        XCTAssertEqual(clampHigh.slot, 2)
        XCTAssertEqual(clampHigh.clampedY, 76, accuracy: 0.001)

        let clampLow = OrderDragCalculator.compute(originalOrder: original, draggingService: .claude, startIndex: 2, translationY: -500, rowHeight: 34, rowSpacing: 4)
        XCTAssertEqual(clampLow.slot, 0)
        XCTAssertEqual(clampLow.clampedY, 0, accuracy: 0.001)

        // Non-dragged row displacements
        XCTAssertEqual(OrderDragCalculator.nonDraggedRowDisplacement(rowIndex: 0, startIndex: 0, targetSlot: 2), 0.0, accuracy: 0.001)
        XCTAssertEqual(OrderDragCalculator.nonDraggedRowDisplacement(rowIndex: 1, startIndex: 0, targetSlot: 2), -38.0, accuracy: 0.001)
        XCTAssertEqual(OrderDragCalculator.nonDraggedRowDisplacement(rowIndex: 2, startIndex: 0, targetSlot: 2), -38.0, accuracy: 0.001)

        XCTAssertEqual(OrderDragCalculator.nonDraggedRowDisplacement(rowIndex: 0, startIndex: 2, targetSlot: 0), 38.0, accuracy: 0.001)
        XCTAssertEqual(OrderDragCalculator.nonDraggedRowDisplacement(rowIndex: 1, startIndex: 2, targetSlot: 0), 38.0, accuracy: 0.001)
        XCTAssertEqual(OrderDragCalculator.nonDraggedRowDisplacement(rowIndex: 2, startIndex: 2, targetSlot: 0), 0.0, accuracy: 0.001)

        XCTAssertEqual(OrderDragCalculator.nonDraggedRowDisplacement(rowIndex: 1, startIndex: 0, targetSlot: 1), -38.0, accuracy: 0.001)
        XCTAssertEqual(OrderDragCalculator.nonDraggedRowDisplacement(rowIndex: 2, startIndex: 0, targetSlot: 1), 0.0, accuracy: 0.001)
    }

    // MARK: P1-2 Monotonic Clock & Dock Motion Simulator

    func testDockAnimationClockAndMotionSimulator() {
        // 1. DockAnimationClock: monotonic, clamped large pause, ignores zero/backward/non-finite
        var clock = DockAnimationClock()
        XCTAssertNil(clock.advance(now: 10.0), "first tick records baseline")
        XCTAssertNil(clock.advance(now: 10.0), "zero delta ignored")
        XCTAssertNil(clock.advance(now: 9.5), "backward delta ignored")
        XCTAssertNil(clock.advance(now: .nan), "NaN ignored")

        clock.reset(now: 10.0)
        let step120 = clock.advance(now: 10.0 + 1.0 / 120.0)
        XCTAssertNotNil(step120)
        XCTAssertEqual(step120!, 1.0 / 120.0, accuracy: 1e-9)

        let clampedPause = clock.advance(now: 15.0)
        XCTAssertNotNil(clampedPause)
        XCTAssertEqual(clampedPause!, DockAnimationClock.maxDeltaSeconds, accuracy: 1e-9)

        // 2. 60Hz vs 120Hz consistent convergence
        func runSimulation(hz: Int, duration: Double) -> DockMotionSimulationState {
            var s = DockMotionSimulationState(
                x: 0,
                y: 0,
                targetX: 400,
                targetY: 200,
                collapse: 0,
                collapseTarget: 1,
                adhesion: 1,
                adhesionTarget: 0,
                bridgeAmount: 0,
                bridgeTarget: 1
            )
            let steps = Int(Double(hz) * duration)
            let dt = 1.0 / Double(hz)
            for _ in 0..<steps {
                DockMotionSimulator.step(
                    state: &s,
                    dt: dt,
                    isFreeDragging: false,
                    snapToEdge: true,
                    wallDistance: 100,
                    reduceMotion: false
                )
            }
            return s
        }

        let s60 = runSimulation(hz: 60, duration: 0.5)
        let s120 = runSimulation(hz: 120, duration: 0.5)
        XCTAssertEqual(s60.x, s120.x, accuracy: 1e-5)
        XCTAssertEqual(s60.y, s120.y, accuracy: 1e-5)
        XCTAssertEqual(s60.collapse, s120.collapse, accuracy: 1e-5)
        XCTAssertEqual(s60.bridgeAmount, s120.bridgeAmount, accuracy: 1e-5)

        // 3. Recovery from brief pause + reverse drag + idle settlement
        var rev = DockMotionSimulationState(x: 0, y: 100, targetX: 300, targetY: 100)
        var simClock = DockAnimationClock()
        simClock.reset(now: 0)
        for i in 1...10 {
            if let dt = simClock.advance(now: Double(i) / 60.0) {
                DockMotionSimulator.step(state: &rev, dt: dt, isFreeDragging: true, snapToEdge: true, wallDistance: 100, reduceMotion: false)
            }
        }
        let peakX = rev.x
        XCTAssertGreaterThan(peakX, 200)

        // Inject a 2s stall (clamped) and reverse target back to 40
        rev.targetX = 40
        if let pausedDt = simClock.advance(now: 2.5) {
            XCTAssertEqual(pausedDt, DockAnimationClock.maxDeltaSeconds, accuracy: 1e-9)
            DockMotionSimulator.step(state: &rev, dt: pausedDt, isFreeDragging: true, snapToEdge: true, wallDistance: 100, reduceMotion: false)
        }
        XCTAssertTrue(rev.x.isFinite)
        XCTAssertLessThan(rev.x, peakX)
        XCTAssertFalse(DockMotionSimulator.isIdleSettled(rev))

        for _ in 0..<120 {
            DockMotionSimulator.step(state: &rev, dt: 1.0 / 60.0, isFreeDragging: false, snapToEdge: true, wallDistance: 100, reduceMotion: false)
        }
        XCTAssertTrue(DockMotionSimulator.isIdleSettled(rev), "simulation must settle to idle so frame loop can stop")
        XCTAssertEqual(rev.x, 40, accuracy: 0.25)

        // 4. Holding stationary while collapse crosses 0.55 (orientation flip) and 0.80 (bridge attach without repeat shimmer)
        var hold = DockMotionSimulationState(
            x: 500,
            y: 30,
            targetX: 500,
            targetY: 30,
            collapse: 0.0,
            collapseTarget: 1.0,
            adhesion: 0.0,
            adhesionTarget: 0.0,
            wallAnchor: 0.0,
            wallAnchorTarget: 0.0,
            isHorizontal: false,
            previewEdge: .top,
            bridgeEdge: .none,
            bridgeConnected: false,
            shimmerTriggeredCount: 0
        )
        var sawOrientationFlipBeforeBridge = false
        var sawBridgeAttach = false
        for _ in 0..<60 {
            DockMotionSimulator.step(
                state: &hold,
                dt: 1.0 / 60.0,
                isFreeDragging: true,
                snapToEdge: true,
                wallDistance: 12.0,
                reduceMotion: false
            )
            if hold.collapse >= 0.55 && hold.collapse < 0.80 {
                XCTAssertTrue(hold.isHorizontal, "must switch to horizontal once collapse >= 0.55")
                XCTAssertFalse(hold.bridgeConnected, "bridge must not attach before collapse >= 0.80")
                sawOrientationFlipBeforeBridge = true
            }
            if hold.collapse >= 0.80 {
                XCTAssertTrue(hold.isHorizontal)
                XCTAssertTrue(hold.bridgeConnected)
                XCTAssertEqual(hold.bridgeEdge, .top)
                XCTAssertEqual(hold.bridgeTarget, 1.0)
                XCTAssertEqual(hold.shimmerTriggeredCount, 1, "holding stationary must not trigger duplicate shimmer")
                sawBridgeAttach = true
            }
        }
        XCTAssertTrue(sawOrientationFlipBeforeBridge)
        XCTAssertTrue(sawBridgeAttach)
        XCTAssertEqual(hold.shimmerTriggeredCount, 1)

        // Pulling away past bridgeDetachGap detaches bridge cleanly
        DockMotionSimulator.step(
            state: &hold,
            dt: 1.0 / 60.0,
            isFreeDragging: true,
            snapToEdge: true,
            wallDistance: DockMotionSimulator.bridgeDetachGap + 5.0,
            reduceMotion: false
        )
        XCTAssertFalse(hold.bridgeConnected)
        XCTAssertEqual(hold.bridgeTarget, 0.0)
        XCTAssertEqual(hold.shimmerTriggeredCount, 2)

        // 5. Reduce Motion snaps immediately with zero pull stretch and zero shimmer
        var reduced = DockMotionSimulationState(
            x: 10,
            y: 20,
            targetX: 250,
            targetY: 30,
            collapse: 0.0,
            collapseTarget: 1.0,
            adhesion: 0.0,
            adhesionTarget: 0.0,
            wallAnchor: 0.0,
            wallAnchorTarget: 0.0,
            pullStretch: 0.8,
            pullTarget: 1.0,
            isHorizontal: false,
            previewEdge: .top,
            bridgeConnected: false,
            shimmerTriggeredCount: 0
        )
        DockMotionSimulator.step(
            state: &reduced,
            dt: 1.0 / 60.0,
            isFreeDragging: true,
            snapToEdge: true,
            wallDistance: 10.0,
            reduceMotion: true
        )
        XCTAssertEqual(reduced.x, 250)
        XCTAssertEqual(reduced.y, 30)
        XCTAssertEqual(reduced.collapse, 1.0)
        XCTAssertEqual(reduced.pullStretch, 0.0, "reduceMotion disables stretch")
        XCTAssertTrue(reduced.isHorizontal)
        XCTAssertTrue(reduced.bridgeConnected)
        XCTAssertEqual(reduced.shimmerTriggeredCount, 0, "reduceMotion disables shimmer")
    }

    // MARK: P1-4 Multi-Screen Cocoa <-> Top-Left Coordinates

    func testScreenCoordinateConverterMultiScreenAndRoundTrip() {
        // Primary display with 38pt notch/menu bar and 70pt bottom Dock
        let primary = ScreenFrameSnapshot(
            frame: CocoaRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CocoaRect(x: 0, y: 70, width: 1512, height: 874)
        )
        // Secondary display directly above primary (negative Y in top-left global coords)
        let upper = ScreenFrameSnapshot(
            frame: CocoaRect(x: 0, y: 982, width: 1920, height: 1080),
            visibleFrame: CocoaRect(x: 0, y: 982, width: 1920, height: 1055)
        )
        // Secondary display to the left of primary (negative X in global coords)
        let left = ScreenFrameSnapshot(
            frame: CocoaRect(x: -1920, y: 0, width: 1920, height: 1080),
            visibleFrame: CocoaRect(x: -1920, y: 0, width: 1920, height: 1055)
        )

        let layout = ScreenCoordinateConverter.buildLayout(screens: [primary, upper, left])
        XCTAssertEqual(layout.referenceY, 982.0, accuracy: 0.001)
        XCTAssertEqual(layout.primaryWorkArea, RectBounds(left: 0, top: 38, width: 1512, height: 874))
        XCTAssertEqual(layout.workAreas[1], RectBounds(left: 0, top: -1055, width: 1920, height: 1055))
        XCTAssertEqual(layout.workAreas[2], RectBounds(left: -1920, top: -73, width: 1920, height: 1055))

        // Exact bidirectional round-trip for rects and points across negative Y, negative X, and primary
        let testRects = [
            CocoaRect(x: 100, y: 200, width: 100, height: 158),
            CocoaRect(x: 880, y: 1900, width: 158, height: 100),
            CocoaRect(x: -1900, y: 400, width: 100, height: 158)
        ]
        for r in testRects {
            let tl = ScreenCoordinateConverter.cocoaRectToTopLeft(r, referenceY: layout.referenceY)
            let back = ScreenCoordinateConverter.topLeftToCocoaRect(
                left: tl.left, top: tl.top, width: tl.width, height: tl.height, referenceY: layout.referenceY
            )
            XCTAssertEqual(back, r)
        }

        let testPoints = [
            CocoaPoint(x: 500, y: 500),
            CocoaPoint(x: 960, y: 2000),
            CocoaPoint(x: -1200, y: 300)
        ]
        for p in testPoints {
            let tl = ScreenCoordinateConverter.cocoaPointToTopLeft(p, referenceY: layout.referenceY)
            let back = ScreenCoordinateConverter.topLeftPointToCocoa(x: tl.x, y: tl.y, referenceY: layout.referenceY)
            XCTAssertEqual(back, p)
        }

        // Removing secondary displays falls back cleanly to primary work area
        let singleLayout = ScreenCoordinateConverter.buildLayout(screens: [primary])
        let fallenBack = WindowPlacementHelper.resolvePlacement(
            savedLeft: -1900,
            savedTop: -900,
            windowWidth: 100,
            windowHeight: 158,
            snapToEdge: true,
            preferredEdge: .left,
            workAreas: singleLayout.workAreas,
            primaryWorkArea: singleLayout.primaryWorkArea
        )
        let inset = WindowPlacementHelper.edgeGap - WindowPlacementHelper.shadowMargin
        XCTAssertEqual(fallenBack.edge, .left)
        XCTAssertEqual(fallenBack.left, singleLayout.primaryWorkArea.left + inset, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(fallenBack.top, singleLayout.primaryWorkArea.top + inset)
        XCTAssertLessThanOrEqual(fallenBack.top + 158, singleLayout.primaryWorkArea.bottom - inset)

        // Empty screens fallback returns valid default primary area
        let emptyLayout = ScreenCoordinateConverter.buildLayout(screens: [])
        XCTAssertEqual(emptyLayout.workAreas.count, 1)
        XCTAssertGreaterThan(emptyLayout.primaryWorkArea.width, 0)
    }

    // MARK: P1-5 Executable Locator Priority & Enriched Environment

    func testExecutableLocatorPriorityAndEnrichedEnvironment() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        func makeFakeExecutable(dirName: String, binaryName: String) throws -> String {
            let dir = tmp.appendingPathComponent(dirName, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let bin = dir.appendingPathComponent(binaryName)
            try "#!/bin/sh\nexit 0\n".write(to: bin, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
            return bin.path
        }

        let codexOverride = try makeFakeExecutable(dirName: "override", binaryName: "codex")
        let codexEnv = try makeFakeExecutable(dirName: "envbin", binaryName: "codex")
        let codexPath = try makeFakeExecutable(dirName: "pathbin", binaryName: "codex")

        let agyOverride = try makeFakeExecutable(dirName: "override", binaryName: "agy")
        let agyEnv = try makeFakeExecutable(dirName: "envbin", binaryName: "agy")
        let agyPath = try makeFakeExecutable(dirName: "pathbin", binaryName: "agy")

        let claudeOverride = try makeFakeExecutable(dirName: "override", binaryName: "claude")
        let claudeEnv = try makeFakeExecutable(dirName: "envbin", binaryName: "claude")
        let claudePath = try makeFakeExecutable(dirName: "pathbin", binaryName: "claude")

        let pathDir = tmp.appendingPathComponent("pathbin", isDirectory: true).path
        let fullEnv: [String: String] = [
            "PATH": pathDir,
            "CREDITSHOW_CODEX_PATH": "\"\(codexEnv)\"",
            "CREDITSHOW_AGY_PATH": agyEnv,
            "CREDITSHOW_CLAUDE_PATH": claudeEnv
        ]
        let pathOnlyEnv: [String: String] = ["PATH": pathDir]

        // Strict priority: explicit override > env var > PATH
        XCTAssertEqual(ExecutableLocator.findCodexExecutable(overridePath: "\"\(codexOverride)\"", environment: fullEnv), codexOverride)
        XCTAssertEqual(ExecutableLocator.findCodexExecutable(overridePath: nil, environment: fullEnv), codexEnv)
        XCTAssertEqual(ExecutableLocator.findCodexExecutable(overridePath: nil, environment: pathOnlyEnv), codexPath)
        XCTAssertNil(ExecutableLocator.findCodexExecutable(overridePath: tmp.appendingPathComponent("missing-codex").path, environment: fullEnv))
        XCTAssertNil(ExecutableLocator.findCodexExecutable(overridePath: nil, environment: [
            "PATH": pathDir,
            "CREDITSHOW_CODEX_PATH": tmp.appendingPathComponent("missing-env-codex").path
        ]))

        XCTAssertEqual(ExecutableLocator.findAgyExecutable(overridePath: agyOverride, environment: fullEnv), agyOverride)
        XCTAssertEqual(ExecutableLocator.findAgyExecutable(overridePath: nil, environment: fullEnv), agyEnv)
        XCTAssertEqual(ExecutableLocator.findAgyExecutable(overridePath: nil, environment: pathOnlyEnv), agyPath)
        XCTAssertNil(ExecutableLocator.findAgyExecutable(overridePath: tmp.appendingPathComponent("missing-agy").path, environment: fullEnv))

        XCTAssertEqual(ExecutableLocator.findClaudeExecutable(overridePath: claudeOverride, environment: fullEnv), claudeOverride)
        XCTAssertEqual(ExecutableLocator.findClaudeExecutable(overridePath: nil, environment: fullEnv), claudeEnv)
        XCTAssertEqual(ExecutableLocator.findClaudeExecutable(overridePath: nil, environment: pathOnlyEnv), claudePath)
        XCTAssertNil(ExecutableLocator.findClaudeExecutable(overridePath: tmp.appendingPathComponent("missing-claude").path, environment: fullEnv))

        // Default bin directory discovery under a controlled fake home (including nvm)
        let fakeHome = tmp.appendingPathComponent("fake-home", isDirectory: true)
        let nvmBin = fakeHome.appendingPathComponent(".nvm/versions/node/v22.1.0/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: nvmBin, withIntermediateDirectories: true)
        let defaultDirs = ExecutableLocator.defaultMacBinDirectories(home: fakeHome)
        XCTAssertTrue(defaultDirs.contains(fakeHome.appendingPathComponent(".local/bin").path))
        XCTAssertTrue(defaultDirs.contains("/opt/homebrew/bin"))
        XCTAssertTrue(defaultDirs.contains("/usr/local/bin"))
        XCTAssertTrue(defaultDirs.contains(nvmBin.path))

        // enrichedEnvironment prepends executable directory and passes normalized CODEX_HOME / CLAUDE_CONFIG_DIR + proxy
        let enriched = ExecutableLocator.enrichedEnvironment(
            executablePath: codexOverride,
            base: [
                "PATH": "\(pathDir):/usr/bin",
                "CODEX_HOME": "\"/tmp/custom codex home\"",
                "CLAUDE_CONFIG_DIR": "\"/tmp/custom claude dir\"",
                "HTTPS_PROXY": "http://127.0.0.1:7890"
            ]
        )
        let pathSegments = (enriched["PATH"] ?? "").split(separator: ":").map(String.init)
        XCTAssertEqual(pathSegments.first, tmp.appendingPathComponent("override", isDirectory: true).path)
        XCTAssertTrue(pathSegments.contains(pathDir))
        XCTAssertEqual(enriched["CODEX_HOME"], "/tmp/custom codex home")
        XCTAssertEqual(enriched["CLAUDE_CONFIG_DIR"], "/tmp/custom claude dir")
        XCTAssertEqual(enriched["HTTPS_PROXY"], "http://127.0.0.1:7890")
    }

    func testQuotaColorBandBoundariesMatchDisplayedPercent() {
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: 1.0), .normal)
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: 0.50), .normal)
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: 0.495), .normal)
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: 0.494), .warning)
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: 0.25), .warning)
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: 0.245), .warning)
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: 0.244), .low)
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: 0.004), .low)
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: 0.0), .low)
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: .nan), .normal)
        XCTAssertEqual(QuotaMath.classifyColorBand(fraction: .infinity), .normal)

        let cases: [(Double, String, QuotaColorBand)] = [
            (50.0, "50%", .normal),
            (49.6, "50%", .normal),
            (49.4, "49%", .warning),
            (25.0, "25%", .warning),
            (24.6, "25%", .warning),
            (24.4, "24%", .low),
            (0.4, "<1%", .low)
        ]
        for (pct, expectedText, expectedBand) in cases {
            let w = QuotaWindowSnapshot(windowKind: .fiveHour, durationMinutes: QuotaMath.fiveHourMinutes, remainingPercent: pct)
            let cell = QuotaMath.formatCell(window: w, capturedAtUtc: baseNow, nowUtc: baseNow)
            XCTAssertEqual(cell.text, expectedText)
            XCTAssertNotNil(cell.progressFraction)
            XCTAssertEqual(QuotaMath.classifyColorBand(fraction: cell.progressFraction!), expectedBand)
        }
    }
}

private struct MockHTTPResponse: Sendable {
    let statusCode: Int
    let body: Data
    let finalUrl: URL?
}

private final class MockUpdaterStore: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String: MockHTTPResponse] = [:]

    func register(url: String, response: MockHTTPResponse) {
        lock.lock()
        responses[url] = response
        lock.unlock()
    }

    func unregister(urls: [String]) {
        lock.lock()
        for url in urls {
            responses.removeValue(forKey: url)
        }
        lock.unlock()
    }

    func response(for url: String) -> MockHTTPResponse? {
        lock.lock()
        let result = responses[url]
        lock.unlock()
        return result
    }
}

private final class MockUpdaterURLProtocol: URLProtocol {
    static let store = MockUpdaterStore()

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host?.lowercased() else { return false }
        return host.hasSuffix(".creditshow.local")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let mock = Self.store.response(for: url.absoluteString)
            ?? MockHTTPResponse(statusCode: 404, body: Data(), finalUrl: nil)
        let responseUrl = mock.finalUrl ?? url
        guard let http = HTTPURLResponse(
            url: responseUrl,
            statusCode: mock.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotParseResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !mock.body.isEmpty {
            client?.urlProtocol(self, didLoad: mock.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
