import Darwin
import Foundation

public enum DockEdge: String, Codable, Hashable, Sendable {
    case none
    case left
    case right
    case top
    case bottom
}

public struct CreditShowPaths: Equatable, Sendable {
    public let dataDirectory: URL
    public let claudeSettingsPath: URL
    public let claudeUserStatePath: URL

    public var settingsPath: URL { dataDirectory.appendingPathComponent("settings.json") }
    public var snapshotsCachePath: URL { dataDirectory.appendingPathComponent("snapshots.json") }
    public var claudeBridgeSnapshotPath: URL { dataDirectory.appendingPathComponent("claude-statusline-snapshot.json") }
    public var updatesDirectory: URL { dataDirectory.appendingPathComponent("updates", isDirectory: true) }
    public var claudeStatusLineBackupPath: URL { resolveClaudeStatusLineBackupPath() }

    public init(
        dataDirectory: URL? = nil,
        claudeSettingsPath: URL? = nil,
        claudeUserStatePath: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let defaultDataDir = home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("CreditShow", isDirectory: true)

        let envDataDir = Self.normalizeEnvPath(environment["CREDITSHOW_DATA_DIR"])
        let envClaudeSettings = Self.normalizeEnvPath(environment["CREDITSHOW_CLAUDE_SETTINGS"])
        let envClaudeUserState = Self.normalizeEnvPath(environment["CREDITSHOW_CLAUDE_USER_STATE"])
        let claudeConfigDir = Self.normalizeEnvPath(environment["CLAUDE_CONFIG_DIR"])

        if let dataDirectory {
            self.dataDirectory = dataDirectory.standardizedFileURL
        } else if let envDataDir {
            self.dataDirectory = URL(fileURLWithPath: envDataDir, isDirectory: true).standardizedFileURL
        } else {
            self.dataDirectory = defaultDataDir.standardizedFileURL
        }

        if let claudeSettingsPath {
            self.claudeSettingsPath = claudeSettingsPath.standardizedFileURL
        } else if let envClaudeSettings {
            self.claudeSettingsPath = URL(fileURLWithPath: envClaudeSettings).standardizedFileURL
        } else if let claudeConfigDir {
            self.claudeSettingsPath = URL(fileURLWithPath: claudeConfigDir, isDirectory: true)
                .appendingPathComponent("settings.json").standardizedFileURL
        } else {
            self.claudeSettingsPath = home
                .appendingPathComponent(".claude", isDirectory: true)
                .appendingPathComponent("settings.json").standardizedFileURL
        }

        if let claudeUserStatePath {
            self.claudeUserStatePath = claudeUserStatePath.standardizedFileURL
        } else if let envClaudeUserState {
            self.claudeUserStatePath = URL(fileURLWithPath: envClaudeUserState).standardizedFileURL
        } else if let claudeConfigDir {
            self.claudeUserStatePath = URL(fileURLWithPath: claudeConfigDir, isDirectory: true)
                .appendingPathComponent(".claude.json").standardizedFileURL
        } else {
            self.claudeUserStatePath = home
                .appendingPathComponent(".claude.json").standardizedFileURL
        }
    }

    private func resolveClaudeStatusLineBackupPath() -> URL {
        let defaultSettings = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("settings.json").standardizedFileURL

        if claudeSettingsPath.path == defaultSettings.path {
            return dataDirectory.appendingPathComponent("claude-statusline-backup.json")
        }

        let scope = AccountFingerprint.computeScoped("claude-settings", [claudeSettingsPath.path]) ?? "custom"
        return dataDirectory.appendingPathComponent("claude-statusline-backup-\(scope).json")
    }

    private static func normalizeEnvPath(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.count >= 2 && trimmed.first == "\"" && trimmed.last == "\"" {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty else { return nil }
        return (trimmed as NSString).expandingTildeInPath
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public static let allServices: [ServiceId] = [.codex, .antigravity, .claude]
    public static let defaultVisibleServices: [ServiceId] = [.codex, .antigravity]
    public static let antigravityPlanOptions: [String] = ["Free", "Plus", "Pro", "Ultra"]

    public var windowLeft: Double?
    public var windowTop: Double?
    public var windowWidth: Double
    public var topmost: Bool
    public var snapToEdge: Bool
    public var launchAtStartup: Bool
    public var dockedEdge: DockEdge
    public var autoRefreshMinutes: Int
    public var visibleServices: [ServiceId]?
    public var serviceOrder: [ServiceId]?
    public var antigravityPlanLabel: String?
    public var ignoredUpdateVersion: String?
    public var codexExecutablePath: String?
    public var agyExecutablePath: String?
    public var claudeExecutablePath: String?

    public init(
        windowLeft: Double? = nil,
        windowTop: Double? = nil,
        windowWidth: Double = WindowPlacementHelper.dockWindowWidth,
        topmost: Bool = true,
        snapToEdge: Bool = true,
        launchAtStartup: Bool = false,
        dockedEdge: DockEdge = .right,
        autoRefreshMinutes: Int = 5,
        visibleServices: [ServiceId]? = nil,
        serviceOrder: [ServiceId]? = nil,
        antigravityPlanLabel: String? = nil,
        ignoredUpdateVersion: String? = nil,
        codexExecutablePath: String? = nil,
        agyExecutablePath: String? = nil,
        claudeExecutablePath: String? = nil
    ) {
        self.windowLeft = windowLeft
        self.windowTop = windowTop
        self.windowWidth = windowWidth
        self.topmost = topmost
        self.snapToEdge = snapToEdge
        self.launchAtStartup = launchAtStartup
        self.dockedEdge = dockedEdge
        self.autoRefreshMinutes = autoRefreshMinutes
        self.visibleServices = visibleServices
        self.serviceOrder = serviceOrder
        self.antigravityPlanLabel = antigravityPlanLabel
        self.ignoredUpdateVersion = ignoredUpdateVersion
        self.codexExecutablePath = codexExecutablePath
        self.agyExecutablePath = agyExecutablePath
        self.claudeExecutablePath = claudeExecutablePath
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        windowLeft = try c.decodeIfPresent(Double.self, forKey: .windowLeft)
        windowTop = try c.decodeIfPresent(Double.self, forKey: .windowTop)
        windowWidth = try c.decodeIfPresent(Double.self, forKey: .windowWidth) ?? WindowPlacementHelper.dockWindowWidth
        topmost = try c.decodeIfPresent(Bool.self, forKey: .topmost) ?? true
        snapToEdge = try c.decodeIfPresent(Bool.self, forKey: .snapToEdge) ?? true
        launchAtStartup = try c.decodeIfPresent(Bool.self, forKey: .launchAtStartup) ?? false
        dockedEdge = try c.decodeIfPresent(DockEdge.self, forKey: .dockedEdge) ?? .right
        autoRefreshMinutes = try c.decodeIfPresent(Int.self, forKey: .autoRefreshMinutes) ?? 5
        visibleServices = try c.decodeIfPresent([ServiceId].self, forKey: .visibleServices)
        serviceOrder = try c.decodeIfPresent([ServiceId].self, forKey: .serviceOrder)
        antigravityPlanLabel = try c.decodeIfPresent(String.self, forKey: .antigravityPlanLabel)
        ignoredUpdateVersion = try c.decodeIfPresent(String.self, forKey: .ignoredUpdateVersion)
        codexExecutablePath = try c.decodeIfPresent(String.self, forKey: .codexExecutablePath)
        agyExecutablePath = try c.decodeIfPresent(String.self, forKey: .agyExecutablePath)
        claudeExecutablePath = try c.decodeIfPresent(String.self, forKey: .claudeExecutablePath)
    }

    public static func normalizeServiceOrder(_ order: [ServiceId]?) -> [ServiceId] {
        var normalized: [ServiceId] = []
        if let order {
            for service in order where allServices.contains(service) && !normalized.contains(service) {
                normalized.append(service)
            }
        }
        for service in allServices where !normalized.contains(service) {
            normalized.append(service)
        }
        return normalized
    }

    public func normalizedServiceOrder() -> [ServiceId] {
        Self.normalizeServiceOrder(serviceOrder)
    }

    public static func normalizeAntigravityPlanLabel(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return antigravityPlanOptions.first { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    public func normalizedVisibleServices() -> [ServiceId] {
        let order = normalizedServiceOrder()
        let source = Set(visibleServices ?? Self.defaultVisibleServices)
        let normalized = order.filter { source.contains($0) }
        return normalized.isEmpty ? [order[0]] : normalized
    }

    public func withServiceVisibility(_ service: ServiceId, visible: Bool) -> AppSettings {
        var current = normalizedVisibleServices()
        if visible {
            if !current.contains(service) {
                current.append(service)
            }
        } else if current.count > 1 {
            current.removeAll { $0 == service }
        }
        let currentSet = Set(current)
        let ordered = normalizedServiceOrder().filter { currentSet.contains($0) }
        var copy = self
        copy.visibleServices = ordered
        return copy
    }

    public func withServiceOrder(_ order: [ServiceId]) -> AppSettings {
        let normalizedOrder = Self.normalizeServiceOrder(order)
        let source = Set(visibleServices ?? Self.defaultVisibleServices)
        var orderedVisible = normalizedOrder.filter { source.contains($0) }
        if orderedVisible.isEmpty {
            orderedVisible = [normalizedOrder[0]]
        }
        var copy = self
        copy.serviceOrder = normalizedOrder
        copy.visibleServices = orderedVisible
        return copy
    }
}

/// Top-left origin coordinate bounds (matching desktop logical DIPs across monitors).
public struct RectBounds: Equatable, Hashable, Sendable {
    public let left: Double
    public let top: Double
    public let width: Double
    public let height: Double

    public var right: Double { left + width }
    public var bottom: Double { top + height }

    public init(left: Double, top: Double, width: Double, height: Double) {
        self.left = left
        self.top = top
        self.width = width
        self.height = height
    }
}

public enum WindowPlacementHelper {
    public static let shadowMargin: Double = 20
    public static let edgeGap: Double = 0
    public static let dockCardWidth: Double = 60
    public static let dockWindowWidth: Double = dockCardWidth + shadowMargin * 2
    public static let verticalEdgeSnapThreshold: Double = 78
    public static let horizontalEdgePreviewThreshold: Double = 58
    private static let previewHysteresis: Double = 16
    private static let inset: Double = edgeGap - shadowMargin

    public static func isHorizontalEdge(_ edge: DockEdge) -> Bool {
        edge == .top || edge == .bottom
    }

    public static func resolvePlacement(
        savedLeft: Double?,
        savedTop: Double?,
        windowWidth: Double,
        windowHeight: Double,
        snapToEdge: Bool,
        preferredEdge: DockEdge,
        workAreas: [RectBounds],
        primaryWorkArea: RectBounds
    ) -> (left: Double, top: Double, edge: DockEdge) {
        let w = windowWidth.isFinite && windowWidth > 0 ? windowWidth : dockWindowWidth
        let h = windowHeight.isFinite && windowHeight > 0 ? windowHeight : 162

        guard let savedLeft, let savedTop, savedLeft.isFinite, savedTop.isFinite else {
            let defaultLeft = max(primaryWorkArea.left + inset, primaryWorkArea.right - w - inset)
            let defaultTop = primaryWorkArea.top + max(16, (primaryWorkArea.height - h) * 0.28)
            return (defaultLeft, clampY(defaultTop, height: h, area: primaryWorkArea), snapToEdge ? .right : .none)
        }

        let target = findBestWorkArea(left: savedLeft, top: savedTop, width: w, height: h, workAreas: workAreas, primary: primaryWorkArea)
        let left = clampX(savedLeft, width: w, area: target)
        let top = clampY(savedTop, height: h, area: target)

        guard snapToEdge else {
            return (left, top, .none)
        }

        return anchorToEdge(left: left, top: top, width: w, height: h, edge: preferredEdge, area: target)
    }

    public static func snapAfterDrag(
        currentLeft: Double,
        currentTop: Double,
        windowWidth: Double,
        windowHeight: Double,
        snapToEdge: Bool,
        workAreas: [RectBounds],
        primaryWorkArea: RectBounds
    ) -> (left: Double, top: Double, edge: DockEdge) {
        let w = windowWidth.isFinite && windowWidth > 0 ? windowWidth : dockWindowWidth
        let h = windowHeight.isFinite && windowHeight > 0 ? windowHeight : 162
        let target = findBestWorkArea(left: currentLeft, top: currentTop, width: w, height: h, workAreas: workAreas, primary: primaryWorkArea)
        let left = clampX(currentLeft, width: w, area: target)
        let top = clampY(currentTop, height: h, area: target)
        return snapToEdge ? snapToNearestEdge(left: left, top: top, width: w, height: h, area: target) : (left, top, .none)
    }

    public static func detectPreviewEdge(
        centerX: Double,
        centerY: Double,
        bodyThickness: Double,
        currentPreview: DockEdge,
        workAreas: [RectBounds],
        primaryWorkArea: RectBounds
    ) -> (edge: DockEdge, distance: Double) {
        let half = max(10, bodyThickness / 2.0)
        let target = findBestWorkArea(left: centerX - half, top: centerY - half, width: half * 2, height: half * 2, workAreas: workAreas, primary: primaryWorkArea)

        let distLeft = max(0, (centerX - half) - target.left)
        let distRight = max(0, target.right - (centerX + half))
        let distTop = max(0, (centerY - half) - target.top)
        let distBottom = max(0, target.bottom - (centerY + half))

        let vertThreshold = isHorizontalEdge(currentPreview) ? verticalEdgeSnapThreshold + previewHysteresis : verticalEdgeSnapThreshold
        let horizThreshold = (currentPreview == .left || currentPreview == .right) ? horizontalEdgePreviewThreshold + previewHysteresis : horizontalEdgePreviewThreshold

        let minVert = min(distTop, distBottom)
        let minHoriz = min(distLeft, distRight)

        if minVert <= vertThreshold && minVert <= minHoriz + (isHorizontalEdge(currentPreview) ? 14 : 0) {
            return distTop <= distBottom ? (.top, distTop) : (.bottom, distBottom)
        }

        if minHoriz <= horizThreshold {
            return distLeft <= distRight ? (.left, distLeft) : (.right, distRight)
        }

        return (.none, min(minVert, minHoriz))
    }

    public static func snapAfterDragOriented(
        centerX: Double,
        centerY: Double,
        verticalWindowWidth: Double,
        verticalWindowHeight: Double,
        horizontalWindowWidth: Double,
        horizontalWindowHeight: Double,
        snapToEdge: Bool,
        currentlyHorizontal: Bool,
        workAreas: [RectBounds],
        primaryWorkArea: RectBounds,
        previewEdge: DockEdge = .none
    ) -> (left: Double, top: Double, edge: DockEdge, isHorizontal: Bool) {
        let refW = currentlyHorizontal ? horizontalWindowWidth : verticalWindowWidth
        let refH = currentlyHorizontal ? horizontalWindowHeight : verticalWindowHeight
        let target = findBestWorkArea(left: centerX - refW / 2.0, top: centerY - refH / 2.0, width: refW, height: refH, workAreas: workAreas, primary: primaryWorkArea)

        var edge = previewEdge
        if edge == .none {
            let half = dockCardWidth / 2.0
            let distLeft = max(0, centerX - half - target.left)
            let distRight = max(0, target.right - centerX - half)
            let distTop = max(0, centerY - half - target.top)
            let distBottom = max(0, target.bottom - centerY - half)
            let minVert = min(distTop, distBottom)
            edge = minVert <= verticalEdgeSnapThreshold && minVert < min(distLeft, distRight)
                ? (distTop <= distBottom ? .top : .bottom)
                : (distLeft <= distRight ? .left : .right)
        }

        let isHorizontal = isHorizontalEdge(edge)
        let w = isHorizontal ? horizontalWindowWidth : verticalWindowWidth
        let h = isHorizontal ? horizontalWindowHeight : verticalWindowHeight
        let rawLeft = clampX(centerX - w / 2.0, width: w, area: target)
        let rawTop = clampY(centerY - h / 2.0, height: h, area: target)
        if !snapToEdge {
            return (rawLeft, rawTop, .none, isHorizontal)
        }

        let anchored = anchorToEdge(left: rawLeft, top: rawTop, width: w, height: h, edge: edge, area: target)
        return (anchored.left, anchored.top, anchored.edge, isHorizontal)
    }

    private static func anchorToEdge(left: Double, top: Double, width: Double, height: Double, edge: DockEdge, area: RectBounds) -> (left: Double, top: Double, edge: DockEdge) {
        switch edge {
        case .left:
            return (area.left + inset, top, .left)
        case .right:
            return (max(area.left + inset, area.right - width - inset), top, .right)
        case .top:
            return (left, area.top + inset, .top)
        case .bottom:
            return (left, max(area.top + inset, area.bottom - height - inset), .bottom)
        case .none:
            return snapToNearestEdge(left: left, top: top, width: width, height: height, area: area)
        }
    }

    private static func snapToNearestEdge(left: Double, top: Double, width: Double, height: Double, area: RectBounds) -> (left: Double, top: Double, edge: DockEdge) {
        let distLeft = abs(left - (area.left + inset))
        let distRight = abs((area.right - width - inset) - left)
        let distTop = abs(top - (area.top + inset))
        let distBottom = abs((area.bottom - height - inset) - top)

        let minHoriz = min(distLeft, distRight)
        let minVert = min(distTop, distBottom)

        if minVert <= verticalEdgeSnapThreshold && minVert < minHoriz {
            return distTop <= distBottom
                ? (left, area.top + inset, .top)
                : (left, max(area.top + inset, area.bottom - height - inset), .bottom)
        }

        return distLeft <= distRight
            ? (area.left + inset, top, .left)
            : (max(area.left + inset, area.right - width - inset), top, .right)
    }

    private static func clampX(_ left: Double, width: Double, area: RectBounds) -> Double {
        let minLeft = area.left + inset
        let maxLeft = max(minLeft, area.right - width - inset)
        return min(maxLeft, max(minLeft, left))
    }

    private static func clampY(_ top: Double, height: Double, area: RectBounds) -> Double {
        let minTop = area.top + inset
        let maxTop = max(minTop, area.bottom - height - inset)
        return min(maxTop, max(minTop, top))
    }

    public static func findBestWorkArea(left: Double, top: Double, width: Double, height: Double, workAreas: [RectBounds], primary: RectBounds) -> RectBounds {
        guard !workAreas.isEmpty else { return primary }

        let cx = left + width / 2.0
        let cy = top + height / 2.0
        for area in workAreas {
            if cx >= area.left && cx <= area.right && cy >= area.top && cy <= area.bottom {
                return area
            }
        }

        let right = left + width
        let bottom = top + height
        var best: RectBounds?
        var maxOverlap: Double = 0
        for area in workAreas {
            let ox = max(0, min(right, area.right) - max(left, area.left))
            let oy = max(0, min(bottom, area.bottom) - max(top, area.top))
            let overlap = ox * oy
            if overlap > maxOverlap {
                maxOverlap = overlap
                best = area
            }
        }

        return best ?? primary
    }
}

public enum AtomicJsonStore {
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(fmt.string(from: date))
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            let fmtFrac = ISO8601DateFormatter()
            fmtFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fmtFrac.date(from: raw) {
                return date
            }
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime]
            if let date = fmt.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date: \(raw)")
        }
        return decoder
    }

    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? makeDecoder().decode(type, from: data)
    }

    public static func save<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try makeEncoder().encode(value)
        try saveRawData(data, to: url)
    }

    public static func saveRawUtf8(_ content: String, to url: URL) throws {
        try saveRawData(Data(content.utf8), to: url)
    }

    public static func saveRawData(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tempURL = dir.appendingPathComponent("\(url.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString).tmp")
        do {
            try data.write(to: tempURL, options: [])
            if Darwin.rename(tempURL.path, url.path) != 0 {
                let code = errno
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                    NSLocalizedDescriptionKey: String(cString: strerror(code))
                ])
            }
        } catch {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
            throw error
        }
    }
}
