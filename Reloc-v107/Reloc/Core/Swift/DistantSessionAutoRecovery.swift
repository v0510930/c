import Combine
import Foundation
import SwiftUI

/// 远距离 / 长时间会话「后台自动恢复协调器」。
///
/// 为什么需要它：上一版的 `DistantSessionGuardCard` 是纯 SwiftUI View，靠
/// `Timer.publish(.main)` + `willEnterForeground` 驱动，且只提示不动作。
/// 远距离长时间挂机 = 锁屏 / 后台：SwiftUI 不渲染、主 RunLoop 挂起，Timer 与
/// 前台通知都不触发，所以「定位掉了 → 没有任何自动动作 → 必须手动点一次」。
///
/// 本协调器的做法：
///   * 由根视图 attach 到 `RelocViewModel.shared`（单例常驻，与任何 View 的
///     生命周期解耦），App 启动后只 attach 一次；
///   * 用后台可运行的 `Task.sleep` 轮询（App 具备 `UIBackgroundModes: location + audio`
///     + `CLBackgroundActivitySession`，后台 Task 与上游 `scheduleLockWatchdog` 一样能跑），
///     不依赖 SwiftUI Timer / RunLoop / 前台通知，锁屏后台同样工作；
///   * 只读 `RelocViewModel` 的公开 @Published 状态、只调用公开 API
///     （`retryAutoLock()` / `resumeInterruptedSession()`），
///     不改任何注入判定、iAP2 链路、MFi 鉴权、会话生命周期或 CoreLocation 代码。
///
/// 两件自动事：
///   1. 会话运行中但 lock 掉了（`isAccessoryLocationConfirmed == false` 持续超过宽限期）
///      → 自动执行零点击软重连 `retryAutoLock()`（iAP2 软重连 + NMEA 重爆发 +
///      订阅唤醒，不离开 App、不跳系统设置），带冷却循环，直到重新确认或达上限；
///   2. 会话被系统异常中断（`interruptedSession != nil`）→ 后台自动
///      `resumeInterruptedSession()` 续跑，不再等用户回前台手动重开。
///
/// 边界（iOS 硬限制，不假装能修）：若 `locationd` 已锁定内部 GNSS/Wi-Fi 陈旧 fix，
/// 唯一 100% 清缓存手段是用户手动关开一次系统「定位服务」（见
/// `launchOneTapLocationRefresh` 的实现注释），App 无法代为执行。
/// 自动软重连达到上限后会明确置 `needsManualRefresh` 提示，不无限空转。
@MainActor
final class DistantSessionAutoRecovery: ObservableObject {
    static let shared = DistantSessionAutoRecovery()

    /// 用户开关（守护卡上可关）。默认开启；关掉后回落为上一版「仅提示」。
    static let enabledKey = "reloc.distantAutoRecoveryEnabled"
    /// 会话异常中断时是否自动续跑（与守护卡里既有开关共用一个 key）。
    static let autoResumeKey = "reloc.autoResumeInterruptedSession"

    @Published private(set) var isMonitoring = false
    @Published private(set) var recoveryCount = 0
    @Published private(set) var resumeCount = 0
    @Published private(set) var needsManualRefresh = false
    @Published private(set) var lastActionAt: Date?

    private weak var viewModel: RelocViewModel?
    private var watchdogTask: Task<Void, Never>?
    private var lossSince: TimeInterval?
    private var lastRecoveryAt: TimeInterval = 0
    private var lastResumeAt: TimeInterval = 0
    private var consecutiveFailures = 0

    // 冷却与护栏：先让上游三级 watchdog（2/5/8 秒）跑完，再介入；
    // 两次自动软重连至少间隔 25 秒，避免把 locationd 搅崩。
    private let pollIntervalNs: UInt64 = 5_000_000_000
    private let graceSeconds: TimeInterval = 8
    private let recoveryCooldown: TimeInterval = 25
    private let resumeCooldown: TimeInterval = 20
    private let maxAutoAttempts = 5
    private let maxAutoResumes = 3

    var enabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    private init() {
        // register(defaults:) 只影响「从未写入过」的读取，不覆盖用户已保存的值。
        // 两个自动能力默认开启：用户的核心诉求就是「不要手动重新操作」。
        UserDefaults.standard.register(defaults: [
            Self.enabledKey: true,
            Self.autoResumeKey: true,
        ])
    }

    /// 由根视图调用一次；重复调用安全。
    func attach(_ vm: RelocViewModel) {
        guard viewModel == nil else { return }
        viewModel = vm
        startWatchdog()
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on {
            startWatchdog()
        } else {
            stopWatchdog()
        }
        objectWillChange.send()
    }

    private func startWatchdog() {
        guard watchdogTask == nil, viewModel != nil else { return }
        isMonitoring = true
        let interval = pollIntervalNs
        watchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled else { return }
                self?.evaluate()
            }
        }
    }

    private func stopWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = nil
        isMonitoring = false
        lossSince = nil
        consecutiveFailures = 0
        needsManualRefresh = false
    }

    private func evaluate() {
        guard enabled, let vm = viewModel else {
            if isMonitoring { stopWatchdog() }
            return
        }
        if !isMonitoring { isMonitoring = true }

        let now = ProcessInfo.processInfo.systemUptime

        // ---- 分支 1：会话异常中断 → 后台自动续跑 ----
        if !vm.snapshot.isRunning {
            lossSince = nil
            consecutiveFailures = 0
            if vm.interruptedSession != nil,
               !vm.isRestoringRealLocation,
               UserDefaults.standard.bool(forKey: Self.autoResumeKey),
               resumeCount < maxAutoResumes,
               now - lastResumeAt >= resumeCooldown {
                lastResumeAt = now
                resumeCount += 1
                lastActionAt = Date()
                needsManualRefresh = false
                vm.resumeInterruptedSession()
            }
            return
        }

        // ---- 分支 2：会话运行中但 lock 掉了 → 自动零点击软重连 ----
        // 用户正在手动 PiP 引导 / 正在恢复真实位置时，不介入，避免打架。
        guard !vm.isLocationRefreshGuideActive, !vm.isRestoringRealLocation else {
            lossSince = nil
            return
        }

        if vm.isAccessoryLocationConfirmed {
            lossSince = nil
            consecutiveFailures = 0
            if needsManualRefresh { needsManualRefresh = false }
            return
        }

        // 记录掉线起点，给上游 watchdog 宽限期
        if lossSince == nil { lossSince = now }
        guard let loss = lossSince, now - loss >= graceSeconds else { return }

        // 达到连续失败上限 → 停止自动循环，明确提示需要手动（iOS 硬限制）
        guard consecutiveFailures < maxAutoAttempts else {
            if !needsManualRefresh { needsManualRefresh = true }
            return
        }

        guard now - lastRecoveryAt >= recoveryCooldown else { return }
        lastRecoveryAt = now
        consecutiveFailures += 1
        recoveryCount += 1
        lastActionAt = Date()
        // 关键动作：零点击软重连 + NMEA 重爆发 + 订阅唤醒，不离开 App、不跳设置。
        vm.retryAutoLock()
    }
}
