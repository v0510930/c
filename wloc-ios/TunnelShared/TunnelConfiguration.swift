import Foundation

/// 本机回环隧道的两端地址。
///
/// 默认值与 LocalDevVPN 保持一致：已有工具（StikDebug 等）都按 `10.7.0.1` 寻址，
/// 换个地址它们就连不上了，所以这不是可以随意挑的数字。
///
/// 两端都可改，是为了把隧道让给其他 sideload 程序用——它们各自约定的地址不尽相同。
enum TunnelConfiguration {
    /// 传给隧道扩展的配置键。扩展进程读不到主 app 的 UserDefaults，只能随配置下发。
    static let ifaceIPKey = "TunnelIfaceIP"
    static let peerIPKey = "TunnelPeerIP"

    /// 本机在隧道内的接口地址。
    static let defaultIfaceIP = "10.7.1.1/32"
    /// 对端地址——wloc 连接配对服务、以及其他工具寻址时用的就是它。
    static let defaultPeerIP = "10.7.0.1/32"

    /// VPN 配置在系统设置里显示的名称。
    static let displayName = "wloc 本机隧道"
}

/// 一个 CIDR 端点。
///
/// 只解析隧道配置用得到的部分：地址与子网掩码。不做网络基址、广播地址与
/// 地址分类——隧道两端都是 /32 单主机，那些信息用不上。
struct CIDREndpoint: Equatable {
    let ip: String
    let prefix: Int

    var subnetMask: String {
        Self.subnetMask(forPrefix: prefix)
    }

    var formatted: String {
        "\(ip)/\(prefix)"
    }

    /// 接受 `10.7.0.1/32` 与 `10.7.0.1` 两种写法，后者用 `defaultPrefix`。
    /// 地址不合法时返回 nil，由调用方决定是报错还是回退到默认值。
    init?(_ text: String, defaultPrefix: Int = 32) {
        let parts = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/", omittingEmptySubsequences: false)

        guard let first = parts.first else { return nil }
        let address = String(first).trimmingCharacters(in: .whitespaces)
        guard Self.isValidIPv4(address) else { return nil }

        switch parts.count {
        case 1:
            prefix = defaultPrefix
        case 2:
            guard
                let parsed = Int(parts[1].trimmingCharacters(in: .whitespaces)),
                (0...32).contains(parsed)
            else { return nil }
            prefix = parsed
        default:
            return nil
        }

        ip = address
    }

    /// 四段十进制，每段 0–255，不接受前导零（`010` 在某些解析器里会被当八进制）。
    static func isValidIPv4(_ text: String) -> Bool {
        let octets = text.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }

        return octets.allSatisfy { octet in
            guard
                !octet.isEmpty,
                octet.count <= 3,
                !(octet.count > 1 && octet.hasPrefix("0")),
                let value = Int(octet),
                (0...255).contains(value)
            else { return false }
            return true
        }
    }

    static func subnetMask(forPrefix prefix: Int) -> String {
        guard (0...32).contains(prefix) else { return "255.255.255.255" }
        let mask: UInt32 = prefix == 0 ? 0 : ~((1 << (32 - UInt32(prefix))) - 1)
        return [24, 16, 8, 0]
            .map { String((mask >> UInt32($0)) & 0xFF) }
            .joined(separator: ".")
    }
}
