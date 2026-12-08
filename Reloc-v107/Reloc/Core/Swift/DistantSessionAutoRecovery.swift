import Combine
import Foundation

/// 远距离 / 长时间会话「状态监视器」（**只读，无任何自动动作**）。
///
/// 为什么改成这样：v2 的后台自动重连（掉线自动 `retryAutoLock()`、异常中断自动
/// `resumeInterruptedSession()`）在实测中不是用户要的效果 —— 它会带来坐标跳变窗口、
/// 反复搅动 locationd，且最终仍要靠手动开飞行模式，所以本版**整体撤掉自动动作**。
///
/// 现在只做一件事：在会话运行且远离真实位置时，记录「位置是否掉线」，
/// 供守护卡显示状态与「需要你手动处理」提示。
/// **不调用 `retryAutoLock()`、不调用 `resumeInterruptedSession()`、
/// 不改会话生命周期、不后台轮询、不常驻 Task。**
/// 由守护卡在前台定时调用 `refresh()`（回到前台也会调一次），零后台开销。
@MainActor
final class DistantSessionAutoRecovery: ObservableObject {
    static let shared = DistantSessionAutoRecovery()

    /// 是否已挂上视图模型（等价于「守护卡可工作」）。
    @Published private(set) var isMonitoring = false
    /// 本次运行累计检测到的掉线次数（只统计，不处理）。
    @Published private(set) var lossCount = 0
    /// 当前是否处于「已知掉线、需要用户手动处理」状态。
    @Published private(set) var needsManualRefresh = false
    @Published private(set) var lastLossAt: Date?
    @Published private(set) var lastCheckedAt: Date?

    private weak var viewModel: RelocViewModel?
    /// 上一次判定「位置已确认」的结果，用于掉线沿触发计数（只算一次，不重复累加）。
    private var wasConfirmed = true

    private init() {}

    /// 由根视图调用一次；重复调用安全。
    func attach(_ vm: RelocViewModel) {
        guard viewModel == nil else { return }
        viewModel = vm
        isMonitoring = true
    }

    /// 取一次当前状态。只读判定，不做任何恢复动作。
    func refresh() {
        guard let vm = viewModel else { return }
        lastCheckedAt = Date()

        // 会话没在跑：清掉掉线标记，等下次启动重新判定。
        guard vm.snapshot.isRunning else {
            wasConfirmed = true
            if needsManualRefresh { needsManualRefresh = false }
            return
        }

        if vm.isAccessoryLocationConfirmed {
            if !wasConfirmed { wasConfirmed = true }
            if needsManualRefresh { needsManualRefresh = false }
        } else {
            // 掉线沿：从「已确认」变成「未确认」时记一次。
            if wasConfirmed {
                wasConfirmed = false
                lossCount += 1
                lastLossAt = Date()
            }
            needsManualRefresh = true
        }
    }

    /// 手动清空统计（用户点「重新开始」时用）。
    func resetStats() {
        lossCount = 0
        needsManualRefresh = false
        lastLossAt = nil
        wasConfirmed = true
    }
}
