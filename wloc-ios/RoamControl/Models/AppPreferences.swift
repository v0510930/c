import Foundation

enum AppAppearance: String, CaseIterable, Identifiable {
    case automatic
    case light
    case dark

    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var systemImage: String {
        switch self {
        case .automatic: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        }
    }
}

/// 标准版的隧道由谁提供。
///
/// 两种来源只差一件事：找不到设备时要不要去唤起 LocalDevVPN。代理类应用
/// （Egern、ClashMi 等）把 `10.7.0.1` 配成回环地址就能顶替它，而它们本来就常驻
/// 运行，没有「需要被唤起」这回事——硬跳过去只会跳到一个没装的应用，或者让用户
/// 去装一个根本不需要的东西。
///
/// 隧道版用不到这一项：它自带隧道，谁也不用唤起。
enum ExternalTunnelSource: String, CaseIterable, Identifiable {
    case localDevVPN
    case proxyApp

    var id: Self { self }

    /// 存在 UserDefaults 里而不是从 AppModel 取：`TunnelProvider.current` 要在
    /// 非 MainActor 的位置读它（视图的存储属性默认值就在那种位置求值）。
    static let storageKey = "externalTunnelSource"

    static var current: ExternalTunnelSource {
        ExternalTunnelSource(
            rawValue: UserDefaults.standard.string(forKey: storageKey) ?? ""
        ) ?? .localDevVPN
    }

    var title: String {
        switch self {
        case .localDevVPN: "LocalDevVPN"
        case .proxyApp: "代理应用"
        }
    }

    var detail: String {
        switch self {
        case .localDevVPN:
            "隧道未就绪时自动切到 LocalDevVPN 开启它。"
        case .proxyApp:
            "由 Egern、ClashMi 一类的代理应用提供隧道，需把 10.7.0.1 配成回环地址。wloc 不会切到任何应用。"
        }
    }
}

enum MapDisplayStyle: String, CaseIterable, Identifiable {
    case standard
    case satellite
    case hybrid

    var id: Self { self }

    var title: String {
        switch self {
        case .standard: "标准"
        case .satellite: "卫星"
        case .hybrid: "混合"
        }
    }
}
