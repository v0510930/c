import SwiftUI
import UIKit

/// 远距离 / 长时间会话「运行中」守护卡。
///
/// 纯 UI 层：只读 `RelocViewModel` 与 `DistantSessionAutoRecovery` 的公开状态、
/// 调用既有公开 API。不修改任何注入判定、iAP2 链路、MFi 鉴权或会话生命周期代码。
///
/// v3 变更：按用户反馈**撤掉所有后台自动重连/自动续跑**。本卡只做状态展示 +
/// 手动入口（一键刷新定位服务 / 防回弹规则 / 停止并恢复真实位置），
/// 并在前台定时向 `DistantSessionAutoRecovery` 取状态（它自己也只读，不动作）。
struct DistantSessionGuardCard: View {
    @ObservedObject var viewModel: RelocViewModel
    /// 由宿主传入：一键打开防回弹规则 sheet（宿主内的 private enum 不暴露给本文件）。
    let onOpenRules: () -> Void

    @ObservedObject private var recovery = DistantSessionAutoRecovery.shared
    @State private var openedAt = Date()
    @State private var now = Date()
    @State private var showForegroundNotice = false

    /// 前台 15 秒取一次状态即可（只是显示，不需要高频）。
    private let tick = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    private var isDistant: Bool {
        viewModel.isDistantFromRealLocation || viewModel.isInspectedLocationDistant
    }
    private var isRunning: Bool { viewModel.snapshot.isRunning }

    /// 守护计时（HH:MM）：本卡可见以来的时长，非会话总时长。
    private var elapsedText: String {
        let s = max(0, Int(now.timeIntervalSince(openedAt)))
        return String(format: "%02d:%02d", s / 3600, (s % 3600) / 60)
    }

    /// 状态优先级：已掉线需手动 > 需刷新定位服务 > 位置已确认 > 等待确认。
    private var stateKey: String {
        if recovery.needsManualRefresh { return "guard.state.needManual" }
        if viewModel.needsLocationServiceRefresh { return "guard.state.refresh" }
        if viewModel.isAccessoryLocationConfirmed { return "guard.state.confirmed" }
        return "guard.state.pending"
    }
    private var stateColor: Color {
        if recovery.needsManualRefresh || viewModel.needsLocationServiceRefresh { return RelocTheme.amber }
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

                    // 状态行：如实反映后台协调器
                    HStack(spacing: 6) {
                        Circle().fill(stateColor).frame(width: 6, height: 6)
                        Text(L10n.tr(stateKey))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        if recovery.isMonitoring {
                            Image(systemName: "eye")
                                .font(.caption2)
                                .foregroundStyle(RelocTheme.emerald)
                        }
                    }

                    // 掉线统计（只统计，不代表会自动处理）
                    if recovery.lossCount > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption2)
                                .foregroundStyle(RelocTheme.amber)
                            Text(L10n.format("guard.loss.count", "\(recovery.lossCount)"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    // 掉线处理提示（App 不自动动作，需你手动刷新）
                    if recovery.needsManualRefresh {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.caption2)
                                .foregroundStyle(RelocTheme.amber)
                            Text(L10n.tr("guard.manual.hint"))
                                .font(.caption2)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if showForegroundNotice {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "checkmark.shield")
                                .font(.caption2)
                                .foregroundStyle(RelocTheme.emerald)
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

                    // 常驻提示：保持飞行模式 / 关 Wi-Fi 与蜂窝（远距离硬约束）
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "airplane")
                            .font(.caption2)
                            .foregroundStyle(RelocTheme.amber)
                        Text(L10n.tr("guard.airplane.hint"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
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

                    Text(L10n.tr("guard.noauto.hint"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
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
            recovery.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // 回到前台：取一次最新状态，并提示守护仍在（本版不做任何自动恢复）。
            Task { @MainActor in
                recovery.refresh()
                if isRunning && isDistant {
                    showForegroundNotice = true
                    openedAt = Date()
                }
            }
        }
        .onAppear {
            recovery.refresh()
        }
    }
}
