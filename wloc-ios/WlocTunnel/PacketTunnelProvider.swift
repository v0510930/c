//
//  PacketTunnelProvider.swift
//  WlocTunnel
//
//  本文件的隧道实现基于 StosVPN / LocalDevVPN 的 PacketTunnelProvider：
//  https://github.com/jkcoxson/LocalDevVPN
//  Copyright (c) 2025 SideStore Team，依 StosVPN License（MIT 变体）使用。
//  原始版权与许可声明见 ThirdParty/StosVPN-LICENSE.txt。
//

import NetworkExtension
import os

/// 把本机发往对端地址的包原样反射回来，形成一条不出设备的回环隧道。
///
/// iOS 不允许应用直连本机的调试服务端口，这条隧道是绕过该限制的唯一合法途径——
/// NetworkExtension 是系统提供的虚拟网卡入口，其余手段（utun socket、/dev/tun）
/// 在沙箱内都不可用。
///
/// 路由上只包含对端那一个地址，并显式排除默认路由：隧道开启期间其他流量照常走
/// 物理网卡，不影响正常上网。
///
/// 但这不代表能与代理类应用共存：iOS 同时只允许一条 VPN 生效，这条隧道起来时
/// 系统会把正在跑的那条（Surge、ClashMi 等）断开。
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let log = Logger(subsystem: "com.yu9191.wloc.tunnel", category: "PacketTunnel")

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        // 地址优先取本次启动传入的值，其次取配置里保存的，最后落到默认值。
        // 扩展进程读不到主 app 的 UserDefaults，只能这样拿。
        let stored = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration

        func address(_ key: String, fallback: String) -> String {
            options?[key] as? String
                ?? stored?[key] as? String
                ?? fallback
        }

        let ifaceText = address(TunnelConfiguration.ifaceIPKey, fallback: TunnelConfiguration.defaultIfaceIP)
        let peerText = address(TunnelConfiguration.peerIPKey, fallback: TunnelConfiguration.defaultPeerIP)

        guard
            let iface = CIDREndpoint(ifaceText, defaultPrefix: 24),
            let peer = CIDREndpoint(peerText, defaultPrefix: 32)
        else {
            log.error("隧道地址无法解析：iface=\(ifaceText, privacy: .public) peer=\(peerText, privacy: .public)")
            completionHandler(TunnelError.invalidAddress)
            return
        }

        guard iface.ip != peer.ip else {
            log.error("隧道两端地址相同：\(iface.ip, privacy: .public)")
            completionHandler(TunnelError.identicalEndpoints)
            return
        }

        let ipv4 = NEIPv4Settings(addresses: [iface.ip], subnetMasks: [iface.subnetMask])
        // 只把对端地址纳入隧道，其余流量不碰。
        ipv4.includedRoutes = [
            NEIPv4Route(destinationAddress: peer.ip, subnetMask: peer.subnetMask)
        ]
        ipv4.excludedRoutes = [.default()]

        // tunnelRemoteAddress 只用于系统界面展示，不参与路由。
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: peer.ip)
        settings.ipv4Settings = ipv4

        log.info("启动隧道 iface=\(iface.formatted, privacy: .public) peer=\(peer.formatted, privacy: .public)")

        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let self else { return }
            if let error {
                self.log.error("应用隧道设置失败：\(error.localizedDescription, privacy: .public)")
                completionHandler(error)
                return
            }
            self.reflectPackets()
            completionHandler(nil)
        }
    }

    /// 持续读包，把 IPv4 头里的源地址与目标地址互换后写回。
    ///
    /// 互换之后，本机发往对端的包就变成了从对端发回本机，于是连接在设备内部闭合。
    /// 等价于 nftables 的 `ip daddr set ip saddr`。
    ///
    /// 不需要重算头校验和：IPv4 校验和是头部所有 16 位字的反码和，交换两个字段的
    /// 位置不改变这个和。TCP/UDP 校验和同理（伪头里源与目标地址也只是换了位置）。
    private func reflectPackets() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }

            var reflected = packets
            for index in reflected.indices
            where protocols[index].int32Value == AF_INET && reflected[index].count >= 20 {
                reflected[index].withUnsafeMutableBytes { raw in
                    guard let words = raw.baseAddress?.assumingMemoryBound(to: UInt32.self) else {
                        return
                    }
                    // IPv4 头：字节 12–15 是源地址，16–19 是目标地址，即第 3、4 个字。
                    let source = words[3]
                    words[3] = words[4]
                    words[4] = source
                }
            }

            self.packetFlow.writePackets(reflected, withProtocols: protocols)
            // readPackets 的回调是异步派发的，这里的自调用不会累积调用栈。
            self.reflectPackets()
        }
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        log.info("隧道停止，原因 \(reason.rawValue, privacy: .public)")
        completionHandler()
    }
}

private enum TunnelError: LocalizedError {
    case invalidAddress
    case identicalEndpoints

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "隧道地址格式不正确，请填写形如 10.7.0.1/32 的地址。"
        case .identicalEndpoints:
            return "本机地址与对端地址不能相同。"
        }
    }
}
