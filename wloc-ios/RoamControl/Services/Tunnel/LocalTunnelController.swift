import Foundation
// @preconcurrency：NetworkExtension 的类型都不是 Sendable（NETunnelProviderManager、
// NEVPNConnection 等），而配置隧道必然要跨 await 持有它们。加上它把这类检查降为
// 兼容模式，否则并发检查会把整个文件淹没。
@preconcurrency import NetworkExtension
import Observation

/// 管理内置的本机回环隧道。
///
/// 隧道由 `WlocTunnel` 扩展提供，而该扩展只存在于企业签名版本里——它需要
/// `packet-tunnel-provider` 与 `allow-vpn` 两个 entitlement，免费开发者证书
/// 签不出来。标准版的包里没有这个扩展，此时 `isBundled` 为 false，界面不显示
/// 相关入口，用户继续用 LocalDevVPN 或 ClashMi 提供隧道。
@MainActor
@Observable
final class LocalTunnelController {
    enum Status: Equatable {
        /// 当前安装包不含隧道扩展（标准版）。
        case unavailable
        case notConfigured
        case disconnected
        case connecting
        case connected
        case disconnecting
        case failed(String)
    }

    /// 系统里只有一条隧道配置，界面与快捷指令都操作同一个实例。
    static let shared = LocalTunnelController()

    private static let ifaceKey = "tunnelInterfaceAddress"
    private static let peerKey = "tunnelPeerAddress"

    private let preferences: UserDefaults
    private var manager: NETunnelProviderManager?
    /// deinit 是 nonisolated 的，碰不到受 actor 隔离的属性；这一项只在注册与注销
    /// 通知时读写，没有并发访问，故标为 nonisolated(unsafe)。
    ///
    /// 必须同时加 @ObservationIgnored：@Observable 会把被跟踪的属性改写成由
    /// `_statusObserver` 支撑的计算属性，那时 nonisolated(unsafe) 落在计算属性上
    /// 无效（编译器提示改用 nonisolated），而 nonisolated 又落到可变存储上直接报错。
    /// 这一项不是界面状态，没人观察它，排除出跟踪即可两头都对。
    @ObservationIgnored
    nonisolated(unsafe) private var statusObserver: NSObjectProtocol?

    private(set) var status: Status
    private(set) var interfaceAddress: String
    private(set) var peerAddress: String

    /// 这条隧道是不是 wloc 为自己的位置会话临时拉起来的。
    /// 只有记了这一笔的隧道才会在会话结束时被收掉，见 `startForSession()`。
    /// 不是界面状态，排除出观察跟踪，免得白白触发视图刷新。
    @ObservationIgnored
    private var ownedBySession = false

    /// 隧道扩展是否随包安装。
    ///
    /// 标 nonisolated：设置页要在构造视图时就判断是否显示入口，那个位置不在
    /// MainActor 上。这里只读安装包内的静态信息，不碰任何可变状态。
    nonisolated static var isBundled: Bool {
        bundledProviderIdentifier != nil
    }

    /// 从扩展自身的 Info.plist 读取标识，而不是拼 `主标识 + .WlocTunnel`——
    /// 自签工具会改写 Bundle ID，硬拼出来的值对不上实际安装的扩展。
    nonisolated private static var bundledProviderIdentifier: String? {
        guard
            let plugins = Bundle.main.builtInPlugInsURL,
            let contents = try? FileManager.default.contentsOfDirectory(
                at: plugins,
                includingPropertiesForKeys: nil
            )
        else { return nil }

        return contents
            .first { $0.lastPathComponent.hasPrefix("WlocTunnel") }
            .flatMap(Bundle.init(url:))?
            .bundleIdentifier
    }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        self.interfaceAddress = preferences.string(forKey: Self.ifaceKey)
            ?? TunnelConfiguration.defaultIfaceIP
        self.peerAddress = preferences.string(forKey: Self.peerKey)
            ?? TunnelConfiguration.defaultPeerIP
        self.status = Self.isBundled ? .notConfigured : .unavailable
    }

    deinit {
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
        }
    }

    // MARK: - 配置

    /// 两端地址都可改，是为了把隧道让给其他 sideload 程序用——它们约定的地址不尽相同。
    /// 改动在下次启动隧道时生效。
    func updateAddresses(interface: String, peer: String) -> String? {
        guard let iface = CIDREndpoint(interface, defaultPrefix: 24) else {
            return "本机地址格式不正确，请填写形如 10.7.1.1/32 的地址。"
        }
        guard let peerEndpoint = CIDREndpoint(peer, defaultPrefix: 32) else {
            return "对端地址格式不正确，请填写形如 10.7.0.1/32 的地址。"
        }
        guard iface.ip != peerEndpoint.ip else {
            return "两端地址不能相同。"
        }

        interfaceAddress = iface.formatted
        peerAddress = peerEndpoint.formatted
        preferences.set(interfaceAddress, forKey: Self.ifaceKey)
        preferences.set(peerAddress, forKey: Self.peerKey)
        return nil
    }

    func resetAddresses() {
        _ = updateAddresses(
            interface: TunnelConfiguration.defaultIfaceIP,
            peer: TunnelConfiguration.defaultPeerIP
        )
    }

    // MARK: - 生命周期

    /// 读取系统里已有的 VPN 配置。界面出现时调用。
    func prepare() async {
        guard Self.isBundled else {
            status = .unavailable
            return
        }

        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            let existing = managers.first { candidate in
                let proto = candidate.protocolConfiguration as? NETunnelProviderProtocol
                return proto?.providerBundleIdentifier == Self.bundledProviderIdentifier
            }

            manager = existing
            observeStatus(of: existing)
            status = existing.map { Self.status(from: $0.connection.status) } ?? .notConfigured
        } catch {
            status = .failed(Self.message(for: error))
        }
    }

    func start() async {
        guard Self.isBundled else {
            status = .unavailable
            return
        }

        status = .connecting
        do {
            let manager = try await installedManager()
            // 地址随本次启动下发，扩展进程读不到主 app 的 UserDefaults。
            try manager.connection.startVPNTunnel(options: [
                TunnelConfiguration.ifaceIPKey: interfaceAddress as NSString,
                TunnelConfiguration.peerIPKey: peerAddress as NSString
            ])
        } catch {
            status = .failed(Self.message(for: error))
        }
    }

    func stop() {
        ownedBySession = false
        guard let manager else { return }
        status = .disconnecting
        manager.connection.stopVPNTunnel()
    }

    /// 为位置会话启用隧道，返回是否连上。
    ///
    /// 与 `startAndWait()` 的区别是它记一笔「这条隧道是我们为会话拉起来的」，
    /// 会话结束时才好决定要不要收尾。隧道本来就在跑时不记账——那是用户自己在设置
    /// 里开的，多半为了让别的 sideload 工具（StikDebug 一类）共用这个地址，
    /// 会话一结束就给人拆掉会坏事。
    func startForSession() async -> Bool {
        if status == .connected { return true }
        ownedBySession = true
        await start()
        return await waitUntilConnected()
    }

    /// 会话结束了：只有隧道是我们为它拉起来的才关掉。
    func stopIfStartedForSession() {
        guard ownedBySession else { return }
        stop()
    }

    /// 当前这条隧道会不会随会话结束一起关掉。
    /// 界面用它决定要不要向用户承诺「停止时同时关闭 VPN 连接」——手动开的隧道
    /// 不会被关，那就不能这么写。
    var willStopWithSession: Bool { ownedBySession }

    /// 启用隧道并等到真正连上，返回是否成功。
    ///
    /// `start()` 只是把隧道拉起来就返回，连接是异步完成的。紧随其后的动作（发现
    /// 设备、下发坐标）一旦在隧道就绪前执行，会因为对端地址不可达而失败，所以要
    /// 等。快捷指令与位置会话两边都要这么等，放在这里共用。
    func startAndWait() async -> Bool {
        if status == .connected { return true }
        await start()
        return await waitUntilConnected()
    }

    /// 等到隧道连上，或确定连不上。
    func waitUntilConnected() async -> Bool {
        for _ in 0..<40 {  // × 250 毫秒 ≈ 10 秒
            switch status {
            case .connected:
                return true
            case .failed, .unavailable:
                return false
            case .notConfigured, .disconnected, .connecting, .disconnecting:
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return status == .connected
    }

    // MARK: - 私有

    /// 取出已保存的配置，没有就建一个。地址每次都写回，改过之后才会生效。
    private func installedManager() async throws -> NETunnelProviderManager {
        let target = manager ?? NETunnelProviderManager()

        let proto = (target.protocolConfiguration as? NETunnelProviderProtocol)
            ?? NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Self.bundledProviderIdentifier
        // 回环隧道没有真正的服务端，这里只是 NEVPNProtocol 的必填项。
        proto.serverAddress = CIDREndpoint(peerAddress)?.ip ?? peerAddress
        proto.providerConfiguration = [
            TunnelConfiguration.ifaceIPKey: interfaceAddress,
            TunnelConfiguration.peerIPKey: peerAddress
        ]

        target.protocolConfiguration = proto
        target.localizedDescription = TunnelConfiguration.displayName
        target.isEnabled = true

        try await target.saveToPreferences()
        // 保存后必须重新载入：saveToPreferences 之后的对象在启动隧道前需要刷新，
        // 否则会拿到 NEVPNErrorConfigurationInvalid。
        try await target.loadFromPreferences()

        manager = target
        observeStatus(of: target)
        return target
    }

    private func observeStatus(of manager: NETunnelProviderManager?) {
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
            self.statusObserver = nil
        }
        guard let manager else { return }

        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: manager.connection,
            queue: .main
        ) { [weak self] _ in
            // 闭包里不碰 manager 与 notification 的内容：两者都不是 Sendable，
            // 捕获进来过不了并发检查。只发一个信号，回到主线程再读状态。
            // weak 必须写在外层：写在内层 Task 上，外层仍会强引用 self。
            Task { @MainActor in
                self?.refreshStatus()
            }
        }
    }

    private func refreshStatus() {
        guard let manager else { return }
        status = Self.status(from: manager.connection.status)
    }

    private nonisolated static func status(from vpn: NEVPNStatus) -> Status {
        switch vpn {
        case .invalid: return .notConfigured
        case .disconnected: return .disconnected
        case .connecting, .reasserting: return .connecting
        case .connected: return .connected
        case .disconnecting: return .disconnecting
        @unknown default: return .disconnected
        }
    }

    /// 缺少 entitlement 是最容易遇到的失败，系统给的原始文案完全看不出原因。
    private static func message(for error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NEVPNErrorDomain,
           NEVPNError.Code(rawValue: nsError.code) == .configurationInvalid {
            return "系统拒绝了隧道配置。多数情况是签名证书缺少 Network Extension 权限——"
                + "免费开发者证书无法启用该权限，需要用付费或企业证书重新签名。"
        }
        return error.localizedDescription
    }
}
