import AppKit
import CreditShowCore
import SwiftUI

@MainActor
final class UpdateWindowViewModel: ObservableObject {
    @Published var release: ReleaseUpdateInfo
    @Published var errorMessage: String?

    let currentVersion: String
    let canAutoUpdate: Bool

    init(currentVersion: String, release: ReleaseUpdateInfo, appBundlePath: String? = nil) {
        self.currentVersion = currentVersion
        self.release = release
        _ = appBundlePath
        self.canAutoUpdate = AppUpdater.isAutomaticReplacementEnabled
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

                Spacer()

                Button(action: onOpenRelease) {
                    Text("前往发布页下载")
                        .font(MonoPalette.appFont(size: 12, weight: .semibold))
                        .foregroundColor(MonoPalette.swiftUIColor(0xFF101216))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(MonoPalette.swiftUIColor(0xFFECEFF4))
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 14)
        }
        .padding(18)
        .frame(width: 380)
        .background(ObsidianGlassCardBackground(cornerRadius: 16))
        .padding(26)
    }
}

@MainActor
final class UpdateWindowController {
    private let panel: FloatingGlassPopoverPanel
    private let vm: UpdateWindowViewModel
    private let onSkipVersion: (String) -> Void

    var onClosed: (() -> Void)?

    init(
        currentVersion: String,
        release: ReleaseUpdateInfo,
        onSkipVersion: @escaping (String) -> Void
    ) {
        self.onSkipVersion = onSkipVersion
        self.vm = UpdateWindowViewModel(currentVersion: currentVersion, release: release)
        self.panel = FloatingGlassPopoverPanel()
        self.panel.level = .floating
        self.panel.isMovableByWindowBackground = true

        let view = UpdateDialogView(
            vm: vm,
            onSkip: { [weak self] in
                guard let self else { return }
                self.onSkipVersion(self.vm.release.version)
                self.close()
            },
            onOpenRelease: { [weak self] in
                guard let self else { return }
                let trusted = AppUpdater.trustedReleasePageUrl(self.vm.release.releasePageUrl)
                NSWorkspace.shared.open(trusted)
            },
            onClose: { [weak self] in
                self?.close()
            }
        )

        let hosting = NSHostingView(rootView: view)
        let fitting = hosting.fittingSize
        panel.setContentSize(fitting)
        panel.contentView = hosting
        panel.center()
        panel.onEscapeKey = { [weak self] in self?.close() }
    }

    func updateRelease(_ release: ReleaseUpdateInfo) {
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
        panel.orderOut(nil)
        onClosed?()
    }
}
