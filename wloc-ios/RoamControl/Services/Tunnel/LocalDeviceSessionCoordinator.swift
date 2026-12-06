import CoreLocation
import Foundation
import Network
import Observation
import RoamPairingFFI
import UIKit

enum DeviceSessionPhase: Equatable {
    case idle
    case openingTunnel
    case discovering
    case connecting
    case active(LocationTarget)
    case stopping
    case failed(String)
}

enum MobileDataGuidance: Equatable {
    case connectionHelp
    case turnOff
    case turnBackOn
}

enum ActiveLocationUpdateResult: Equatable {
    case unavailable
    case updated
    case failed
}

@MainActor
@Observable
final class LocalDeviceSessionCoordinator: NSObject {
    private struct PendingSession {
        let pairingRecord: Data
        let target: LocationTarget
    }

    private struct RemotePairingService: Sendable {
        let port: UInt16
        let identifier: String
        let authTag: String
        /// 设备解析出的全部对端地址（LocalDevVPN 下含 10.7.0.1 + IPv6 等），掉线时逐个切换。
        var addresses: [String] = []
    }

    /// 从 Bonjour 解析结果取出全部数值 IP（IPv4/IPv6），用于掉线换地址恢复。
    private static func peerAddresses(from service: NetService) -> [String] {
        var result: [String] = []
        for data in service.addresses ?? [] {
            let ip: String? = data.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return nil }
                let sa = base.assumingMemoryBound(to: sockaddr.self)
                let family = sa.pointee.sa_family
                guard family == sa_family_t(AF_INET) || family == sa_family_t(AF_INET6) else {
                    return nil
                }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(
                    sa, socklen_t(data.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST
                ) == 0 else { return nil }
                return String(cString: host)
            }
            // 跳过带 scope 的链路本地 IPv6（含 "%"）：原生层按 IpAddr 解析，带 scope 会被拒。
            if let ip, !ip.isEmpty, !ip.contains("%"), !result.contains(ip) {
                result.append(ip)
            }
        }
        return result
    }

    private static let defaultPeerAddress = "10.7.0.1"
    private static let enableURL = URL(string: "localdevvpn://enable?scheme=roamcontrol")!

    /// 会话要连的对端地址。
    ///
    /// 隧道版可以在设置里改两端地址（为了把地址让给别的 sideload 工具），改过之后
    /// 就不能再按写死的 10.7.0.1 去探测，否则永远探不到。标准版仍按 LocalDevVPN
    /// 的约定值。
    private var tunnelPeerAddress: String {
        guard LocalTunnelController.isBundled else { return Self.defaultPeerAddress }
        return CIDREndpoint(LocalTunnelController.shared.peerAddress)?.ip
            ?? Self.defaultPeerAddress
    }

    /// 本次会话按顺序尝试的对端地址：首选隧道地址（10.7.0.1，代理反射也靠它），其后是
    /// Bonjour 解析出的其他地址（LocalDevVPN 下的 IPv6 等备用路径）。相机杀掉当前路径时
    /// 换下一个恢复；代理场景解析不出可用备选，列表只剩 10.7.0.1，行为与此前一致。
    private var candidatePeerAddresses: [String] {
        var list = [tunnelPeerAddress]
        for addr in resolvedService?.addresses ?? [] where !list.contains(addr) {
            list.append(addr)
        }
        return list
    }

    private(set) var phase: DeviceSessionPhase = .idle {
        didSet {
            onPhaseChange?(phase)
            releaseTunnelIfSessionEnded()
        }
    }
    private(set) var mobileDataGuidance: MobileDataGuidance?

    var onPhaseChange: ((DeviceSessionPhase) -> Void)?

    private let browser = NetServiceBrowser()
    private let wifiPathMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private let wifiPathMonitorQueue = DispatchQueue(
        label: "com.yu9191.wloc.wifi-path",
        qos: .utility
    )
    private let serviceProbeQueue = DispatchQueue(
        label: "com.yu9191.wloc.service-probe",
        qos: .userInitiated
    )
    private var discoveredServices: [NetService] = []
    private var discoveryTimeout: Task<Void, Never>?
    private var automaticDiscoveryTask: Task<Void, Never>?
    private var networkDecisionTask: Task<Void, Never>?
    private var mobileDataDiscoveryLoopTask: Task<Void, Never>?
    private var mobileDataGuidanceDelay: Task<Void, Never>?
    private var tunnelProbeTask: Task<Void, Never>?
    private var tunnelReturnTimeout: Task<Void, Never>?
    private var pendingSession: PendingSession?
    private var resolvedService: RemotePairingService?
    private var sawNonMatchingService = false
    private var isDiscoveringServices = false
    private var hasRequestedTunnelThisAttempt = false
    private var wifiPathStatusIsKnown = false
    private var isWiFiPathSatisfied = false
    private var isMobileDataStartupMode = false
    private var serviceProbeConnection: NWConnection?
    private var serviceProbeTimeout: Task<Void, Never>?
    private var serviceProbeRetryTask: Task<Void, Never>?
    private var serviceProbeAttemptCount = 0

    private var activeSession: OpaquePointer?
    private var activeRunIdentifier: UUID?
    /// 下发坐标时施加的随机扰动半径，单位为米。0 表示关闭。
    var jitterRadiusMetres: Double = 0
    /// 虚拟外设路径（CoreAccessories iAP2，无需 VPN/配对记录）。
    var mfiSigner: RLMFiSigner?
    /// 虚拟外设认证通过后是否请求导航级定位（更耗电）。下次开始模拟时生效。
    var keepsNavigationSubscription = false
    private var accessorySession: AccessoryLocationSession?
    /// 虚拟外设认证通过后开启导航级定位订阅，让 locationd 向外设请求 GPS（0xFFFA）。
    /// 保活只用 3 公里精度，不会触发这一步。
    private let navigationSubscription = LiveCoreLocationMonitor()

    /// 普通后台任务，位置会话期间兜底维持约三十秒（主保活是 BackgroundKeepAlive）。
    private var legacyBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var workerIsRunning = false
    /// 位置会话活着时是否占着后台保活（静态、移动都占，避免切到相机等应用时被挂起）。
    private var holdsBackgroundKeepAlive = false
    /// 相机等应用会短暂占用 GPS，把 DVT 模拟会话顶断；掉线后自动重连的计数与任务。
    private var locationReconnectAttempts = 0
    private var locationReconnectTask: Task<Void, Never>?
    private static let maxLocationReconnectAttempts = 30
    /// 当前使用的对端地址在候选列表中的下标（0 = 首选隧道地址 10.7.0.1）。
    private var resolvedPeerAddressIndex = 0
    private var cancellationRequested = false
    private var pendingFailureMessage: String?

    override init() {
        super.init()
        browser.delegate = self
        browser.includesPeerToPeer = true
        wifiPathMonitor.pathUpdateHandler = { [weak self] path in
            let isSatisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.wifiPathStatusIsKnown = true
                self?.isWiFiPathSatisfied = isSatisfied
            }
        }
        wifiPathMonitor.start(queue: wifiPathMonitorQueue)
    }

    var isBusy: Bool {
        switch phase {
        case .openingTunnel, .discovering, .connecting, .stopping:
            true
        case .idle, .active, .failed:
            false
        }
    }

    func start(pairingRecord: Data, target: LocationTarget) {
        guard !workerIsRunning, !isBusy else { return }

#if targetEnvironment(simulator)
        phase = .failed("启动位置会话需要真机 iPhone。")
#else
        cancellationRequested = false
        pendingFailureMessage = nil
        mobileDataGuidance = nil
        hasRequestedTunnelThisAttempt = false
        isMobileDataStartupMode = false
        pendingSession = PendingSession(pairingRecord: pairingRecord, target: target)
        resolvedService = nil
        phase = .discovering
        routeStartupForCurrentNetwork()
#endif
    }

    /// 通过 CoreAccessories 虚拟外设发送位置，无需 VPN/隧道/配对记录。
    func startVirtual(target: LocationTarget) {
        guard !workerIsRunning, !isBusy else { return }
        guard let mfiSigner else {
            phase = .failed("MFi 凭证未加载，无法启动虚拟外设通道。")
            return
        }
#if targetEnvironment(simulator)
        phase = .failed("启动位置会话需要真机 iPhone。")
#else
        cancellationRequested = false
        pendingFailureMessage = nil
        mobileDataGuidance = nil

        let converted = CoordinateConverter.coordinateForDevice(
            latitude: target.latitude,
            longitude: target.longitude
        )
        let deviceCoordinate = LocationJitter.apply(
            to: CLLocationCoordinate2D(latitude: converted.latitude, longitude: converted.longitude),
            radiusMetres: jitterRadiusMetres
        )

        pendingSession = PendingSession(pairingRecord: Data(), target: target)
        phase = .connecting
        beginLegacyBackgroundTask()
        acquireBackgroundKeepAlive()

        let session = AccessoryLocationSession(
            initialLocation: TargetLocation(
                latitude: deviceCoordinate.latitude,
                longitude: deviceCoordinate.longitude
            ),
            onEvent: { _ in },
            onSnapshot: { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    self?.handleAccessorySnapshot(snapshot, target: target)
                }
            }
        )
        accessorySession = session
        session.startVirtual(mfiSigner: mfiSigner)
#endif
    }

    private func handleAccessorySnapshot(_ snapshot: SessionSnapshot, target: LocationTarget) {
        guard accessorySession != nil else { return }

        if !snapshot.isRunning {
            let wasWorking = workerIsRunning
            accessorySession = nil
            workerIsRunning = false
            navigationSubscription.stop()
            if cancellationRequested {
                cancellationRequested = false
                clearPendingSession()
                phase = .idle
            } else if let err = snapshot.lastError {
                clearPendingSession()
                phase = .failed(err)
            } else {
                clearPendingSession()
                phase = .idle
            }
            finishBackgroundTask(success: true)
            if wasWorking { releaseBackgroundKeepAlive() }
            return
        }

        if snapshot.authenticated, !workerIsRunning {
            workerIsRunning = true
            locationReconnectAttempts = 0
            phase = .active(target)
            if keepsNavigationSubscription {
                navigationSubscription.requestAndStart()
            }
        }
    }

    func handleOpenURL(_ url: URL) {
        guard url.scheme?.lowercased() == "roamcontrol" else { return }
        guard pendingSession != nil else { return }
        guard phase == .openingTunnel || phase == .discovering else { return }

        tunnelReturnTimeout?.cancel()
        tunnelReturnTimeout = nil
        guard mobileDataGuidance != .turnOff else { return }
        if isMobileDataStartupMode {
            enterMobileDataGuidance()
        } else {
            beginDiscovery(showConnectionHelpIfUnavailable: true)
        }
    }

    @discardableResult
    func updateLocation(_ target: LocationTarget) -> ActiveLocationUpdateResult {
        guard workerIsRunning, case .active = phase, let pendingSession else { return .unavailable }

        let converted = CoordinateConverter.coordinateForDevice(
            latitude: target.latitude,
            longitude: target.longitude
        )
        let deviceCoordinate = LocationJitter.apply(
            to: CLLocationCoordinate2D(latitude: converted.latitude, longitude: converted.longitude),
            radiusMetres: jitterRadiusMetres
        )

        // 虚拟外设路径：直接更新坐标盒并唤醒 NMEA 流
        if let accessorySession {
            accessorySession.locationBox.set(
                TargetLocation(latitude: deviceCoordinate.latitude, longitude: deviceCoordinate.longitude)
            )
            accessorySession.notifyLocationUpdated()
            self.pendingSession = PendingSession(pairingRecord: pendingSession.pairingRecord, target: target)
            phase = .active(target)
            return .updated
        }

        guard let activeSession else { return .unavailable }

        guard rc_location_session_update(
            activeSession,
            deviceCoordinate.latitude,
            deviceCoordinate.longitude
        ) == 0 else {
            fail("wloc 无法更新当前位置。")
            return .failed
        }

        self.pendingSession = PendingSession(
            pairingRecord: pendingSession.pairingRecord,
            target: target
        )
        phase = .active(target)
        return .updated
    }

    /// 用户在引导弹窗里主动要求启用隧道。
    func enableTunnel() {
#if !targetEnvironment(simulator)
        if pendingSession != nil, !workerIsRunning {
            enableTunnelForPendingSession()
            return
        }

        // 没有待处理会话时只把隧道拉起来。代理应用提供隧道时无人可唤起——
        // 它本来就该常驻运行，这里什么也不做。
        guard TunnelProvider.current == .builtIn else {
            if TunnelProvider.current.needsExternalLaunch {
                openExternalTunnelApp()
            }
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let controller = LocalTunnelController.shared
            await controller.prepare()
            if controller.status == .notConfigured, !self.isApplicationActive {
                self.fail(TunnelProvider.builtIn.initialSetupGuidance)
                return
            }
            _ = await controller.startAndWait()
        }
#endif
    }

    func dismissMobileDataGuidance() {
        mobileDataGuidance = nil
    }

    func confirmMobileDataIsOff() {
        guard mobileDataGuidance == .turnOff else { return }
        guard pendingSession != nil else {
            // 会话已失效时若静默返回，用户只会看到一个点了毫无反应的按钮。
            fail("位置会话已中断，请重新点按「开始位置模拟」。")
            return
        }
        automaticDiscoveryTask?.cancel()
        mobileDataDiscoveryLoopTask?.cancel()
        mobileDataDiscoveryLoopTask = nil
        automaticDiscoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, let self else { return }
            self.automaticDiscoveryTask = nil
            self.startMobileDataDiscoveryLoop()
        }
    }

    func useMobileDataGuidance() {
        guard mobileDataGuidance == .connectionHelp, pendingSession != nil else { return }
        isMobileDataStartupMode = true
        enterMobileDataGuidance()
    }

    func retryConnection() {
        guard mobileDataGuidance == .connectionHelp, pendingSession != nil else { return }
        mobileDataGuidance = nil
        resolvedService = nil
        beginDiscovery(showConnectionHelpIfUnavailable: true)
    }

    func appDidBecomeActive() {
        if
            phase == .openingTunnel,
            pendingSession != nil,
            !workerIsRunning
        {
            automaticDiscoveryTask?.cancel()
            automaticDiscoveryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                guard
                    !Task.isCancelled,
                    let self,
                    self.pendingSession != nil,
                    self.phase == .openingTunnel,
                    !self.workerIsRunning
                else { return }

                self.automaticDiscoveryTask = nil
                if self.isMobileDataStartupMode {
                    self.enterMobileDataGuidance()
                } else {
                    self.beginDiscovery(showConnectionHelpIfUnavailable: true)
                }
            }
            return
        }

        guard mobileDataGuidance == .turnOff else { return }
        startMobileDataDiscoveryLoop()
    }

    func stop() {
        mobileDataGuidance = nil
        locationReconnectTask?.cancel()
        locationReconnectTask = nil
        switch phase {
        case .idle:
            return
        case .openingTunnel, .discovering:
            cancellationRequested = true
            cleanupDiscovery()
            clearPendingSession()
            phase = .idle
        case .connecting, .active:
            cancellationRequested = true
            phase = .stopping
            if let activeSession {
                rc_location_session_cancel(activeSession)
            } else if let accessorySession {
                accessorySession.stop()
                // 等待 onSnapshot(isRunning:false) 回调收尾，不在此处 nil
            } else {
                // 掉线重连等待期没有活会话可取消（上面已取消重连任务）：直接收尾回 idle，
                // 否则 phase 卡在 .stopping，isBusy 一直为真、start() 被挡，只能靠 reset() 恢复。
                clearPendingSession()
                phase = .idle
            }
        case .stopping:
            break
        case .failed:
            clearPendingSession()
            phase = .idle
        }
    }

    func reset() {
        stop()
        if !workerIsRunning {
            clearPendingSession()
            phase = .idle
        }
    }

    private func beginDiscovery(
        reportTimeout: Bool = true,
        enableTunnelIfUnavailable: Bool = false,
        showConnectionHelpIfUnavailable: Bool = false
    ) {
        cleanupDiscovery()
        sawNonMatchingService = false
        isDiscoveringServices = true
        phase = .discovering
        browser.delegate = self
        browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")

        if showConnectionHelpIfUnavailable {
            mobileDataGuidanceDelay = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard
                    !Task.isCancelled,
                    let self,
                    self.pendingSession != nil,
                    self.phase == .discovering,
                    !self.workerIsRunning,
                    self.resolvedService == nil
                else { return }
                self.mobileDataGuidance = .connectionHelp
            }
        }

        if enableTunnelIfUnavailable {
            tunnelProbeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard
                    !Task.isCancelled,
                    let self,
                    self.pendingSession != nil,
                    self.phase == .discovering,
                    !self.workerIsRunning,
                    self.resolvedService == nil
                else { return }

                self.tunnelProbeTask = nil
                self.enableTunnelForPendingSession()
            }
        }

        if reportTimeout {
            discoveryTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard let self, self.phase == .discovering else { return }
                let provider = TunnelProvider.current
                if self.sawNonMatchingService {
                    self.fail(provider.staleBroadcastFailure)
                } else {
                    self.fail(provider.discoveryFailure)
                }
            }
        }
    }

    private func resolve(_ service: NetService) {
        service.delegate = self
        service.includesPeerToPeer = true
        service.schedule(in: .main, forMode: .common)
        service.resolve(withTimeout: 8)
        discoveredServices.append(service)
    }

    private func useResolvedService(_ service: NetService) {
        guard phase == .discovering else { return }
        guard service.port > 0, service.port <= Int(UInt16.max) else { return }
        guard
            let txtData = service.txtRecordData(),
            let identifierData = NetService.dictionary(fromTXTRecord: txtData)["identifier"],
            let authTagData = NetService.dictionary(fromTXTRecord: txtData)["authTag"]
        else { return }

        let identifier = String(decoding: identifierData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let authTag = String(decoding: authTagData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty, !authTag.isEmpty else { return }
        guard let pairingRecord = pendingSession?.pairingRecord else { return }

        let matchesPairedDevice = pairingRecord.withUnsafeBytes { recordBytes in
            guard let recordBaseAddress = recordBytes.bindMemory(to: UInt8.self).baseAddress else {
                return false
            }

            return identifier.withCString { serviceIdentifier in
                authTag.withCString { authTag in
                    rc_pairing_record_matches_service(
                        recordBaseAddress,
                        pairingRecord.count,
                        serviceIdentifier,
                        authTag
                    ) == 1
                }
            }
        }

        guard matchesPairedDevice else {
            sawNonMatchingService = true
            service.startMonitoring()
            return
        }

        guard serviceProbeConnection == nil, serviceProbeRetryTask == nil else { return }
        verifyServiceIsReachable(RemotePairingService(
            port: UInt16(service.port),
            identifier: identifier,
            authTag: authTag,
            addresses: Self.peerAddresses(from: service)
        ))
    }

    private func submitLocationTask() {
        guard pendingSession != nil, resolvedService != nil else {
            fail("wloc 无法准备所选位置。")
            return
        }
        phase = .connecting
        // 不用系统的持续处理后台任务（strategy=.fail 到期会在灵动岛显示失败）；
        // 由 CLLocationManager 后台模式（BackgroundKeepAlive）持续保活，与 WrapPin 一致。
        beginLocationSession()
    }

    private func beginLocationSession() {
        guard phase == .connecting, !workerIsRunning else { return }
        // 主保活是 CLLocationManager 后台模式（BackgroundKeepAlive）；另起一个普通后台任务
        // 兜底约三十秒。不用系统的持续处理后台任务：strategy=.fail 到期会在灵动岛显示失败。
        beginLegacyBackgroundTask()
        runNativeLocationSession()
    }

    /// 普通后台任务无需在 Info.plist 中声明标识符，可作为持续处理任务不可用时的退路。
    private func beginLegacyBackgroundTask() {
        endLegacyBackgroundTask()
        legacyBackgroundTaskID = UIApplication.shared.beginBackgroundTask(
            withName: "wloc.location"
        ) { [weak self] in
            Task { @MainActor in
                self?.endLegacyBackgroundTask()
            }
        }
    }

    private func endLegacyBackgroundTask() {
        guard legacyBackgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(legacyBackgroundTaskID)
        legacyBackgroundTaskID = .invalid
    }

    private func runNativeLocationSession() {
        guard let pendingSession, let resolvedService else {
            fail("wloc 丢失了位置会话的详细信息。")
            return
        }
        guard let session = rc_location_session_create() else {
            fail("wloc 无法启动其位置引擎。")
            return
        }

        let runIdentifier = UUID()
        activeRunIdentifier = runIdentifier
        activeSession = session
        workerIsRunning = true
        acquireBackgroundKeepAlive()

        let sessionBits = UInt(bitPattern: session)
        let contextBits = UInt(bitPattern: Unmanaged.passRetained(self).toOpaque())
        let pairingRecord = pendingSession.pairingRecord
        let target = pendingSession.target
        let candidates = candidatePeerAddresses
        let peerAddressString = candidates[min(resolvedPeerAddressIndex, candidates.count - 1)]
        let jitterRadius = jitterRadiusMetres

        DispatchQueue.global(qos: .userInitiated).async {
            guard
                let session = OpaquePointer(bitPattern: sessionBits),
                let context = UnsafeMutableRawPointer(bitPattern: contextBits)
            else { return }

            let converted = CoordinateConverter.coordinateForDevice(
                latitude: target.latitude,
                longitude: target.longitude
            )
            let deviceCoordinate = LocationJitter.apply(
                to: CLLocationCoordinate2D(
                    latitude: converted.latitude,
                    longitude: converted.longitude
                ),
                radiusMetres: jitterRadius
            )

            var result = RCLocationResult()
            let returnCode = pairingRecord.withUnsafeBytes { recordBytes in
                guard let recordBaseAddress = recordBytes.bindMemory(to: UInt8.self).baseAddress else {
                    return Int32(-1)
                }

                return peerAddressString.withCString { peerAddress in
                    resolvedService.identifier.withCString { serviceIdentifier in
                        resolvedService.authTag.withCString { authTag in
                            rc_location_session_run(
                                session,
                                recordBaseAddress,
                                pairingRecord.count,
                                peerAddress,
                                resolvedService.port,
                                serviceIdentifier,
                                authTag,
                                deviceCoordinate.latitude,
                                deviceCoordinate.longitude,
                                locationStartedCallback,
                                context,
                                &result
                            )
                        }
                    }
                }
            }

            let outcome = NativeLocationOutcome(result: result, returnCode: returnCode)
            rc_location_result_destroy(&result)

            DispatchQueue.main.async {
                if let session = OpaquePointer(bitPattern: sessionBits) {
                    rc_location_session_destroy(session)
                }
                let coordinator = Unmanaged<LocalDeviceSessionCoordinator>
                    .fromOpaque(context)
                    .takeRetainedValue()
                coordinator.nativeLocationFinished(outcome, runIdentifier: runIdentifier)
            }
        }
    }

    fileprivate func nativeLocationStarted() {
        guard workerIsRunning else { return }
        if cancellationRequested {
            // 若 Swift 在 Rust 真正进入 run 之前就调了 cancel，run 开头的 cancelled.store(false)
            // 会把它冲掉；此刻会话已起来，补发一次 cancel 让它停，否则定位生效但界面卡在 .stopping。
            if let activeSession { rc_location_session_cancel(activeSession) }
            return
        }
        guard let target = pendingSession?.target else { return }
        locationReconnectAttempts = 0
        // 成功连上就把地址轮换归零，否则每开一次相机掉线就 +1，几次后候选地址耗尽直接失败。
        resolvedPeerAddressIndex = 0
        mobileDataDiscoveryLoopTask?.cancel()
        mobileDataDiscoveryLoopTask = nil
        phase = .active(target)
        if mobileDataGuidance == .turnOff {
            mobileDataGuidance = .turnBackOn
        }
    }

    private func nativeLocationFinished(
        _ outcome: NativeLocationOutcome,
        runIdentifier: UUID
    ) {
        guard activeRunIdentifier == runIdentifier else { return }

        activeRunIdentifier = nil
        activeSession = nil
        workerIsRunning = false

        if let pendingFailureMessage {
            self.pendingFailureMessage = nil
            mobileDataGuidance = nil
            clearPendingSession()
            phase = .failed(pendingFailureMessage)
            finishBackgroundTask(success: false)
            releaseBackgroundKeepAlive()
            return
        }

        if cancellationRequested {
            cancellationRequested = false
            clearPendingSession()
            phase = .idle
            finishBackgroundTask(success: true)
            releaseBackgroundKeepAlive()
            return
        }

        switch outcome {
        case .success:
            mobileDataGuidance = nil
            clearPendingSession()
            phase = .idle
            finishBackgroundTask(success: true)
            releaseBackgroundKeepAlive()
        case .failure(let rawMessage):
            let failure = PairingEngineMessages.localized(rawMessage)

            if failure.kind == .tunnelNotReady {
                resolvedService = nil
                finishBackgroundTask(success: false)
                releaseBackgroundKeepAlive()
                if isMobileDataStartupMode {
                    enterMobileDataGuidance()
                } else if hasRequestedTunnelThisAttempt {
                    phase = .discovering
                    mobileDataGuidance = .connectionHelp
                } else {
                    enableTunnelForPendingSession()
                }
                return
            }

            // 相机等应用短暂占用 GPS 会顶断 DVT 模拟会话。会话原本已生效、用户没主动停、
            // 隧道与服务仍在，就延迟自动重连（和上游/Locus 一致），重连间隙不释放保活。
            // 相机会杀掉当前对端地址的连接，有备用地址时轮换一个往往更快接上；最多重试
            // maxLocationReconnectAttempts 次（约两分钟），成功即在 nativeLocationStarted 清零。
            if case .active = phase,
               resolvedService != nil,
               pendingSession != nil,
               locationReconnectAttempts < Self.maxLocationReconnectAttempts {
                locationReconnectAttempts += 1
                let candidateCount = candidatePeerAddresses.count
                if candidateCount > 1 {
                    resolvedPeerAddressIndex = locationReconnectAttempts % candidateCount
                }
                scheduleLocationReconnect()
                return
            }

            mobileDataGuidance = nil
            clearPendingSession()
            phase = .failed(annotated(failure))
            finishBackgroundTask(success: false)
            releaseBackgroundKeepAlive()
        }
    }

    /// 掉线后延迟重连。相机等应用占用会顶断会话时，几秒内重发恢复，用户基本无感。
    private func scheduleLocationReconnect() {
        locationReconnectTask?.cancel()
        locationReconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            guard !self.cancellationRequested,
                  !self.workerIsRunning,
                  self.pendingSession != nil,
                  self.resolvedService != nil else { return }
            self.runNativeLocationSession()
        }
    }

    /// 连不上这一类失败，多补一句提醒。
    ///
    /// 代理类应用拿着默认路由时，去对端地址的连接会被它接走，握手对上的不是真正的
    /// 配对服务，报出来却是一句「拒绝了已保存的配对会话」，看不出真因。iOS 同时
    /// 只允许一条 VPN 生效，而应用管不了别人的 VPN，只能提醒用户自己断开。
    private func annotated(_ failure: PairingEngineMessages.Localized) -> String {
        guard failure.kind == .unreachable else { return failure.text }
        // 隧道本来就由代理提供时不能这么提示——让人去断开代理正好是反的。
        guard TunnelProvider.current != .proxyApp else { return failure.text }
        return failure.text + "\n\n" + TunnelProvider.otherVPNHint
    }

    private func fail(_ message: String) {
        tunnelReturnTimeout?.cancel()
        tunnelReturnTimeout = nil
        mobileDataGuidance = nil
        cleanupDiscovery()

        if workerIsRunning, let activeSession {
            pendingFailureMessage = message
            rc_location_session_cancel(activeSession)
        } else {
            clearPendingSession()
        }

        phase = .failed(message)
        finishBackgroundTask(success: false)
    }

    private func cleanupDiscovery() {
        isDiscoveringServices = false
        cleanupServiceProbe()
        discoveryTimeout?.cancel()
        discoveryTimeout = nil
        mobileDataGuidanceDelay?.cancel()
        mobileDataGuidanceDelay = nil
        tunnelProbeTask?.cancel()
        tunnelProbeTask = nil
        browser.stop()

        for service in discoveredServices {
            service.stopMonitoring()
            service.stop()
            service.remove(from: .main, forMode: .common)
            service.delegate = nil
        }
        discoveredServices = []
    }

    private func verifyServiceIsReachable(_ service: RemotePairingService) {
        guard
            phase == .discovering,
            pendingSession != nil,
            serviceProbeConnection == nil
        else { return }
        guard let port = NWEndpoint.Port(rawValue: service.port) else {
            handleServiceProbeResult(false, service: service)
            return
        }

        serviceProbeAttemptCount += 1
        let connection = NWConnection(
            host: NWEndpoint.Host(tunnelPeerAddress),
            port: port,
            using: .tcp
        )
        serviceProbeConnection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let connection else { return }
            switch state {
            case .ready:
                Task { @MainActor [weak self] in
                    self?.finishServiceProbe(connection, service: service, reachable: true)
                }
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    self?.finishServiceProbe(connection, service: service, reachable: false)
                }
            case .setup, .waiting, .preparing:
                break
            @unknown default:
                break
            }
        }

        serviceProbeTimeout = Task { @MainActor [weak self, weak connection] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self, let connection else { return }
            self.finishServiceProbe(connection, service: service, reachable: false)
        }
        connection.start(queue: serviceProbeQueue)
    }

    private func finishServiceProbe(
        _ connection: NWConnection,
        service: RemotePairingService,
        reachable: Bool
    ) {
        guard serviceProbeConnection === connection else { return }
        serviceProbeConnection = nil
        serviceProbeTimeout?.cancel()
        serviceProbeTimeout = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        handleServiceProbeResult(reachable, service: service)
    }

    private func handleServiceProbeResult(
        _ reachable: Bool,
        service: RemotePairingService
    ) {
        guard phase == .discovering, pendingSession != nil else { return }

        if reachable {
            serviceProbeAttemptCount = 0
            resolvedService = service
            mobileDataDiscoveryLoopTask?.cancel()
            mobileDataDiscoveryLoopTask = nil
            if mobileDataGuidance == .connectionHelp {
                mobileDataGuidance = nil
            }
            cleanupDiscovery()
            submitLocationTask()
            return
        }

        if isMobileDataStartupMode {
            serviceProbeAttemptCount = 0
            return
        }

        if !hasRequestedTunnelThisAttempt {
            serviceProbeAttemptCount = 0
            enableTunnelForPendingSession()
            return
        }

        guard serviceProbeAttemptCount < 3 else {
            serviceProbeAttemptCount = 0
            mobileDataGuidance = .connectionHelp
            return
        }

        serviceProbeRetryTask?.cancel()
        serviceProbeRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            self.serviceProbeRetryTask = nil
            self.verifyServiceIsReachable(service)
        }
    }

    private func cleanupServiceProbe() {
        serviceProbeTimeout?.cancel()
        serviceProbeTimeout = nil
        serviceProbeRetryTask?.cancel()
        serviceProbeRetryTask = nil
        serviceProbeConnection?.stateUpdateHandler = nil
        serviceProbeConnection?.cancel()
        serviceProbeConnection = nil
        serviceProbeAttemptCount = 0
    }

    private func clearPendingSession() {
        locationReconnectTask?.cancel()
        locationReconnectTask = nil
        locationReconnectAttempts = 0
        resolvedPeerAddressIndex = 0
        automaticDiscoveryTask?.cancel()
        automaticDiscoveryTask = nil
        networkDecisionTask?.cancel()
        networkDecisionTask = nil
        mobileDataDiscoveryLoopTask?.cancel()
        mobileDataDiscoveryLoopTask = nil
        tunnelReturnTimeout?.cancel()
        tunnelReturnTimeout = nil
        cleanupDiscovery()
        pendingSession = nil
        resolvedService = nil
        hasRequestedTunnelThisAttempt = false
        isMobileDataStartupMode = false
        // 若虚拟会话还在跑（如 fail() 路径），先停再清；
        // 回调若再次触发 handleAccessorySnapshot，accessorySession 已 nil 会提前返回。
        accessorySession?.stop()
        accessorySession = nil
        navigationSubscription.stop()
    }

    private func finishBackgroundTask(success _: Bool) {
        endLegacyBackgroundTask()
    }

    // MARK: - 后台保活
    // DVT 位置模拟绑在到设备的活连接上，app 一被挂起连接就断、位置随之回退。靠 location
    // 后台模式（见 Info.plist + BackgroundKeepAlive）续命：CLLocationManager 的后台定位更新
    // 让系统不挂起 app，相机不打断它（audio 会被相机抢走，故不用）。静态定位同样需要。
    // 用引用计数，与摇杆/路径各自的占用叠加；holdsBackgroundKeepAlive 保证本协调器至多占一份。

    private func acquireBackgroundKeepAlive() {
        guard !holdsBackgroundKeepAlive else { return }
        holdsBackgroundKeepAlive = true
        BackgroundKeepAlive.shared.acquire()
    }

    private func releaseBackgroundKeepAlive() {
        guard holdsBackgroundKeepAlive else { return }
        holdsBackgroundKeepAlive = false
        BackgroundKeepAlive.shared.release()
    }

    /// 由快捷指令在后台触发时，唤起其他应用与显示引导都做不到，
    /// 只能直接尝试发现。
    private var isApplicationActive: Bool {
        UIApplication.shared.applicationState == .active
    }

    private func routeStartupForCurrentNetwork() {
        networkDecisionTask?.cancel()
        networkDecisionTask = nil
        mobileDataGuidance = nil

        // 后台没有可交互界面，移动数据引导那条路走不通，统一直接发现。
        guard isApplicationActive else {
            beginDiscovery(reportTimeout: true)
            return
        }

        if wifiPathStatusIsKnown {
            if isWiFiPathSatisfied {
                beginDiscovery(enableTunnelIfUnavailable: true)
            } else {
                isMobileDataStartupMode = true
                enableTunnelForPendingSession()
            }
            return
        }

        networkDecisionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard
                !Task.isCancelled,
                let self,
                self.pendingSession != nil,
                !self.workerIsRunning
            else { return }

            self.networkDecisionTask = nil
            if self.wifiPathStatusIsKnown, !self.isWiFiPathSatisfied {
                self.isMobileDataStartupMode = true
                self.enableTunnelForPendingSession()
            } else {
                self.beginDiscovery(enableTunnelIfUnavailable: true)
            }
        }
    }

    private func enterMobileDataGuidance() {
        guard pendingSession != nil, !workerIsRunning else { return }
        cleanupDiscovery()
        phase = .discovering
        mobileDataGuidance = .turnOff
        startMobileDataDiscoveryLoop()
    }

    private func startMobileDataDiscoveryLoop() {
        guard
            isMobileDataStartupMode,
            mobileDataGuidance == .turnOff,
            pendingSession != nil,
            !workerIsRunning
        else { return }

        mobileDataDiscoveryLoopTask?.cancel()
        mobileDataDiscoveryLoopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard
                    let self,
                    self.isMobileDataStartupMode,
                    self.mobileDataGuidance == .turnOff,
                    self.pendingSession != nil,
                    !self.workerIsRunning
                else { return }

                self.resolvedService = nil
                self.beginDiscovery(reportTimeout: false)
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func enableTunnelForPendingSession() {
#if !targetEnvironment(simulator)
        guard pendingSession != nil, !workerIsRunning else { return }

        let provider = TunnelProvider.current
        guard provider == .builtIn else {
            // 代理应用提供隧道时没有「唤起」这回事——它本来就在跑。找不到设备只
            // 可能是它没开或没把回环地址配好，交给发现去报超时，别跳到别的应用上。
            //
            // 同样因为不跳转，appDidBecomeActive 那条返回路径不会触发，
            // 移动数据引导得在这里自己接上——否则 5G 下没有本地链路，
            // 发现只会空转到超时，用户看到的就是一直「正在查找 iPhone」。
            guard provider.needsExternalLaunch else {
                if isMobileDataStartupMode {
                    enterMobileDataGuidance()
                } else {
                    beginDiscovery(showConnectionHelpIfUnavailable: true)
                }
                return
            }

            // LocalDevVPN 得跳过去开。后台状态下 iOS 不允许主动打开其他应用，
            // 硬调只会失败并误报「请先安装 LocalDevVPN」。此时直接尝试发现——
            // 由快捷指令触发的场景，隧道通常已经由指令自己启用好了。
            guard isApplicationActive else {
                beginDiscovery(reportTimeout: true)
                return
            }

            beginTunnelPreparation()
            openExternalTunnelApp()
            return
        }

        // 隧道版自己就是隧道的提供方，直接启用：不必跳出应用，后台也能做。
        beginTunnelPreparation()

        Task { @MainActor [weak self] in
            guard let self else { return }
            let controller = LocalTunnelController.shared
            await controller.prepare()

            // 首次建立配置时 saveToPreferences 会弹系统授权框，后台弹不出来。
            if controller.status == .notConfigured, !self.isApplicationActive {
                self.fail(TunnelProvider.builtIn.initialSetupGuidance)
                return
            }

            // 隧道本来就在跑的话路由早就生效了，不必白等；只有这次是我们拉起来的
            // 才需要给它留余量，见下面的 sleep。
            let wasAlreadyRunning = controller.status == .connected
            let connected = await controller.startForSession()
            guard
                self.pendingSession != nil,
                self.phase == .openingTunnel,
                !self.workerIsRunning
            else { return }

            guard connected else {
                if case .failed(let message) = controller.status {
                    self.fail(message)
                } else {
                    self.fail(
                        "本机隧道未能在预期时间内连接。\n\n" + TunnelProvider.otherVPNHint
                    )
                }
                return
            }

            if !wasAlreadyRunning {
                // 隧道报告已连接不等于路由已经可用。别的 VPN（Surge、ClashMi 一类）
                // 正在跑时，系统还要先把它拆掉再装这条的路由，这段更久。
                // 紧接着的探测预算很紧——900 毫秒超时 × 3 次、间隔 650 毫秒，
                // 四秒左右就会弹出「仍在连接」——不等的话会全部落空。
                // 快捷指令那条路之所以一直没问题，是因为它在两个动作之间垫了一秒。
                try? await Task.sleep(for: .milliseconds(2000))
                guard
                    self.pendingSession != nil,
                    self.phase == .openingTunnel,
                    !self.workerIsRunning
                else { return }
            }

            // 没有切换应用，appDidBecomeActive 那条返回路径不会触发，得自己往下走。
            if self.isMobileDataStartupMode {
                self.enterMobileDataGuidance()
            } else {
                self.beginDiscovery(showConnectionHelpIfUnavailable: true)
            }
        }
#endif
    }

    /// 会话结束后，把我们自己为它拉起来的隧道关掉。
    ///
    /// 挂在 phase 的 didSet 上而不是逐个结束点打补丁——结束路径有十来处
    /// （stop()、fail()、会话正常收尾、后台任务被拒……），漏一处就会留下一条
    /// 没人管的 VPN。
    ///
    /// 为什么要关：iOS 同时只允许一条 VPN 生效，隧道挂着用户就用不了代理类应用；
    /// 状态栏也会一直顶着 VPN 图标。用户手动开的隧道不动，判断在
    /// `LocalTunnelController.stopIfStartedForSession()` 里。
    private func releaseTunnelIfSessionEnded() {
        switch phase {
        case .idle, .failed:
            LocalTunnelController.shared.stopIfStartedForSession()
        case .openingTunnel, .discovering, .connecting, .active, .stopping:
            break
        }
    }

    /// 进入「正在准备隧道」阶段，两种提供方共用。
    private func beginTunnelPreparation() {
        cleanupDiscovery()
        mobileDataGuidance = nil
        hasRequestedTunnelThisAttempt = true
        phase = .openingTunnel
    }

    private func openExternalTunnelApp() {
#if !targetEnvironment(simulator)
        UIApplication.shared.open(Self.enableURL) { [weak self] opened in
            guard !opened else { return }
            Task { @MainActor in
                self?.fail(TunnelProvider.localDevVPN.initialSetupGuidance)
            }
        }
#endif
    }

}

extension LocalDeviceSessionCoordinator: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        MainActor.assumeIsolated {
            resolve(service)
        }
    }

    /// 浏览启动失败。
    ///
    /// 这里过去一律报「需要本地网络权限」，但 NetServiceBrowser 失败的原因不止一种
    /// （-72003 已有搜索在进行、-72004 参数错误、-72005 未找到，以及真正的策略拒绝），
    /// 写死一句话会把排查引向错误的方向。带上错误码，让反馈截图能直接定位。
    nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didNotSearch errorDict: [String: NSNumber]
    ) {
        // 直接摊平整个字典，不去引用 NSNetServicesErrorCode 那个常量——它在
        // Swift 3 就被重命名过，写死容易编译不过；这样还能把 errorDomain 一并带出。
        let detail = errorDict.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
        MainActor.assumeIsolated {
            fail("查找这台 iPhone 失败（\(detail)）。若为权限问题，请在「设置 › 隐私与安全性 › 本地网络」中允许后重试。")
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated {
            useResolvedService(sender)
        }
    }

    nonisolated func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        MainActor.assumeIsolated {
            useResolvedService(sender)
        }
    }
}

private enum NativeLocationOutcome: Sendable {
    case success
    case failure(String)

    init(result: RCLocationResult, returnCode: Int32) {
        guard returnCode != 0 else {
            self = .success
            return
        }

        let message: String
        if let errorMessage = result.error_message {
            message = String(cString: errorMessage)
        } else {
            message = ""
        }
        self = .failure(message.isEmpty ? "iPhone 未能启动位置会话。" : message)
    }
}

private let locationStartedCallback: RCLocationStartedCallback = { context in
    guard let context else { return }
    let contextBits = UInt(bitPattern: context)

    DispatchQueue.main.async {
        guard let context = UnsafeMutableRawPointer(bitPattern: contextBits) else { return }
        let coordinator = Unmanaged<LocalDeviceSessionCoordinator>
            .fromOpaque(context)
            .takeUnretainedValue()
        coordinator.nativeLocationStarted()
    }
}
