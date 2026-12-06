import SwiftUI
import UIKit

/// 远距离 / 长时间会话「运行中」守护卡。
///
/// 纯 UI 层：只读取 RelocViewModel 的公开状态、调用既有公开 API。
/// 不修改任何注入判定、iAP2 链路、MFi 鉴权或会话生命周期代码。
/// 现有的飞行模式横幅与防回弹入口只在「未开始定位」时出现，本卡补上
/// 「会话已运行且目标距真实位置 > 15 km」这一长时间挂机场景的守护入口。
struct DistantSessionGuardCard: View {
    @ObservedObject var viewModel: RelocViewModel
    /// 由宿主传入：一键打开防回弹规则 sheet（宿主内的 private enum 不暴露给本文件）。
    let onOpenRules: () -> Void

    @AppStorage("reloc.autoResumeInterruptedSession") private var autoResume = false
    @State private var openedAt = Date()
    @State private var now = Date()
    @State private var showForegroundNotice = false
    @State private var checkHintMuted = false

    private let tick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    private var isDistant: Bool {
        viewModel.isDistantFromRealLocation || viewModel.isInspectedLocationDistant
    }
    private var isRunning: Bool { viewModel.snapshot.isRunning }

    /// 本卡可见以来的时长（HH:MM）。不等同于会话总时长，文案明确写「守护计时」。
    private var elapsedText: String {
        let s = max(0, Int(now.timeIntervalSince(openedAt)))
        return String(format: "%02d:%02d", s / 3600, (s % 3600) / 60)
    }
    /// 距下一次 30 分钟复查的分钟数，用于把「周期性复查」变成可见状态。
    private var minutesToNextCheck: Int {
        let e = max(0, Int(now.timeIntervalSince(openedAt)))
        let into = e % 1800
        return max(1, (1800 - into + 59) / 60)
    }
    private var stateKey: String {
        if viewModel.needsLocationServiceRefresh { return "guard.state.refresh" }
        if viewModel.isAccessoryLocationConfirmed { return "guard.state.confirmed" }
        return "guard.state.pending"
    }
    private var stateColor: Color {
        if viewModel.needsLocationServiceRefresh { return RelocTheme.amber }
        return viewModel.isAccessoryLocationConfirmed ? RelocTheme.emerald : RelocTheme.accent
    }

    var body: some View {
        Group {
            if isRunning && isDistant {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        Image(systemName: "shield.lefthalf.filled")
                            .foregroundStyle(RelocTheme.emerald)
                        Text(L10n.tr("guard.title"))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(L10n.format("guard.elapsed", elapsedText))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    HStack(spacing: 6) {
                        Circle().fill(stateColor).frame(width: 6, height: 6)
                        Text(L10n.tr(stateKey))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if showForegroundNotice {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption2)
                                .foregroundStyle(RelocTheme.amber)
                            Text(L10n.tr("guard.foreground.notice"))
                                .font(.caption2)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button {
                                showForegroundNotice = false
                            } label: {
                                Text(L10n.tr("guard.foreground.dismiss"))
                                    .font(.caption2.weight(.bold))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(RelocTheme.accent)
                        }
                    }

                    if !checkHintMuted {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "airplane")
                                .font(.caption2)
                                .foregroundStyle(RelocTheme.amber)
                            Text(L10n.format("guard.check.hint", "\(minutesToNextCheck)"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button {
                                checkHintMuted = true
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            RelocTheme.hapticLight()
                            viewModel.launchOneTapLocationRefresh()
                        } label: {
                            Text(L10n.tr("guard.button.refresh"))
                                .font(.caption2.weight(.bold))
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RelocTheme.accent.opacity(0.14), in: Capsule())
                        .foregroundStyle(RelocTheme.accent)

                        Button {
                            RelocTheme.hapticLight()
                            onOpenRules()
                        } label: {
                            Text(L10n.tr("guard.button.rules"))
                                .font(.caption2.weight(.bold))
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RelocTheme.amber.opacity(0.18), in: Capsule())
                        .foregroundStyle(RelocTheme.amber)

                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 10) {
                        Button {
                            viewModel.stopAndRestore()
                        } label: {
                            Text(L10n.tr("guard.button.stop"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }

                    Toggle(isOn: $autoResume) {
                        Text(L10n.tr("guard.autoresume"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption2)
                    .tint(RelocTheme.emerald)
                }
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(RelocTheme.emerald.opacity(0.35), lineWidth: 0.8)
                )
                .transition(.opacity)
            }
        }
        .onReceive(tick) { t in
            now = t
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // 被顶断守护复查：回到前台时给出一次复查提示，并重置复查计时。
            // 只做提示，不主动改系统定位状态（自动重连仍由上游既有 watchdog 负责）。
            Task { @MainActor in
                if isRunning && isDistant {
                    showForegroundNotice = true
                    openedAt = Date()
                }
            }
        }
    }
}
