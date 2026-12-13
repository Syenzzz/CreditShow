import AppKit
import CreditShowCore
import Darwin
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let wakeNotificationName = Notification.Name("com.syenzzz.creditshow.wake")

    private var lockFileDescriptor: Int32 = -1
    private var paths = CreditShowPaths()
    private var settings = AppSettings()
    private var executablePath: String?
    private var appBundlePath: String?
    private var currentVersion = "1.0.3"
    private var updater = AppUpdater()

    private var coordinator: RefreshCoordinator?
    private var viewModel: MainViewModel?
    private var dockController: FloatingDockController?
    private var statusBar: StatusBarController?
    private var updateWindowController: UpdateWindowController?

    private var autoRefreshTimer: Timer?
    private var uiTickTimer: Timer?
    private var startupUpdateTimer: Timer?
    private var periodicUpdateTimer: Timer?
    private var claudeDirWatcher: DispatchSourceFileSystemObject?
    private var claudeDirFd: Int32 = -1
    private var claudeDebounceWorkItem: DispatchWorkItem?
    private var lastClaudeSnapshotModDate: Date?

    private var availableUpdate: ReleaseUpdateInfo?
    private var notifiedUpdateTag: String?
    private var isCheckingUpdates = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        paths = CreditShowPaths()
        try? FileManager.default.createDirectory(at: paths.dataDirectory, withIntermediateDirectories: true)

        if !acquireSingleInstanceLock() {
            DistributedNotificationCenter.default().post(name: Self.wakeNotificationName, object: paths.dataDirectory.path)
            NSApp.terminate(nil)
            return
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Self.wakeNotificationName,
            object: paths.dataDirectory.path,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.dockController?.showAndBringToFront()
            }
        }

        settings = AtomicJsonStore.load(AppSettings.self, from: paths.settingsPath) ?? AppSettings()
        executablePath = LaunchAgentManager.resolveExecutablePath()
        appBundlePath = LaunchAgentManager.resolveAppBundlePath(executablePath: executablePath)
        currentVersion = AppUpdater.currentVersion()

        if ProcessInfo.processInfo.environment["CREDITSHOW_DATA_DIR"] == nil {
            _ = LaunchAgentManager.setEnabled(settings.launchAtStartup, executablePath: executablePath)
        }

        let serviceOrder = settings.normalizedServiceOrder()
        let visibleServices = settings.normalizedVisibleServices()

        let agyOverride = ProcessInfo.processInfo.environment["CREDITSHOW_AGY_PATH"]
        let providers: [QuotaProvider] = [
            CodexProvider(),
            ClaudeProvider(paths: paths),
            AntigravityProvider(overrideExecutablePath: (agyOverride?.isEmpty == false) ? agyOverride : nil)
        ]

        let coord = RefreshCoordinator(providers: providers, cachePath: paths.snapshotsCachePath)
        let vm = MainViewModel(
            visibleServices: visibleServices,
            antigravityPlanOverride: settings.antigravityPlanLabel,
            serviceOrder: serviceOrder
        )
        vm.updateSnapshots(Array(coord.getSnapshots().values))

        coord.onSnapshotUpdated = { [weak vm] snapshot in
            Task { @MainActor in
                vm?.updateSnapshot(snapshot)
            }
        }

        self.coordinator = coord
        self.viewModel = vm

        let status = StatusBarController(
            isSnapToEdge: { [weak self] in self?.dockController?.currentSettings.snapToEdge ?? self?.settings.snapToEdge ?? true },
            isLaunchAtStartup: { [weak self] in self?.isLaunchAtStartupEnabled() ?? false },
            getServiceOrder: { [weak vm] in vm?.serviceOrder ?? AppSettings.allServices },
            getVisibleServices: { [weak vm] in vm?.visibleServices ?? AppSettings.defaultVisibleServices },
            onSetServiceVisibility: { [weak self] service, visible in self?.setServiceVisibility(service, visible: visible) },
            getAntigravityPlan: { [weak vm] in vm?.antigravityPlanOverride },
            onSetAntigravityPlan: { [weak self] plan in self?.setAntigravityPlan(plan) },
            onShowWindow: { [weak self] in self?.dockController?.showAndBringToFront() },
            onRefresh: { [weak self] in self?.triggerRefreshVisible() },
            onOpenCustomOrder: { [weak self] in
                self?.dockController?.showAndBringToFront()
                DispatchQueue.main.async { self?.dockController?.openOrderPopup() }
            },
            onToggleSnapToEdge: { [weak self] in
                guard let self, let dock = self.dockController else { return }
                dock.setSnapToEdge(!dock.currentSettings.snapToEdge)
            },
            onToggleLaunchAtStartup: { [weak self] in self?.toggleLaunchAtStartup() },
            getUpdateMenuLabel: { [weak self] in self?.getUpdateMenuLabel() ?? "检查更新" },
            onCheckUpdates: { [weak self] in self?.checkForUpdates(manual: true) },
            onExit: { NSApp.terminate(nil) }
        )
        self.statusBar = status

        let dock = FloatingDockController(
            viewModel: vm,
            initialSettings: settings,
            saveSettings: { [weak self] s in self?.saveSettings(s) },
            refreshAction: { [weak self] in self?.triggerRefreshVisible() },
            setServiceOrderAction: { [weak self] order in self?.setServiceOrder(order) },
            setClaudeConnection: { [weak self] enabled in self?.setClaudeConnection(enabled: enabled) },
            contextMenuProvider: { [weak status] in status?.buildContextMenu() ?? NSMenu() }
        )
        self.dockController = dock

        status.updateRing(vm.traySummary)
        vm.onTraySummaryChanged = { [weak status] summary in
            status?.updateRing(summary)
        }

        startClaudeSnapshotWatcher()
        startTimers()

        dock.show()
        triggerRefreshVisible()
    }

    func applicationWillTerminate(_ notification: Notification) {
        dockController?.persistPlacement()
        dockController?.shutdown()
        autoRefreshTimer?.invalidate()
        uiTickTimer?.invalidate()
        startupUpdateTimer?.invalidate()
        periodicUpdateTimer?.invalidate()
        claudeDirWatcher?.cancel()
        if claudeDirFd >= 0 { close(claudeDirFd) }
        if lockFileDescriptor >= 0 {
            flock(lockFileDescriptor, LOCK_UN)
            close(lockFileDescriptor)
        }
    }

    // MARK: - Actions

    private func setServiceVisibility(_ service: ServiceId, visible: Bool) {
        guard let vm = viewModel, let dock = dockController else { return }
        let updated = dock.currentSettings.withServiceVisibility(service, visible: visible)
        let normalized = updated.normalizedVisibleServices()
        let wasVisible = vm.visibleServices.contains(service)
        vm.setDisplayFilter(normalized)
        dock.applyVisibilitySettings(updated)

        if visible && !wasVisible, let coord = coordinator {
            Task { _ = await coord.refresh(service) }
        }
    }

    private func setServiceOrder(_ order: [ServiceId]) {
        guard let vm = viewModel, let dock = dockController else { return }
        let updated = dock.currentSettings.withServiceOrder(order)
        vm.setServiceOrder(updated.normalizedServiceOrder(), visibleServices: updated.normalizedVisibleServices())
        dock.applyServiceOrderSettings(updated)
    }

    private func setAntigravityPlan(_ planLabel: String?) {
        guard let vm = viewModel, let dock = dockController else { return }
        let normalized = AppSettings.normalizeAntigravityPlanLabel(planLabel)
        vm.setAntigravityPlanOverride(normalized)
        var updated = dock.currentSettings
        updated.antigravityPlanLabel = normalized
        dock.applyAntigravityPlan(normalized)
        saveSettings(updated)
    }

    private func setClaudeConnection(enabled: Bool) {
        guard let coord = coordinator else { return }
        let bridgePath = Self.resolveBridgeExecutablePath()
        let result = enabled
            ? ClaudeStatusLineBridge.install(paths: paths, bridgeExecutablePath: bridgePath)
            : ClaudeStatusLineBridge.uninstall(paths: paths)

        if !result.success {
            showAlert(title: "Claude 状态栏", message: result.message)
            return
        }

        if enabled, let vm = viewModel, !vm.visibleServices.contains(.claude) {
            setServiceVisibility(.claude, visible: true)
        }

        Task { _ = await coord.refresh(.claude) }
    }

    private func triggerRefreshVisible() {
        guard let coord = coordinator, let vm = viewModel else { return }
        let visible = vm.visibleServices
        vm.isRefreshing = true
        Task { [weak vm] in
            _ = await coord.refreshServices(visible)
            await MainActor.run {
                vm?.isRefreshing = false
            }
        }
    }

    private func isLaunchAtStartupEnabled() -> Bool {
        settings.launchAtStartup && LaunchAgentManager.isEnabled(executablePath: executablePath)
    }

    private func toggleLaunchAtStartup() {
        let target = !isLaunchAtStartupEnabled()
        let res = LaunchAgentManager.setEnabled(target, executablePath: executablePath)
        if !res.success {
            showAlert(title: "开机自启", message: res.errorMessage ?? "无法更新开机自启设置。")
            return
        }
        var updated = dockController?.currentSettings ?? settings
        updated.launchAtStartup = target
        dockController?.applyLaunchAtStartup(target)
        saveSettings(updated)
    }

    private func saveSettings(_ next: AppSettings) {
        settings = next
        try? AtomicJsonStore.save(next, to: paths.settingsPath)
    }

    // MARK: - Updates

    private func getUpdateMenuLabel() -> String {
        if let availableUpdate {
            return "更新至 \(availableUpdate.tagName)"
        }
        return "检查更新 (v\(currentVersion))"
    }

    private func checkForUpdates(manual: Bool) {
        if isCheckingUpdates {
            if manual, let cached = availableUpdate {
                showUpdateWindow(release: cached, activate: true)
            }
            return
        }

        isCheckingUpdates = true
        let curVer = currentVersion
        let upd = updater
        Task { [weak self] in
            let result = await upd.checkForUpdates(currentVersion: curVer)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isCheckingUpdates = false
                switch result.status {
                case .updateAvailable:
                    guard let release = result.release else { return }
                    self.availableUpdate = release
                    if manual {
                        self.showUpdateWindow(release: release, activate: true)
                        return
                    }
                    if self.isVersionIgnored(release) || self.notifiedUpdateTag?.caseInsensitiveCompare(release.tagName) == .orderedSame {
                        return
                    }
                    self.notifiedUpdateTag = release.tagName
                    self.showUpdateWindow(release: release, activate: false)

                case .upToDate:
                    self.availableUpdate = nil
                    if manual {
                        self.showAlert(title: "检查更新", message: "当前已是最新版本 v\(self.currentVersion)。")
                    }

                case .failed:
                    if manual {
                        let alert = NSAlert()
                        alert.messageText = "检查更新"
                        alert.informativeText = "\(result.errorMessage ?? "检查更新失败。")\n\n是否打开 GitHub 发布页查看？"
                        alert.addButton(withTitle: "打开发布页")
                        alert.addButton(withTitle: "取消")
                        if alert.runModal() == .alertFirstButtonReturn, let url = URL(string: AppUpdater.latestReleaseWebUrl) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    private func isVersionIgnored(_ release: ReleaseUpdateInfo) -> Bool {
        guard let ignored = settings.ignoredUpdateVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !ignored.isEmpty else {
            return false
        }
        if let igVer = AppVersion.parse(ignored), let relVer = AppVersion.parse(release.version) {
            return igVer == relVer
        }
        return ignored.caseInsensitiveCompare(release.version) == .orderedSame
            || ignored.caseInsensitiveCompare(release.tagName) == .orderedSame
    }

    private func showUpdateWindow(release: ReleaseUpdateInfo, activate: Bool) {
        if let existing = updateWindowController {
            existing.updateRelease(release)
            existing.show(activate: activate)
            return
        }

        let ctrl = UpdateWindowController(
            updater: updater,
            currentVersion: currentVersion,
            release: release,
            updatesRootDirectory: paths.updatesDirectory,
            appBundlePath: appBundlePath,
            onSkipVersion: { [weak self] version in
                guard let self else { return }
                var updated = self.dockController?.currentSettings ?? self.settings
                updated.ignoredUpdateVersion = version
                self.dockController?.applyIgnoredUpdateVersion(version)
                self.saveSettings(updated)
            },
            onShutdownForUpdate: {
                NSApp.terminate(nil)
            }
        )
        ctrl.onClosed = { [weak self] in
            self?.updateWindowController = nil
        }
        updateWindowController = ctrl
        ctrl.show(activate: activate)
    }

    // MARK: - Timers & Watchers

    private func startTimers() {
        let intervalMinutes = max(1, min(60, settings.autoRefreshMinutes))
        autoRefreshTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(intervalMinutes * 60), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.triggerRefreshVisible() }
        }
        uiTickTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.viewModel?.rebuildDiscs() }
        }

        let disableUpdate = ProcessInfo.processInfo.environment["CREDITSHOW_DISABLE_UPDATE_CHECK"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if disableUpdate.isEmpty {
            startupUpdateTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.checkForUpdates(manual: false) }
            }
            periodicUpdateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkForUpdates(manual: false) }
            }
        }
    }

    private func startClaudeSnapshotWatcher() {
        let dirPath = paths.dataDirectory.path
        claudeDirFd = open(dirPath, O_EVTONLY)
        guard claudeDirFd >= 0 else { return }

        lastClaudeSnapshotModDate = currentClaudeSnapshotModDate()
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: claudeDirFd,
            eventMask: [.write, .rename, .extend],
            queue: DispatchQueue.main
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor in
                self?.handleClaudeDirChange()
            }
        }
        source.resume()
        claudeDirWatcher = source
    }

    private func handleClaudeDirChange() {
        let modDate = currentClaudeSnapshotModDate()
        guard modDate != lastClaudeSnapshotModDate else { return }
        lastClaudeSnapshotModDate = modDate

        claudeDebounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, let coord = self.coordinator, let vm = self.viewModel, vm.visibleServices.contains(.claude) else { return }
                _ = await coord.refresh(.claude)
            }
        }
        claudeDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func currentClaudeSnapshotModDate() -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: paths.claudeBridgeSnapshotPath.path)
        return attrs?[.modificationDate] as? Date
    }

    private func acquireSingleInstanceLock() -> Bool {
        let lockPath = paths.dataDirectory.appendingPathComponent(".instance.lock").path
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        lockFileDescriptor = fd
        return true
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    nonisolated static func resolveBridgeExecutablePath() -> String {
        if let exeURL = Bundle.main.executableURL {
            let sibling = exeURL.deletingLastPathComponent().appendingPathComponent(ClaudeStatusLineBridge.bridgeExecutableName)
            if FileManager.default.fileExists(atPath: sibling.path) {
                return sibling.path
            }
        }
        let arg0 = URL(fileURLWithPath: ProcessInfo.processInfo.arguments[0]).standardizedFileURL
        return arg0.deletingLastPathComponent().appendingPathComponent(ClaudeStatusLineBridge.bridgeExecutableName).path
    }
}
