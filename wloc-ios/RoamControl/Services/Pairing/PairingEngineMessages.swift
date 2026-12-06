import Foundation

/// 把配对引擎（Rust FFI）返回的英文错误文案换成中文，并给出粗分类。
///
/// **为什么在 Swift 侧做**：那些文案写在 `Native/RoamPairingFFI/src/lib.rs` 里，而
/// `Frameworks/RoamPairingFFI.xcframework` 里的 `.a` 是预编译提交的，CI 不跑 cargo
/// ——改 Rust 源码对构建出来的包毫无影响，得有 macOS + Rust 工具链重建 xcframework
/// 才行。在这一层映射是纯 Swift 改动，构建即生效。
///
/// 顺带修掉原文里两处过时的说法：「Roam Control」是改名前的旧名；「LocalDevVPN」
/// 在隧道版里也不对，那边的隧道是内置的。
///
/// **分类是按原文英文 key 判定的**，不是按翻译后的中文。之前
/// `isRecoverableTunnelConnectionFailure` 拿中文去匹配英文原文，一次都没命中过，
/// 本该可重试的失败全被当成了终态。
enum PairingEngineMessages {
    /// 这条失败属于哪一类，决定调用方怎么处理。
    enum Kind {
        /// 隧道还没就绪。重试或提示用户检查隧道即可，不必当成终态。
        case tunnelNotReady
        /// 连不上设备，或握手被拒。别的 VPN 抢走对端地址时报的就是这几条，
        /// 值得额外提醒用户先断开代理。
        case unreachable
        /// 其他（引擎自身出错、坐标非法、用户取消等）。
        case other
    }

    struct Localized {
        let text: String
        let kind: Kind
    }

    /// 未收录的文案原样返回。宁可露出英文，也不要把不认识的错误吞成一句笼统的
    /// 「操作失败」——那样连排查线索都没了。
    static func localized(_ raw: String) -> Localized {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return Localized(text: table[key] ?? raw, kind: kind(for: key))
    }

    private static func kind(for key: String) -> Kind {
        if tunnelNotReadyKeys.contains(key) { return .tunnelNotReady }
        if unreachableKeys.contains(key) { return .unreachable }
        return .other
    }

    /// 隧道尚未就绪。取自原先那三个（写成中文因而从未命中的）标记所对应的原文。
    private static let tunnelNotReadyKeys: Set<String> = [
        "Roam Control could not reach the iPhone through LocalDevVPN.",
        "LocalDevVPN did not make the iPhone connection available in time.",
        "Roam Control could not open the secure device tunnel."
    ]

    /// 连不上或握手被拒——代理类应用占着对端地址时就报这些。
    private static let unreachableKeys: Set<String> = [
        "The iPhone could not connect to Roam Control.",
        "The iPhone rejected the saved pairing session.",
        "The paired iPhone did not respond in time.",
        "LocalDevVPN returned an invalid device address.",
        "LocalDevVPN did not open the secure tunnel in time.",
        "The iPhone did not create its secure tunnel in time.",
        "The iPhone could not create its secure tunnel."
    ]

    /// 隧道在界面上的称呼随版本变化，所以表要在取用时构造。
    /// 只有出错时才会走到这里，构造一张四十来项的字典无所谓。
    private static var table: [String: String] {
        let tunnel = TunnelProvider.current.name

        return [
            // MARK: 取消与正常停止
            "Pairing was cancelled.": "配对已取消。",
            "The location session was stopped.": "位置会话已停止。",

            // MARK: 引擎自身
            "Roam Control could not start its pairing engine.": "wloc 无法启动配对引擎。",
            "The pairing engine stopped unexpectedly.": "配对引擎意外停止。",
            "Roam Control could not start its device session.": "wloc 无法启动设备会话。",
            "The location session stopped unexpectedly.": "位置会话意外停止。",
            "Roam Control could not open a local pairing connection.": "wloc 无法建立本地配对连接。",
            "Roam Control could not determine its pairing port.": "wloc 无法确定自己的配对端口。",

            // MARK: 配对记录
            "The saved pairing record could not be read.": "无法读取已保存的配对记录。",
            "The saved pairing record is missing its device identity.":
                "已保存的配对记录缺少设备标识，请重新配对。",
            "The discovered device did not match the paired iPhone.":
                "发现的设备与已配对的 iPhone 不一致。",
            "Roam Control could not identify this iPhone's pairing service.":
                "wloc 无法识别这台 iPhone 的配对服务。",
            "The saved pairing is no longer valid. Reset Device Setup and pair again.":
                "已保存的配对不再有效。请在「设置 → 设备」中重置后重新配对。",
            "The iPhone rejected the saved pairing session.":
                "iPhone 拒绝了已保存的配对会话。请移除配对后重新配一次"
                + "——iOS 27 的配对授权是内存态，重启设备后即失效。",
            "Pairing verification took too long.": "配对验证超时。",

            // MARK: 配对交互
            "The code was not accepted. Start pairing again and enter the new code.":
                "配对码未被接受。请重新开始配对，并输入新的配对码。",
            "The iPhone ended the pairing connection. Start pairing again when you are ready.":
                "iPhone 结束了配对连接。准备好后请重新开始配对。",
            "The iPhone could not finish pairing. Please try again.":
                "iPhone 未能完成配对，请重试。",

            // MARK: 隧道可达性
            "LocalDevVPN returned an invalid device address.": "\(tunnel)返回的设备地址无效。",
            "LocalDevVPN did not make the iPhone connection available in time.":
                "\(tunnel)未能及时让这台 iPhone 变为可连接。",
            "Roam Control could not reach the iPhone through LocalDevVPN.":
                "wloc 无法通过\(tunnel)访问这台 iPhone。",
            "The iPhone could not connect to Roam Control.": "iPhone 无法连接到 wloc。",
            "The pairing request did not arrive in time.": "没有等到 iPhone 的配对请求，请回到 wloc 重试。",
            "The paired iPhone did not respond in time.": "已配对的 iPhone 未在预期时间内响应。",

            // MARK: 设备隧道
            "The iPhone did not create its secure tunnel in time.":
                "iPhone 未能及时建立安全隧道。",
            "The iPhone could not create its secure tunnel.": "iPhone 无法建立安全隧道。",
            "LocalDevVPN did not open the secure tunnel in time.":
                "\(tunnel)未能及时打开安全隧道。",
            "Roam Control could not open the secure device tunnel.":
                "wloc 无法打开安全设备隧道。",
            "The encrypted device tunnel took too long to start.": "加密设备隧道启动超时。",
            "Roam Control could not secure the device tunnel.":
                "wloc 无法为设备隧道建立加密。",
            "The iPhone returned an invalid tunnel address.": "iPhone 返回的隧道地址无效。",
            "The iPhone returned an invalid service address.": "iPhone 返回的服务地址无效。",

            // MARK: 服务目录与握手
            "The iPhone's service directory took too long to respond.":
                "iPhone 的服务目录响应超时。",
            "Roam Control could not open the iPhone's service directory.":
                "wloc 无法打开这台 iPhone 的服务目录。",
            "The iPhone's service handshake took too long.": "与 iPhone 的服务握手超时。",
            "Roam Control could not complete the iPhone service handshake.":
                "wloc 无法完成与 iPhone 的服务握手。",

            // MARK: 定位服务
            "The location service took too long to open.": "定位服务打开超时。",
            "The iPhone did not make its location service available.":
                "iPhone 未提供定位服务。",
            "The location service did not become ready in time.":
                "定位服务未在预期时间内就绪。",
            "The iPhone's location service did not become ready.":
                "iPhone 的定位服务未就绪。",
            "The location controls took too long to open.": "定位控制通道打开超时。",
            "Roam Control could not open the iPhone's location controls.":
                "wloc 无法打开这台 iPhone 的定位控制通道。",

            // MARK: 位置下发
            "The iPhone did not accept the selected location.": "iPhone 未接受所选位置。",
            "The iPhone ended the active location session.":
                "iPhone 结束了正在进行的位置会话。",
            "Roam Control could not update the active location.": "wloc 无法更新当前位置。",
            "That location is outside the valid coordinate range.": "该坐标超出有效范围。"
        ]
    }
}
