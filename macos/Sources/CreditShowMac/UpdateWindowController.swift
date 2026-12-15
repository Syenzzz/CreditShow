import AppKit
import CreditShowCore
import SwiftUI

@MainActor
final class UpdateWindowViewModel: ObservableObject {
    @Published var release: ReleaseUpdateInfo
    @Published var isUpdating = false
    @Published var progressStage = ""
    @Published var progressPercent = ""
    @Published var progressFraction: Double = 0
    @Published var errorMessage: String?

    let currentVersion: String
    let canAutoUpdate: Bool

    init(currentVersion: String, release: ReleaseUpdateInfo, appBundlePath: String?) {
        self.currentVersion = currentVersion
        self.release = release
        self.canAutoUpdate = release.downloadUrl != nil && appBundlePath != nil
    }

    var versionTransitionText: String {
        let sizeSuffix: String
        if let size = release.assetSizeBytes, size > 0 {
            sizeSuffix = " · \(Self.formatBytes(size))"
        } else {
            sizeSuffix = ""
        }
        return "v\(currentVersion) → \(release.tagName)\(sizeSuffix)"
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let kb = 1024.0
        let mb = kb * 1024.0
        if Double(bytes) >= mb {
            return String(format: "%.1f MB", Double(bytes) / mb)
        }
        if Double(bytes) >= kb {
            return String(format: "%.1f KB", Double(bytes) / kb)
        }
        return "\(bytes) B"
    }
}

struct UpdateDialogView: View {
    @ObservedObject var vm: UpdateWindowViewModel
    let onSkip: () -> Void
    let onOpenRelease: () -> Void
    let onUpdateNow: () -> Void
    let onClose: () -> Void
    var embedsScrollView: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                HStack(spacing: 8) {
                    Text("发现新版本 \(vm.release.tagName)")
                        .font(MonoPalette.appFont(size: 14, weight: .semibold))
                        .foregroundColor(MonoPalette.textPrimary)

                    Text(vm.versionTransitionText)
                        .font(MonoPalette.appFont(size: 10.2, weight: .medium).monospacedDigit())
                        .foregroundColor(MonoPalette.textSecondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MonoPalette.planBadgeBg)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(MonoPalette.planBadgeBorder, lineWidth: 0.7)
                                )
                        )
                }

                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(MonoPalette.textMuted)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }

            Group {
                let notesText = Text(vm.release.releaseNotes.isEmpty ? "暂无更新说明。" : vm.release.releaseNotes)
                    .font(MonoPalette.appFont(size: 11.8, weight: .regular))
                    .foregroundColor(MonoPalette.textSecondary)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if embedsScrollView {
                    ScrollView {
                        notesText
                    }
                    .frame(maxHeight: 160)
                } else {
                    notesText
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, maxHeight: 160, alignment: .topLeading)
                        .clipped()
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
                    )
            )
            .padding(.top, 12)

            if vm.isUpdating {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(vm.progressStage)
                            .font(MonoPalette.appFont(size: 11, weight: .regular))
                            .foregroundColor(MonoPalette.textSecondary)
                        Spacer()
                        Text(vm.progressPercent)
                            .font(MonoPalette.appFont(size: 11, weight: .regular).monospacedDigit())
                            .foregroundColor(MonoPalette.textPrimary)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.14))
                            Capsule()
                                .fill(MonoPalette.swiftUIColor(0xFFECEFF4))
                                .frame(width: max(0, geo.size.width * CGFloat(QuotaMath.clamp(vm.progressFraction, min: 0, max: 1))))
                        }
                    }
                    .frame(height: 4.5)
                }
                .padding(.top, 12)
            }

            if let error = vm.errorMessage, !error.isEmpty {
                Text(error)
                    .font(MonoPalette.appFont(size: 11, weight: .regular))
                    .foregroundColor(MonoPalette.swiftUIColor(0xFFF09A9A))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }

            HStack(spacing: 8) {
                Button("跳过此版本", action: onSkip)
                    .buttonStyle(.plain)
                    .font(MonoPalette.appFont(size: 11.5, weight: .regular))
                    .foregroundColor(MonoPalette.textMuted)
                    .disabled(vm.isUpdating)

                Spacer()

                Button(action: onOpenRelease) {
                    Text("打开发布页")
                        .font(MonoPalette.appFont(size: 12, weight: vm.canAutoUpdate ? .regular : .semibold))
                        .foregroundColor(vm.canAutoUpdate ? MonoPalette.textPrimary : MonoPalette.swiftUIColor(0xFF101216))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(vm.canAutoUpdate ? Color.white.opacity(0.09) : MonoPalette.swiftUIColor(0xFFECEFF4))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(vm.canAutoUpdate ? Color.white.opacity(0.16) : .clear, lineWidth: 0.8)
                                )
                        )
                }
                .buttonStyle(.plain)

                if vm.canAutoUpdate {
                    Button(action: onUpdateNow) {
                        Text(vm.isUpdating ? "更新中…" : "立即更新")
                            .font(MonoPalette.appFont(size: 12, weight: .semibold))
                            .foregroundColor(MonoPalette.swiftUIColor(0xFF101216))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(MonoPalette.swiftUIColor(0xFFECEFF4))
                            )
                            .opacity(vm.isUpdating ? 0.45 : 1.0)
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isUpdating)
                }
            }
            .padding(.top, 14)
        }
        .padding(18)
        .frame(width: 380)
        .background(ObsidianGlassCardBackground(cornerRadius: 16))
        .padding(16)
    }
}

@MainActor
final class UpdateWindowController {
    private let panel: FloatingGlassPopoverPanel
    private let vm: UpdateWindowViewModel
    private let updater: AppUpdater
    private let updatesRootDirectory: URL
    private let appBundlePath: String?
    private let onSkipVersion: (String) -> Void
    private let onShutdownForUpdate: () -> Void
    private var downloadTask: Task<Void, Never>?

    var onClosed: (() -> Void)?

    init(
        updater: AppUpdater,
        currentVersion: String,
        release: ReleaseUpdateInfo,
        updatesRootDirectory: URL,
        appBundlePath: String?,
        onSkipVersion: @escaping (String) -> Void,
        onShutdownForUpdate: @escaping () -> Void
    ) {
        self.updater = updater
        self.updatesRootDirectory = updatesRootDirectory
        self.appBundlePath = appBundlePath
        self.onSkipVersion = onSkipVersion
        self.onShutdownForUpdate = onShutdownForUpdate
        self.vm = UpdateWindowViewModel(currentVersion: currentVersion, release: release, appBundlePath: appBundlePath)
        self.panel = FloatingGlassPopoverPanel()
        self.panel.level = .floating
        self.panel.isMovableByWindowBackground = true

        let view = UpdateDialogView(
            vm: vm,
            onSkip: { [weak self] in
                guard let self, !self.vm.isUpdating else { return }
                self.onSkipVersion(self.vm.release.version)
                self.close()
            },
            onOpenRelease: { [weak self] in
                guard let self, let url = URL(string: self.vm.release.releasePageUrl) else { return }
                NSWorkspace.shared.open(url)
            },
            onUpdateNow: { [weak self] in
                self?.startUpdate()
            },
            onClose: { [weak self] in
                self?.closeOrCancel()
            }
        )

        let hosting = NSHostingView(rootView: view)
        let fitting = hosting.fittingSize
        panel.setContentSize(fitting)
        panel.contentView = hosting
        panel.center()
        panel.onEscapeKey = { [weak self] in self?.closeOrCancel() }
    }

    func updateRelease(_ release: ReleaseUpdateInfo) {
        guard !vm.isUpdating else { return }
        vm.release = release
        vm.errorMessage = nil
    }

    func show(activate: Bool) {
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    func close() {
        downloadTask?.cancel()
        panel.orderOut(nil)
        onClosed?()
    }

    private func closeOrCancel() {
        if vm.isUpdating {
            downloadTask?.cancel()
            return
        }
        close()
    }

    private func startUpdate() {
        guard !vm.isUpdating, let targetBundle = appBundlePath else { return }
        vm.isUpdating = true
        vm.errorMessage = nil
        vm.progressStage = "正在准备更新…"
        vm.progressPercent = ""
        vm.progressFraction = 0

        let release = vm.release
        let updater = self.updater
        let rootDir = self.updatesRootDirectory

        downloadTask = Task { [weak self] in
            do {
                let prepared = try await updater.downloadAndPrepareUpdate(
                    release: release,
                    updatesRootDirectory: rootDir,
                    targetAppBundlePath: targetBundle
                ) { prog in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.vm.progressStage = prog.stage
                        let speedSuffix: String
                        if let bps = prog.bytesPerSecond, bps >= 1.0 {
                            speedSuffix = " · \(UpdateWindowViewModel.formatBytes(Int64(bps.rounded())))/s"
                        } else {
                            speedSuffix = ""
                        }
                        if let frac = prog.fraction {
                            self.vm.progressFraction = frac
                            let pct = Int((frac * 100.0).rounded())
                            if let total = prog.totalBytes, total > 1024 {
                                self.vm.progressPercent = "\(pct)% · \(UpdateWindowViewModel.formatBytes(prog.bytesReceived)) / \(UpdateWindowViewModel.formatBytes(total))\(speedSuffix)"
                            } else {
                                self.vm.progressPercent = "\(pct)%"
                            }
                        } else if prog.bytesReceived > 0 {
                            self.vm.progressPercent = "\(UpdateWindowViewModel.formatBytes(prog.bytesReceived))\(speedSuffix)"
                        }
                    }
                }

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.vm.progressStage = "更新已就绪，正在重启…"
                    self.vm.progressFraction = 1.0
                    self.vm.progressPercent = "100%"
                    do {
                        try AppUpdater.launchPreparedUpdate(prepared)
                        self.onShutdownForUpdate()
                    } catch {
                        self.vm.isUpdating = false
                        self.vm.errorMessage = error.localizedDescription
                    }
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    self?.vm.isUpdating = false
                    self?.vm.errorMessage = "已取消下载。"
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.vm.isUpdating = false
                    self?.vm.errorMessage = error.localizedDescription
                }
            }
        }
    }
}
