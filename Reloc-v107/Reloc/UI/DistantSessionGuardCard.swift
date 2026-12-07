import SwiftUI
import UIKit

/// 远距离 / 长时间会话「运行中」守护卡。
///
/// 纯 UI 层：只读 `RelocViewModel` 与 `DistantSessionAutoRecovery` 的公开状态、
/// 调用既有公开 API。不修改任何注入判定、iAP2 链路、MFi 鉴权或会话生命周期代码。
///
/// v2 变更：自动恢复不再放在本 View 的 Timer / 前台通知里（锁屏后台不触发），
/// 而是由后台常驻的 `DistantSessionAutoRecovery` 协调器执行；本卡改为如实展示
/// 协调器状态（监控中 / 已自动恢复次数 / 需手动兜底）并提供必要的一键入口。
struct DistantSessionGuardCard: View {
    @ObservedObject var viewModel: RelocViewModel
    /// 由宿主传入：一键打开防回弹规则 sheet（宿主内的 private enum 不暴露给本文件）。
    let onOpenRules: () -> Void

    @ObservedObject private var recovery = DistantSessionAutoRecovery.shared
    // 字面量与 DistantSessionAutoRecovery.autoResumeKey 一致；避免 @AppStorage
    // 在非隔离上下文引用 @MainActor 类的静态成员（Swift 6 严格并发）。
    @AppStorage("reloc.autoResumeInterruptedSession") private var autoResume = true
    @State private var openedAt = Date()
    @State private var now = Date()
    @State private var showForegroundNotice = false

    private let tick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    private var isDistant: Bool {
        viewModel.isDistantFromRealLocation || viewModel.isInspectedLocationDistant
    }
    private var isRunning: Bool { viewModel.snapshot.isRunning }

    /// 守护计时（HH:MM）：本卡可见以来的时长，非会话总时长。
    private var elapsedText: String {
        let s = max(0, Int(now.timeIntervalSince(openedAt)))
        return String(format: "%02d:%02d", s / 3600, (s % 3600) / 60)
    }

    /// 状态优先级：需手动兜底 > 位置已确认 > 正在自动恢复 > 等待确认。
    private var stateKey: String {
        if recovery.needsManualRefresh { return "guard.state.needManual" }
        if viewModel.needsLocationServiceRefresh { return "guard.state.refresh" }
        if viewModel.isAccessoryLocationConfirmed { return "guard.state.confirmed" }
        if recovery.isMonitoring { return "guard.state.autoRecovering" }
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
                            Image(systemName: "waveform.path.ecg")
                                .font(.caption2)
                                .foregroundStyle(RelocTheme.emerald)
                        }
                    }

                    // 自动恢复计数（真实发生过的动作）
                    if recovery.recoveryCount > 0 || recovery.resumeCount > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption2)
                                .foregroundStyle(RelocTheme.emerald)
                            Text(L10n.format("guard.auto.count", "\(recovery.recoveryCount)", "\(recovery.resumeCount)"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    // 需手动兜底提示（iOS 硬限制，App 无法自动关开系统定位服务）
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

                    // 两个自动能力开关（默认开）
                    Toggle(isOn: Binding(
                        get: { recovery.enabled },
                        set: { recovery.setEnabled($0) }
                    )) {
                        Text(L10n.tr("guard.auto.toggle"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption2)
                    .tint(RelocTheme.emerald)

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
            // 回到前台只做一次「守护仍在」提示；真正的恢复由后台协调器持续执行。
            Task { @MainActor in
                if isRunning && isDistant {
                    showForegroundNotice = true
                    openedAt = Date()
                }
            }
        }
    }
}
