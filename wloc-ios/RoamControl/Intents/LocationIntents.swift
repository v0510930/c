import AppIntents
import Foundation

enum LocationIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notPaired
    case needsForeground(String)
    case notActivated

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notPaired:
            return "当前无法开始模拟，请打开 wloc 检查连接状态。"
        case .needsForeground(let reason):
            return "\(reason)请打开 wloc 查看详情。"
        case .notActivated:
            return "请先打开应用完成设备激活"
        }
    }
}

/// 建立位置会话与清除模拟位置都要走隧道，快捷指令的后台执行有时限，
/// 所以先在后台等一段时间，超时就明确告知需要打开应用，而不是静默失败。
private let sessionSettleTimeout = 40      // × 250 毫秒 ≈ 10 秒

@MainActor
private func waitForSessionOutcome(
    _ model: AppModel,
    until isDone: (DeviceSessionPhase) -> Bool
) async -> DeviceSessionPhase {
    for _ in 0..<sessionSettleTimeout {
        let phase = model.deviceSession.phase
        if isDone(phase) { return phase }
        try? await Task.sleep(for: .milliseconds(250))
    }
    return model.deviceSession.phase
}

/// 冷启动时配对状态尚未加载，需要主动触发一次，否则会一直停在检查中。
@MainActor
private func ensurePairingStatusLoaded(_ model: AppModel) async {
    if case .checking = model.pairingStatus {
        await model.restorePairingStatus()
    }
}

/// 把设备上报的位置切换到指定的收藏地点。
struct StartLocationSimulationIntent: AppIntent {
    static var title: LocalizedStringResource = "开始位置模拟"

    static var description = IntentDescription(
        "把这台 iPhone 的位置切换到指定的收藏地点，无需配对或 VPN。"
    )

    /// 必须打开应用执行：建立会话需要应用在前台运行。
    static var openAppWhenRun = true

    @Parameter(title: "地点")
    var location: FavouriteLocationEntity

    static var parameterSummary: some ParameterSummary {
        Summary("把位置设为 \(\.$location)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard ActivationManager.isCurrentlyActivated() else {
            throw LocationIntentError.notActivated
        }
        let model = AppModel.shared
        await ensurePairingStatusLoaded(model)

        guard model.canStartLocationSession else { throw LocationIntentError.notPaired }

        let target = location.target
        await model.startLocationSessionFromExternalEntry(at: target)

        let phase = await waitForSessionOutcome(model) { phase in
            switch phase {
            case .active, .failed:
                return true
            case .idle, .openingTunnel, .discovering, .connecting, .stopping:
                return false
            }
        }

        switch phase {
        case .active:
            return .result(dialog: "已切换到 \(target.name)")
        case .failed(let message):
            throw LocationIntentError.needsForeground(message)
        default:
            // 仍在连接中。会话可能随后成功，但后台已经等不下去了。
            throw LocationIntentError.needsForeground("连接尚未完成。")
        }
    }
}

/// 停止位置模拟，让设备回到真实位置。
struct RestoreRealLocationIntent: AppIntent {
    static var title: LocalizedStringResource = "恢复真实位置"

    static var description = IntentDescription(
        "停止位置模拟，让设备回到真实位置。适合配合自动化使用，例如离开某地时自动执行。"
    )

    /// 取消正在运行的会话不需要重新发现设备，因此可以后台静默完成。
    /// 但会话已中断时需要重连隧道，那条路仍要回到前台。
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard ActivationManager.isCurrentlyActivated() else {
            throw LocationIntentError.notActivated
        }
        let model = AppModel.shared
        await ensurePairingStatusLoaded(model)

        // 会话已中断时，清除模拟位置要重连隧道，而重连依赖本地网络发现，
        // 后台做不到，只能提示回到应用里操作。
        if model.interruptedSession != nil {
            throw LocationIntentError.needsForeground("上次会话已中断，需要重连才能清除模拟位置。")
        }

        guard case .active = model.deviceSession.phase else {
            return .result(dialog: "当前没有正在运行的位置模拟")
        }

        model.stopLocationSession()
        let phase = await waitForSessionOutcome(model) { phase in
            switch phase {
            case .idle, .failed:
                return true
            case .active, .openingTunnel, .discovering, .connecting, .stopping:
                return false
            }
        }

        switch phase {
        case .idle:
            return .result(dialog: "已恢复真实位置")
        case .failed(let message):
            throw LocationIntentError.needsForeground(message)
        default:
            throw LocationIntentError.needsForeground("恢复尚未完成。")
        }
    }
}

/// 当前是否正在模拟位置。
///
/// 快捷指令做一键切换时用它分支：读的是 wloc 自己的会话状态，而不是 VPN 的连接
/// 状态。「获取当前 VPN」拿不到 `NETunnelProviderManager` 配置的实时连接状态——
/// 内置隧道明明连着，它也报未连接，据此判断会一直走设置位置那条路。
struct LocationSimulationStateIntent: AppIntent {
    static var title: LocalizedStringResource = "是否正在模拟位置"

    static var description = IntentDescription(
        "返回 wloc 当前是否正在模拟位置，用于在快捷指令里判断接下来该设置位置还是该恢复。"
    )

    /// 只读应用内的状态，不碰网络，可以后台完成。
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard ActivationManager.isCurrentlyActivated() else {
            throw LocationIntentError.notActivated
        }
        let model = AppModel.shared

        // 中断的会话也算「正在模拟」：设备上报的仍是假位置，该做的是恢复而不是
        // 再设一次。恢复动作遇到中断会明确提示需要回到应用重连。
        if model.interruptedSession != nil {
            return .result(value: true)
        }
        if case .active = model.deviceSession.phase {
            return .result(value: true)
        }
        return .result(value: false)
    }
}

/// 在指定收藏地点（或当前位置）规划一条跑步环线并开始位置模拟。
struct StartRunningLoopIntent: AppIntent {
    static var title: LocalizedStringResource = "开始跑步环线"

    static var description = IntentDescription(
        "在指定地点自动规划一圈跑步环线并开始位置模拟。可配合自动化实现一键跑步。"
    )

    /// 规划路线需要应用在前台运行。
    static var openAppWhenRun = true

    @Parameter(title: "起点（留空则使用当前位置）")
    var location: FavouriteLocationEntity?

    @Parameter(title: "距离（公里）", default: 5.0)
    var kilometres: Double

    static var parameterSummary: some ParameterSummary {
        Summary("规划 \(\.$kilometres) 公里跑步环线")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard ActivationManager.isCurrentlyActivated() else {
            throw LocationIntentError.notActivated
        }
        let model = AppModel.shared
        await ensurePairingStatusLoaded(model)

        guard model.canStartLocationSession else { throw LocationIntentError.notPaired }

        let km = max(1, min(50, kilometres))
        model.requestLoopRun(from: location?.target, kilometres: km)

        return .result(dialog: "正在规划 \(String(format: "%.1f", km)) 公里跑步环线…")
    }
}

/// 无需用户配置即可在「快捷指令」与 Siri 中直接使用的入口。
struct WlocShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartLocationSimulationIntent(),
            phrases: [
                "用 \(.applicationName) 修改位置",
                "\(.applicationName) 开始位置模拟"
            ],
            shortTitle: "开始位置模拟",
            systemImageName: "location.fill"
        )

        AppShortcut(
            intent: StartRunningLoopIntent(),
            phrases: [
                "用 \(.applicationName) 开始跑步",
                "\(.applicationName) 跑步环线"
            ],
            shortTitle: "开始跑步环线",
            systemImageName: "figure.run"
        )

        AppShortcut(
            intent: RestoreRealLocationIntent(),
            phrases: [
                "用 \(.applicationName) 恢复真实位置",
                "\(.applicationName) 恢复位置"
            ],
            shortTitle: "恢复真实位置",
            systemImageName: "location.slash.fill"
        )
    }
}
