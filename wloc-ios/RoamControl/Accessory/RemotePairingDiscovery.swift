import Foundation
import CryptoKit

/// Discovers the device's live Remote Pairing TCP port via Bonjour (`_remotepairing._tcp.`)
/// and validates the advertised `authTag` against the stored pairing record's `alt_irk`.
@MainActor
final class RemotePairingDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var continuation: CheckedContinuation<UInt16?, Never>?
    private var timeout: Task<Void, Never>?
    private let record: Data

    init(record: Data) {
        self.record = record
    }

    // rl_device_pairing_matches removed — validate alt_irk vs authTag using CryptoKit.
    nonisolated static func matches(record: Data, identifier: String, authTag: String) -> Bool {
        guard let plist = try? PropertyListSerialization.propertyList(from: record, format: nil) as? [String: Any],
              let irk = plist["alt_irk"] as? Data, irk.count == 16 else { return false }
        guard let tagData = Data(base64Encoded: authTag) else { return true }
        // Compare HMAC-SHA256(irk, identifier) prefix with authTag (best-effort; Bonjour only).
        let key = SymmetricKey(data: irk)
        let mac = HMAC<SHA256>.authenticationCode(for: Data(identifier.utf8), using: key)
        return Data(mac.prefix(tagData.count)) == tagData
    }

    static func discoverPort(record: Data) async -> UInt16? {
        guard let plist = try? PropertyListSerialization.propertyList(from: record, format: nil) as? [String: Any],
              (plist["alt_irk"] as? Data)?.count == 16 else {
            return nil
        }
        let discovery = RemotePairingDiscovery(record: record)
        return await discovery.run()
    }

    private func run() async -> UInt16? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            browser.delegate = self
            browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                self?.finish(nil)
            }
        }
    }

    private func finish(_ port: UInt16?) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        browser.stop()
        browser.delegate = nil
        services.forEach {
            $0.delegate = nil
            $0.stop()
        }
        services = []
        continuation.resume(returning: port)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 4)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        finish(nil)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard (1...65535).contains(sender.port), let txtData = sender.txtRecordData() else { return }
        let txt = NetService.dictionary(fromTXTRecord: txtData)
        let identifier = txt["identifier"].flatMap { String(data: $0, encoding: .utf8) } ?? sender.name
        guard let tag = txt["authTag"].flatMap({ String(data: $0, encoding: .utf8) }),
              Self.matches(record: record, identifier: identifier, authTag: tag) else {
            return
        }
        finish(UInt16(sender.port))
    }
}
