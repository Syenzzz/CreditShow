import CryptoKit
import Foundation

public enum UpdateCheckStatus: Equatable, Sendable {
    case upToDate
    case updateAvailable
    case failed
}

public struct ReleaseUpdateInfo: Equatable, Sendable {
    public let tagName: String
    public let version: String
    public let title: String
    public let releaseNotes: String
    public let releasePageUrl: String
    public let downloadUrl: String?
    public let assetName: String?
    public let assetSizeBytes: Int64?
    public let expectedSha256: String?
    public let publishedAtUtc: Date?

    public init(
        tagName: String,
        version: String,
        title: String,
        releaseNotes: String,
        releasePageUrl: String,
        downloadUrl: String?,
        assetName: String?,
        assetSizeBytes: Int64?,
        expectedSha256: String?,
        publishedAtUtc: Date?
    ) {
        self.tagName = tagName
        self.version = version
        self.title = title
        self.releaseNotes = releaseNotes
        self.releasePageUrl = releasePageUrl
        self.downloadUrl = downloadUrl
        self.assetName = assetName
        self.assetSizeBytes = assetSizeBytes
        self.expectedSha256 = expectedSha256
        self.publishedAtUtc = publishedAtUtc
    }
}

public struct UpdateCheckResult: Equatable, Sendable {
    public let status: UpdateCheckStatus
    public let currentVersion: String
    public let release: ReleaseUpdateInfo?
    public let errorMessage: String?

    public init(
        status: UpdateCheckStatus,
        currentVersion: String,
        release: ReleaseUpdateInfo? = nil,
        errorMessage: String? = nil
    ) {
        self.status = status
        self.currentVersion = currentVersion
        self.release = release
        self.errorMessage = errorMessage
    }
}

public struct UpdateDownloadProgress: Equatable, Sendable {
    public let bytesReceived: Int64
    public let totalBytes: Int64?
    public let stage: String
    public let bytesPerSecond: Double?

    public var fraction: Double? {
        guard let total = totalBytes, total > 0 else { return nil }
        return QuotaMath.clamp(Double(bytesReceived) / Double(total), min: 0.0, max: 1.0)
    }

    public init(bytesReceived: Int64, totalBytes: Int64?, stage: String, bytesPerSecond: Double? = nil) {
        self.bytesReceived = bytesReceived
        self.totalBytes = totalBytes
        self.stage = stage
        self.bytesPerSecond = bytesPerSecond
    }
}

public struct PreparedMacUpdate: Equatable, Sendable {
    public let sourceBundlePath: String
    public let targetBundlePath: String
    public let scriptPath: String
    public let cleanupDirectory: String
    public let isAppBundle: Bool
}

public struct AppVersion: Comparable, Equatable, Hashable, CustomStringConvertible, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let preRelease: String?

    public init(major: Int, minor: Int, patch: Int, preRelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.preRelease = preRelease
    }

    public static func parse(_ raw: String?) -> AppVersion? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        if let plusIdx = text.firstIndex(of: "+") {
            text = String(text[..<plusIdx])
        }
        var preRelease: String?
        if let dashIdx = text.firstIndex(of: "-") {
            let pre = String(text[text.index(after: dashIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            preRelease = pre.isEmpty ? nil : pre
            text = String(text[..<dashIdx])
        }

        let parts = text.split(separator: ".").map(String.init)
        guard parts.count >= 2 && parts.count <= 4,
              let major = Int(parts[0]), major >= 0,
              let minor = Int(parts[1]), minor >= 0
        else {
            return nil
        }
        var patch = 0
        if parts.count >= 3 {
            guard let p = Int(parts[2]), p >= 0 else { return nil }
            patch = p
        }
        return AppVersion(major: major, minor: minor, patch: patch, preRelease: preRelease)
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        let lEmpty = lhs.preRelease?.isEmpty ?? true
        let rEmpty = rhs.preRelease?.isEmpty ?? true
        if lEmpty && rEmpty { return false }
        if lEmpty { return false }
        if rEmpty { return true }
        return comparePreRelease(lhs.preRelease!, rhs.preRelease!) < 0
    }

    private static func comparePreRelease(_ left: String, _ right: String) -> Int {
        let lp = left.split(separator: ".").map(String.init)
        let rp = right.split(separator: ".").map(String.init)
        let len = min(lp.count, rp.count)
        for i in 0..<len {
            let lNum = Int(lp[i])
            let rNum = Int(rp[i])
            let cmp: Int
            if let l = lNum, let r = rNum {
                cmp = l == r ? 0 : (l < r ? -1 : 1)
            } else if (lNum != nil) != (rNum != nil) {
                cmp = lNum != nil ? -1 : 1
            } else {
                let ord = lp[i].caseInsensitiveCompare(rp[i])
                cmp = ord == .orderedSame ? 0 : (ord == .orderedAscending ? -1 : 1)
            }
            if cmp != 0 { return cmp }
        }
        return lp.count == rp.count ? 0 : (lp.count < rp.count ? -1 : 1)
    }

    public var isPreRelease: Bool {
        !(preRelease?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    public var description: String {
        if let pre = preRelease, !pre.isEmpty {
            return "\(major).\(minor).\(patch)-\(pre)"
        }
        return "\(major).\(minor).\(patch)"
    }

    public var tag: String { "v\(description)" }
}

public final class AppUpdater: @unchecked Sendable {
    public static let repositoryOwner = "Syenzzz"
    public static let repositoryName = "CreditShow"
    public static let repositoryUrl = "https://github.com/\(repositoryOwner)/\(repositoryName)"
    public static let latestReleaseApiUrl = "https://api.github.com/repos/\(repositoryOwner)/\(repositoryName)/releases/latest"
    public static let latestReleaseManifestUrl = "https://github.com/\(repositoryOwner)/\(repositoryName)/releases/latest/download/latest.json"
    public static let latestReleaseWebUrl = "https://github.com/\(repositoryOwner)/\(repositoryName)/releases/latest"
    public static let isAutomaticReplacementEnabled = false

    private let session: URLSession
    private let apiUrl: String
    private let webLatestUrl: String
    private let latestManifestUrl: String
    private let currentArch: String

    public init(
        session: URLSession? = nil,
        apiUrl: String = AppUpdater.latestReleaseApiUrl,
        webLatestUrl: String = AppUpdater.latestReleaseWebUrl,
        latestManifestUrl: String = AppUpdater.latestReleaseManifestUrl,
        currentArch: String = AppUpdater.detectCurrentArch()
    ) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 20
            cfg.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: cfg)
        }
        self.apiUrl = apiUrl
        self.webLatestUrl = webLatestUrl
        self.latestManifestUrl = latestManifestUrl
        self.currentArch = currentArch
    }

    public static func detectCurrentArch() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x64"
        #endif
    }

    public static func currentVersion(infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> String {
        if let customRaw = infoDictionary?["CreditShowVersion"] as? String,
           let parsed = AppVersion.parse(customRaw)
        {
            return parsed.description
        }
        if let raw = infoDictionary?["CFBundleShortVersionString"] as? String,
           let parsed = AppVersion.parse(raw)
        {
            return parsed.description
        }
        return "1.0.3"
    }

    public static func trustedReleasePageUrl(_ raw: String?) -> URL {
        let fallback = URL(string: latestReleaseWebUrl)!
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: trimmed),
              url.scheme?.caseInsensitiveCompare("https") == .orderedSame,
              url.host?.caseInsensitiveCompare("github.com") == .orderedSame
        else {
            return fallback
        }
        let expectedPrefix = "/\(repositoryOwner)/\(repositoryName)/releases"
        let path = url.path
        if path.caseInsensitiveCompare(expectedPrefix) == .orderedSame
            || path.lowercased().hasPrefix(expectedPrefix.lowercased() + "/")
        {
            return url
        }
        return fallback
    }

    public static func isNewerVersion(current: String, candidate: String) -> Bool {
        guard let c = AppVersion.parse(current), let n = AppVersion.parse(candidate) else {
            return false
        }
        return n > c
    }

    public func checkForUpdates(currentVersion: String? = nil) async -> UpdateCheckResult {
        let rawCurrent = currentVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedCurrent = AppVersion.parse(rawCurrent) ?? AppVersion.parse(Self.currentVersion()) ?? AppVersion(major: 1, minor: 0, patch: 0)

        if let manifestResult = await tryCheckViaManifest(current: parsedCurrent) {
            return manifestResult
        }

        guard let url = URL(string: apiUrl) else {
            return UpdateCheckResult(status: .failed, currentVersion: parsedCurrent.description, errorMessage: "无效的更新地址。")
        }

        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("CreditShow/\(parsedCurrent.description)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return UpdateCheckResult(status: .failed, currentVersion: parsedCurrent.description, errorMessage: "无法读取更新服务器响应。")
            }
            if http.statusCode == 403 || http.statusCode == 429 {
                return await checkViaWebRedirectFallback(current: parsedCurrent)
            }
            if http.statusCode == 404 {
                return UpdateCheckResult(status: .upToDate, currentVersion: parsedCurrent.description)
            }
            guard (200..<300).contains(http.statusCode) else {
                return UpdateCheckResult(status: .failed, currentVersion: parsedCurrent.description, errorMessage: "检查更新失败（HTTP \(http.statusCode)）")
            }

            let release = Self.parseLatestReleaseJson(data: data, arch: currentArch)
            return Self.buildCheckResult(current: parsedCurrent, release: release)
        } catch {
            return UpdateCheckResult(status: .failed, currentVersion: parsedCurrent.description, errorMessage: "无法连接更新服务器：\(error.localizedDescription)")
        }
    }

    private func tryCheckViaManifest(current: AppVersion) async -> UpdateCheckResult? {
        guard let url = URL(string: latestManifestUrl) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("CreditShow/\(current.description)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            guard let release = Self.parseLatestReleaseJson(data: data, arch: currentArch) else {
                return nil
            }
            return Self.buildCheckResult(current: current, release: release)
        } catch {
            return nil
        }
    }

    private func checkViaWebRedirectFallback(current: AppVersion) async -> UpdateCheckResult {
        guard let url = URL(string: webLatestUrl) else {
            return UpdateCheckResult(status: .failed, currentVersion: current.description, errorMessage: "GitHub API 请求受限。")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("CreditShow/\(current.description)", forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let finalUrl = http.url,
                  let tag = Self.extractTagFromReleaseUrl(finalUrl),
                  let remoteVer = AppVersion.parse(tag),
                  !remoteVer.isPreRelease
            else {
                return UpdateCheckResult(status: .upToDate, currentVersion: current.description)
            }

            let release = ReleaseUpdateInfo(
                tagName: tag,
                version: remoteVer.description,
                title: "CreditShow \(tag)",
                releaseNotes: "",
                releasePageUrl: Self.trustedReleasePageUrl(finalUrl.absoluteString).absoluteString,
                downloadUrl: nil,
                assetName: nil,
                assetSizeBytes: nil,
                expectedSha256: nil,
                publishedAtUtc: nil
            )
            return Self.buildCheckResult(current: current, release: release)
        } catch {
            return UpdateCheckResult(status: .failed, currentVersion: current.description, errorMessage: "无法连接 GitHub：\(error.localizedDescription)")
        }
    }

    public static func extractTagFromReleaseUrl(_ url: URL) -> String? {
        let marker = "/releases/tag/"
        let path = url.path
        guard let range = path.range(of: marker, options: .caseInsensitive) else { return nil }
        let tail = String(path[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let decoded = tail.removingPercentEncoding ?? tail
        return decoded.isEmpty ? nil : decoded
    }

    public static func parseLatestReleaseJson(data: Data, arch: String = detectCurrentArch()) -> ReleaseUpdateInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return nil
        }
        if JsonObjectHelper.bool(root, keys: ["draft"]) == true || JsonObjectHelper.bool(root, keys: ["prerelease"]) == true {
            return nil
        }
        guard let tagName = JsonObjectHelper.string(root, keys: ["tag_name"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              let parsed = AppVersion.parse(tagName),
              !parsed.isPreRelease
        else {
            return nil
        }

        let title = JsonObjectHelper.string(root, keys: ["name"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "CreditShow \(tagName)"
        let body = (root["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let encodedTag = tagName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tagName
        let rawHtmlUrl = JsonObjectHelper.string(root, keys: ["html_url"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "\(repositoryUrl)/releases/tag/\(encodedTag)"
        let htmlUrl = trustedReleasePageUrl(rawHtmlUrl).absoluteString
        let publishedAt = JsonObjectHelper.timestamp(root, keys: ["published_at"])

        let selected = selectBestMacZipAsset(root: root, arch: arch)

        return ReleaseUpdateInfo(
            tagName: tagName,
            version: parsed.description,
            title: title,
            releaseNotes: body,
            releasePageUrl: htmlUrl,
            downloadUrl: selected.url,
            assetName: selected.name,
            assetSizeBytes: selected.size,
            expectedSha256: selected.sha256,
            publishedAtUtc: publishedAt
        )
    }

    private static func selectBestMacZipAsset(
        root: [String: Any],
        arch: String
    ) -> (url: String?, name: String?, size: Int64?, sha256: String?) {
        var candidates: [[String: Any]] = []
        if let macPkg = root["macos_package"] as? [String: Any] {
            candidates.append(macPkg)
        }
        if let assets = root["assets"] as? [Any] {
            for item in assets {
                if let dict = item as? [String: Any] {
                    candidates.append(dict)
                }
            }
        }

        var bestScore = Int.min
        var best: (String?, String?, Int64?, String?) = (nil, nil, nil, nil)

        for asset in candidates {
            guard let name = JsonObjectHelper.string(asset, keys: ["name"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let urlStr = JsonObjectHelper.string(asset, keys: ["browser_download_url"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  name.lowercased().hasSuffix(".zip"),
                  !name.lowercased().hasPrefix("patch-"),
                  let url = URL(string: urlStr),
                  url.scheme?.caseInsensitiveCompare("https") == .orderedSame
            else {
                continue
            }

            let score = scoreMacZipAsset(name: name, arch: arch)
            if score > 0 && score > bestScore {
                bestScore = score
                let size = JsonObjectHelper.int64(asset, keys: ["size"])
                let sha256 = parseSha256Digest(JsonObjectHelper.string(asset, keys: ["digest"]))
                best = (urlStr, name, size, sha256)
            }
        }

        return best
    }

    public static func scoreMacZipAsset(name: String, arch: String) -> Int {
        let lower = name.lowercased()
        if lower.contains("win-") || lower.contains("win32") || lower.contains("win64") || lower.contains("windows") || lower.contains("linux") {
            return -200
        }
        let isMac = lower.contains("macos") || lower.contains("osx") || lower.contains("darwin")
        guard isMac else { return -100 }

        var score = 0
        if lower.contains("universal") {
            score += 120
        } else if arch == "arm64" {
            if lower.contains("arm64") || lower.contains("aarch64") {
                score += 110
            } else if lower.contains("x64") || lower.contains("x86_64") || lower.contains("intel") {
                score -= 100
            } else {
                score += 40
            }
        } else {
            if lower.contains("x64") || lower.contains("x86_64") || lower.contains("intel") {
                score += 110
            } else if lower.contains("arm64") || lower.contains("aarch64") {
                score -= 100
            } else {
                score += 40
            }
        }

        if lower.contains("creditshow") {
            score += 20
        }
        return score
    }

    public static func parseSha256Digest(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.lowercased().hasPrefix("sha256:")
        else {
            return nil
        }
        let hex = String(trimmed.dropFirst("sha256:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return hex.isEmpty ? nil : hex.lowercased()
    }

    public static func computeFileSha256Hex(url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func validateZipEntries(zipURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-Z1", zipURL.path]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let listing = String(data: outData, encoding: .utf8) else {
            throw NSError(domain: "AppUpdater", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法校验更新压缩包目录结构。"])
        }

        for rawLine in listing.components(separatedBy: .newlines) {
            let entry = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if entry.isEmpty { continue }
            if entry.hasPrefix("/") || entry.hasPrefix("\\") || entry.split(separator: "/").contains("..") {
                throw NSError(domain: "AppUpdater", code: 3, userInfo: [NSLocalizedDescriptionKey: "更新包包含非法路径：\(entry)"])
            }
        }
    }

    public static func extractZipSafely(zipURL: URL, destinationDir: URL) throws {
        try validateZipEntries(zipURL: zipURL)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-xk", zipURL.path, destinationDir.path]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "AppUpdater", code: 4, userInfo: [NSLocalizedDescriptionKey: "解压更新包失败。"])
        }
    }

    public static func resolveStagedAppBundle(stagingRoot: URL) -> URL? {
        let direct = stagingRoot.appendingPathComponent("CreditShow.app")
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: direct.path, isDirectory: &isDir), isDir.boolValue {
            return direct
        }
        guard let children = try? FileManager.default.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: nil) else {
            return nil
        }
        if let app = children.first(where: { $0.pathExtension.caseInsensitiveCompare("app") == .orderedSame }) {
            return app
        }
        for child in children {
            let nested = child.appendingPathComponent("CreditShow.app")
            if FileManager.default.fileExists(atPath: nested.path, isDirectory: &isDir), isDir.boolValue {
                return nested
            }
        }
        return nil
    }

    public func downloadAndPrepareUpdate(
        release: ReleaseUpdateInfo,
        updatesRootDirectory: URL,
        targetAppBundlePath: String,
        progress: (@Sendable (UpdateDownloadProgress) -> Void)? = nil
    ) async throws -> PreparedMacUpdate {
        guard Self.isAutomaticReplacementEnabled else {
            throw NSError(
                domain: "AppUpdater",
                code: 20,
                userInfo: [NSLocalizedDescriptionKey: "当前 macOS 版本仅支持前往 GitHub 发布页手动下载安装，已禁用自动下载替换。"]
            )
        }

        guard let urlStr = release.downloadUrl,
              let downloadUrl = URL(string: urlStr),
              downloadUrl.scheme?.caseInsensitiveCompare("https") == .orderedSame
        else {
            throw NSError(domain: "AppUpdater", code: 10, userInfo: [NSLocalizedDescriptionKey: "当前发布版本未包含可自动下载的 macOS 安装包，请打开发布页手动下载。"])
        }

        let targetURL = URL(fileURLWithPath: targetAppBundlePath).standardizedFileURL
        let parentDir = targetURL.deletingLastPathComponent()
        try ensureDirectoryWritable(parentDir)

        let safeTag = sanitizePathSegment(release.tagName)
        let tagDir = updatesRootDirectory.appendingPathComponent(safeTag, isDirectory: true)
        let zipPath = tagDir.appendingPathComponent("package.zip")
        let tempZipPath = tagDir.appendingPathComponent("package.\(UUID().uuidString).tmp")
        let stagingRoot = tagDir.appendingPathComponent("staging", isDirectory: true)

        try FileManager.default.createDirectory(at: tagDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempZipPath) }

        progress?(UpdateDownloadProgress(bytesReceived: 0, totalBytes: release.assetSizeBytes, stage: "正在连接下载服务器…"))
        try await downloadFile(from: downloadUrl, to: tempZipPath, expectedSize: release.assetSizeBytes, progress: progress)

        if let expectedSha = release.expectedSha256, !expectedSha.isEmpty {
            progress?(UpdateDownloadProgress(bytesReceived: 1, totalBytes: 1, stage: "正在校验文件完整性…"))
            let actual = try Self.computeFileSha256Hex(url: tempZipPath)
            if actual.caseInsensitiveCompare(expectedSha) != .orderedSame {
                throw NSError(domain: "AppUpdater", code: 11, userInfo: [NSLocalizedDescriptionKey: "更新包校验失败（SHA-256 不匹配），请重试或从发布页手动下载。"])
            }
        }

        if FileManager.default.fileExists(atPath: zipPath.path) {
            try FileManager.default.removeItem(at: zipPath)
        }
        try FileManager.default.moveItem(at: tempZipPath, to: zipPath)

        progress?(UpdateDownloadProgress(bytesReceived: 1, totalBytes: 1, stage: "正在解压更新文件…"))
        if FileManager.default.fileExists(atPath: stagingRoot.path) {
            try FileManager.default.removeItem(at: stagingRoot)
        }
        try Self.extractZipSafely(zipURL: zipPath, destinationDir: stagingRoot)

        guard let stagedApp = Self.resolveStagedAppBundle(stagingRoot: stagingRoot) else {
            throw NSError(domain: "AppUpdater", code: 12, userInfo: [NSLocalizedDescriptionKey: "更新包内未找到 CreditShow.app，请从发布页手动下载。"])
        }

        let scriptURL = updatesRootDirectory.appendingPathComponent("apply-update.sh")
        try Self.writeApplyUpdateScript(to: scriptURL)

        return PreparedMacUpdate(
            sourceBundlePath: stagedApp.path,
            targetBundlePath: targetURL.path,
            scriptPath: scriptURL.path,
            cleanupDirectory: tagDir.path,
            isAppBundle: targetURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame
        )
    }

    public static func launchPreparedUpdate(_ prepared: PreparedMacUpdate, currentPid: Int32 = ProcessInfo.processInfo.processIdentifier) throws {
        guard isAutomaticReplacementEnabled else {
            throw NSError(
                domain: "AppUpdater",
                code: 21,
                userInfo: [NSLocalizedDescriptionKey: "当前 macOS 版本已禁用自动替换重启，请前往 GitHub 发布页手动安装。"]
            )
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            prepared.scriptPath,
            String(currentPid),
            prepared.sourceBundlePath,
            prepared.targetBundlePath,
            prepared.cleanupDirectory
        ]
        process.standardInput = nil
        process.standardOutput = nil
        process.standardError = nil
        try process.run()
    }

    private func downloadFile(
        from url: URL,
        to destination: URL,
        expectedSize: Int64?,
        progress: (@Sendable (UpdateDownloadProgress) -> Void)?
    ) async throws {
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.setValue("CreditShow/\(Self.currentVersion())", forHTTPHeaderField: "User-Agent")

        let (asyncBytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "AppUpdater", code: 13, userInfo: [NSLocalizedDescriptionKey: "下载更新包失败。"])
        }

        let totalBytes: Int64? = http.expectedContentLength > 0 ? http.expectedContentLength : expectedSize
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(128 * 1024)
        var received: Int64 = 0
        let startTime = Date()
        var lastReport = startTime
        var lastBytes: Int64 = 0
        var smoothedSpeed: Double = 0

        for try await byte in asyncBytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)

                let now = Date()
                let dt = now.timeIntervalSince(lastReport)
                if dt >= 0.08 {
                    let instant = Double(received - lastBytes) / dt
                    smoothedSpeed = smoothedSpeed <= 0 ? instant : (0.35 * instant + 0.65 * smoothedSpeed)
                    lastReport = now
                    lastBytes = received
                    progress?(UpdateDownloadProgress(bytesReceived: received, totalBytes: totalBytes, stage: "正在下载更新包…", bytesPerSecond: smoothedSpeed))
                }
            }
        }

        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
        }
        let elapsed = max(0.01, Date().timeIntervalSince(startTime))
        let avgSpeed = Double(received) / elapsed
        progress?(UpdateDownloadProgress(bytesReceived: received, totalBytes: totalBytes, stage: "正在下载更新包…", bytesPerSecond: smoothedSpeed > 0 ? smoothedSpeed : avgSpeed))
    }

    private func ensureDirectoryWritable(_ dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let probe = dir.appendingPathComponent(".creditshow-write-test-\(UUID().uuidString).tmp")
        do {
            try Data().write(to: probe)
            try? FileManager.default.removeItem(at: probe)
        } catch {
            throw NSError(domain: "AppUpdater", code: 14, userInfo: [NSLocalizedDescriptionKey: "当前程序目录无写入权限，请打开发布页手动下载替换。"])
        }
    }

    public static func writeApplyUpdateScript(to url: URL) throws {
        guard isAutomaticReplacementEnabled else {
            throw NSError(
                domain: "AppUpdater",
                code: 22,
                userInfo: [NSLocalizedDescriptionKey: "当前 macOS 版本已禁用自动替换脚本。"]
            )
        }
        let script = """
        #!/bin/sh
        set -eu
        echo "Automatic in-place replacement is disabled in this build." >&2
        exit 1
        """
        try AtomicJsonStore.saveRawUtf8(script, to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private static func buildCheckResult(current: AppVersion, release: ReleaseUpdateInfo?) -> UpdateCheckResult {
        guard let release, let remote = AppVersion.parse(release.version), !remote.isPreRelease else {
            return UpdateCheckResult(status: .upToDate, currentVersion: current.description)
        }
        return UpdateCheckResult(
            status: remote > current ? .updateAvailable : .upToDate,
            currentVersion: current.description,
            release: release
        )
    }

    private func sanitizePathSegment(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        var out = ""
        for scalar in value.unicodeScalars {
            if allowed.contains(scalar) && !(scalar == "." && out.isEmpty) {
                out.unicodeScalars.append(scalar)
            } else {
                out.append("_")
            }
        }
        return out.isEmpty ? "latest" : out
    }
}
