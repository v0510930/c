import Foundation
import Observation
import RoamPairingFFI

enum ConnectionCheckState: Equatable {
    case notRun
    case running
    case passed(String)
    case failed(String)
}

@MainActor
@Observable
final class ConnectionDiagnosticsCoordinator: NSObject {
    private let browser = NetServiceBrowser()
    private var pairingRecord: Data?
    private var discoveredServices: [NetService] = []
    private var timeoutTask: Task<Void, Never>?
    private var sawNonMatchingService = false

    private(set) var state: ConnectionCheckState = .notRun
    private(set) var lastChecked: Date?

    override init() {
        super.init()
        browser.delegate = self
        browser.includesPeerToPeer = true
    }

    func run(pairingRecord: Data?, sessionPhase: DeviceSessionPhase) {
        cancel(resetState: false)

        guard let pairingRecord else {
            finish(.failed("这台 iPhone 尚未配对。请打开“配对与连接”先完成配对。"))
            return
        }

        switch sessionPhase {
        case .active:
            finish(.passed("安全位置会话已激活并正常响应。"))
            return
        case .openingTunnel, .discovering, .connecting, .stopping:
            finish(.failed("wloc 正在变更连接。请等待其完成后再次运行检查。"))
            return
        case .idle, .failed:
            break
        }

#if targetEnvironment(simulator)
        finish(.failed("只能在真机 iPhone 上检查\(TunnelProvider.current.inlineName)的可达性。"))
#else
        self.pairingRecord = pairingRecord
        sawNonMatchingService = false
        state = .running
        browser.delegate = self
        browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")

        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, self.state == .running else { return }

            if self.sawNonMatchingService {
                self.finish(.failed(
                    "已通过\(TunnelProvider.current.inlineName)发现了设备，但其广播与已配对的 iPhone 不匹配。请将\(TunnelProvider.current.inlineName)关闭再开启后重试。"
                ))
            } else {
                self.finish(.failed(
                    "无法通过\(TunnelProvider.current.inlineName)访问这台 iPhone。请确认隧道已连接。使用移动数据时，请短暂打开飞行模式后重新检查。"
                ))
            }
        }
#endif
    }

    func cancel() {
        cancel(resetState: true)
    }

    private func cancel(resetState: Bool) {
        timeoutTask?.cancel()
        timeoutTask = nil
        browser.stop()

        for service in discoveredServices {
            service.stopMonitoring()
            service.stop()
            service.remove(from: .main, forMode: .common)
            service.delegate = nil
        }

        discoveredServices = []
        pairingRecord = nil
        sawNonMatchingService = false

        if resetState, state == .running {
            state = .notRun
        }
    }

    private func resolve(_ service: NetService) {
        guard state == .running else { return }
        service.delegate = self
        service.includesPeerToPeer = true
        service.schedule(in: .main, forMode: .common)
        service.resolve(withTimeout: 7)
        discoveredServices.append(service)
    }

    private func inspect(_ service: NetService) {
        guard state == .running, service.port > 0 else { return }
        service.startMonitoring()

        guard
            let pairingRecord,
            let txtData = service.txtRecordData()
        else { return }

        let values = NetService.dictionary(fromTXTRecord: txtData)
        guard
            let identifierData = values["identifier"],
            let authTagData = values["authTag"]
        else { return }

        let identifier = String(decoding: identifierData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let authTag = String(decoding: authTagData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty, !authTag.isEmpty else { return }

        let matchesPairedDevice = pairingRecord.withUnsafeBytes { recordBytes in
            guard let recordBaseAddress = recordBytes.bindMemory(to: UInt8.self).baseAddress else {
                return false
            }

            return identifier.withCString { serviceIdentifier in
                authTag.withCString { serviceAuthTag in
                    rc_pairing_record_matches_service(
                        recordBaseAddress,
                        pairingRecord.count,
                        serviceIdentifier,
                        serviceAuthTag
                    ) == 1
                }
            }
        }

        if matchesPairedDevice {
            finish(.passed("配对记录有效，且可通过\(TunnelProvider.current.inlineName)访问这台 iPhone。"))
        } else {
            sawNonMatchingService = true
        }
    }

    private func finish(_ newState: ConnectionCheckState) {
        cancel(resetState: false)
        state = newState
        lastChecked = Date()
    }
}

extension ConnectionDiagnosticsCoordinator: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        MainActor.assumeIsolated {
            resolve(service)
        }
    }

    nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didNotSearch errorDict: [String: NSNumber]
    ) {
        // 同 LocalDeviceSessionCoordinator：失败原因不止权限一种，把原始信息带上。
        let detail = errorDict.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
        MainActor.assumeIsolated {
            finish(.failed("无法搜索本地网络（\(detail)）。若为权限问题，请在「设置 › 隐私与安全性 › 本地网络」中允许后重试。"))
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated {
            inspect(sender)
        }
    }

    nonisolated func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        MainActor.assumeIsolated {
            inspect(sender)
        }
    }
}
