import Foundation

/// 这条本地隧道由谁提供。
///
/// 隧道版的安装包里带 `WlocTunnel` 扩展，wloc 自己就能建回环隧道，全程不必离开
/// 应用；标准版没有这个扩展——`packet-tunnel-provider` 与 `allow-vpn` 两个
/// entitlement 免费证书签不出来——隧道得由别的应用提供。
///
/// 标准版又分两种来源，差别只在「找不到设备时要不要唤起对方」：
/// LocalDevVPN 需要被唤起，而 Egern、ClashMi 一类的代理应用本来就常驻运行，
/// 硬跳过去只会跳到一个没装的应用上。用户在「设置 → 设备 → 隧道来源」里选。
///
/// 三种情况的界面文案与出错引导都不同。集中放在这里，免得每处都各写一份判断，
/// 也免得改了一处漏了另一处。
enum TunnelProvider {
    /// wloc 自带隧道扩展。
    case builtIn
    /// 隧道由 LocalDevVPN 提供，必要时唤起它。
    case localDevVPN
    /// 隧道由代理应用提供（Egern、ClashMi 等），不唤起任何应用。
    case proxyApp

    static var current: TunnelProvider {
        guard !LocalTunnelController.isBundled else { return .builtIn }
        return ExternalTunnelSource.current == .proxyApp ? .proxyApp : .localDevVPN
    }

    /// 是否需要在隧道未就绪时切换到另一个应用去开启它。
    /// 只有 LocalDevVPN 这一种要；另外两种都是「已经在跑或自己能开」。
    var needsExternalLaunch: Bool { self == .localDevVPN }

    /// 界面上怎么称呼这条隧道。用于独立标签，如诊断报告里的字段名。
    var name: String {
        switch self {
        case .builtIn: "本机隧道"
        case .localDevVPN: "LocalDevVPN"
        case .proxyApp: "代理应用"
        }
    }

    /// 嵌在中文句子中间时用这个：西文名两侧补空格，中文名不补。
    ///
    /// 「无法通过 LocalDevVPN 找到」对，「无法通过LocalDevVPN找到」挤在一起；
    /// 而「无法通过 本机隧道 找到」又多了空格。所以按提供方给不同的写法。
    ///
    /// 只在两侧都是汉字时用。紧邻标点或行首行尾请用 `name`，否则会出现
    /// 「更改 LocalDevVPN 。」这种孤立的空格——需要时把句子重排开即可。
    var inlineName: String {
        switch self {
        case .builtIn: "本机隧道"
        case .localDevVPN: " LocalDevVPN "
        case .proxyApp: "代理应用"
        }
    }

    /// 准备隧道阶段的按钮标题。
    var preparingTitle: String {
        switch self {
        case .builtIn: "正在启用本机隧道…"
        case .localDevVPN: "正在打开 LocalDevVPN…"
        case .proxyApp: "正在通过代理应用连接…"
        }
    }

    /// 准备隧道阶段的状态名，用于连接诊断页那种单行展示。
    var preparingStatus: String {
        switch self {
        case .builtIn: "正在启用本机隧道"
        case .localDevVPN: "正在打开 LocalDevVPN"
        case .proxyApp: "正在通过代理应用连接"
        }
    }

    /// 准备隧道阶段的补充说明。只有 LocalDevVPN 那条会切换应用再回来。
    var preparingDetail: String {
        switch self {
        case .builtIn: "隧道就绪后会自动继续。"
        case .localDevVPN: "隧道启动后 wloc 会自动返回。"
        case .proxyApp: "正在查找这台 iPhone，请确认代理应用在运行。"
        }
    }

    /// 引导弹窗里那个启用隧道按钮的标题。
    var enableButtonTitle: String {
        switch self {
        case .builtIn: "启用本机隧道"
        case .localDevVPN: "打开 LocalDevVPN"
        case .proxyApp: "重试"
        }
    }

    /// 隧道连上之后界面显示的状态词，用于「请确认它显示为……」这类说明。
    var connectedStateName: String {
        switch self {
        case .builtIn: "运行中"
        case .localDevVPN, .proxyApp: "已连接"
        }
    }

    /// 开始位置模拟的前置条件。
    var mustBeReadyHint: String {
        switch self {
        case .builtIn: "本机隧道必须已启用。"
        case .localDevVPN: "LocalDevVPN 必须已连接。"
        case .proxyApp: "提供隧道的代理应用必须正在运行。"
        }
    }

    /// 准备工作清单里关于隧道的那一步。
    var setupStepText: String {
        switch self {
        case .builtIn:
            "在「设置 → 设备 → 本机隧道」里启用一次隧道。"
        case .localDevVPN:
            "安装 LocalDevVPN 并将其开启。"
        case .proxyApp:
            "开启代理应用，并把 10.7.0.1 配成回环地址。"
        }
    }

    /// 还没通过隧道找到本机时的说明。
    var notFoundHint: String {
        switch self {
        case .builtIn: "wloc 还没能通过本机隧道找到这台设备。"
        case .localDevVPN: "wloc 尚未找到 LocalDevVPN 的设备连接。"
        case .proxyApp: "wloc 还没能通过代理应用找到这台设备。"
        }
    }

    /// 设备广播过期时的提示。
    var staleBroadcastFailure: String {
        "wloc 发现了过期的设备广播。请将\(inlineName)关闭再开启后重试。"
    }

    /// 找不到本机时的提示。
    var discoveryFailure: String {
        switch self {
        case .builtIn, .localDevVPN:
            return "wloc 无法通过\(inlineName)找到这台 iPhone。请确认隧道已启用后重试。"
        case .proxyApp:
            return "wloc 无法通过代理应用找到这台 iPhone。"
                + "请确认它正在运行，且已把 10.7.0.1 配成回环地址。"
        }
    }

    /// 隧道配置还没建立时的引导。
    var initialSetupGuidance: String {
        switch self {
        case .builtIn:
            "请打开 wloc，在「设置 → 设备 → 本机隧道」里启用一次隧道，系统会请求添加 VPN 配置。"
        case .localDevVPN:
            "请先安装 LocalDevVPN，再启动位置会话。"
        case .proxyApp:
            "请确认提供隧道的代理应用正在运行，且已把 10.7.0.1 配成回环地址。"
        }
    }

    /// 别的 VPN 占着时的提示。
    ///
    /// iOS 同时只允许一条 VPN 生效，而应用只能看到自己的 VPN 配置——
    /// `NETunnelProviderManager.loadAllFromPreferences()` 返回的是本应用的，
    /// 既读不到也停不了 Surge、ClashMi 那些。所以只能提醒用户自己断开，
    /// 代码层面没有别的办法。
    ///
    /// 注意这不适用于「代理应用同时提供隧道」的场景——那时候代理本来就该开着，
    /// 所以 `.proxyApp` 不给这条提示。
    static let otherVPNHint =
        "iOS 同时只允许一条 VPN 生效。若你正在使用 Surge、Shadowrocket 一类的 VPN 或代理，请先断开它再重试。"
}
