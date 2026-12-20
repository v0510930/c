import Foundation
import Security
import UIKit

/// 设备身份：生成与本机绑定、卸载重装也不会变的设备码。
/// 设备码是注册机的输入；App 端只内置密钥，不内置私钥。
///
/// v2 修复（针对"每次安装设备码都会变"）：
/// - 旧版用随机 UUID 当种子，Keychain 条目一旦丢失就重新生成 -> 设备码漂移。
/// - 新版种子优先级：Keychain(带 service 隔离) > 旧版无 service 条目迁移
///   > identifierForVendor(同设备同签名身份稳定) > 随机兜底。
/// - 设备码的派生算法（SHA256 -> Base32 前 15 字节 -> 分组）完全不变，
///   保证注册机签发的激活码继续有效。
enum DeviceIdentity {
    private static let seedKey = "dev.reloc.device.seed.v2"
    private static let legacyUUIDKey = "dev.reloc.device.uuid"

    /// 设备码，形如 RLC-ABCD-EFGH-IJKL-MNOP
    static func code() -> String {
        let seed = stableSeed()
        let digest = SimpleCrypto.sha256(Array(seed.utf8))
        let raw = Base32.encode(Data(digest.prefix(15))) // 15 bytes -> 24 chars
        var parts: [String] = []
        var index = raw.startIndex
        while index < raw.endIndex {
            let end = raw.index(index, offsetBy: 6, limitedBy: raw.endIndex) ?? raw.endIndex
            parts.append(String(raw[index..<end]))
            index = end
        }
        return "RLC-" + parts.joined(separator: "-")
    }

    /// 规范化设备码：去掉所有空白并转大写（与注册机一致）
    static func normalize(_ value: String) -> String {
        value.split(whereSeparator: { $0.isWhitespace }).joined().uppercased()
    }

    /// 稳定种子：决定设备码的输入。按可靠性从高到低取值。
    private static func stableSeed() -> String {
        // 1) 新版 Keychain（带 service 隔离 + 固定 accessible，跨重装/重签保留）
        if let saved = KeychainStore.read(seedKey), !saved.isEmpty {
            return saved
        }
        // 2) 迁移旧版无 service 的 UUID 条目：保住已激活用户原来的设备码
        if let old = KeychainStore.readLegacy(legacyUUIDKey), !old.isEmpty {
            KeychainStore.save(old, key: seedKey)
            return old
        }
        // 3) identifierForVendor：同设备 + 同签名身份稳定，删除重装不会变
        let seed: String
        if let vendor = UIDevice.current.identifierForVendor?.uuidString, !vendor.isEmpty {
            seed = "I" + vendor
        } else {
            // 4) 极端兜底：随机 UUID（仅在系统不提供 IDFV 时使用）
            seed = "R" + UUID().uuidString
        }
        KeychainStore.save(seed, key: seedKey)
        return seed
    }
}

/// RFC 4648 Base32（无填充，大写字母 A-Z2-7）
enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func encode(_ data: Data) -> String {
        var bits = 0
        var value = 0
        var out = ""
        for byte in data {
            value = (value << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 {
            out.append(alphabet[(value << (5 - bits)) & 31])
        }
        return out
    }

    static func decode(_ value: String) -> Data? {
        var bits = 0
        var buffer = 0
        var out = [UInt8]()
        for character in value.uppercased() {
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5) | index
            bits += 5
            if bits >= 8 {
                out.append(UInt8((buffer >> (bits - 8)) & 0xff))
                bits -= 8
            }
        }
        return Data(out)
    }
}

/// Base64url（无填充）解码，用于把激活码还原成 Ed25519 签名
enum Base64URL {
    static func decode(_ value: String) -> Data? {
        var s = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = s.count % 4
        if remainder == 2 { s += "==" }
        else if remainder == 3 { s += "=" }
        else if remainder == 1 { return nil }
        return Data(base64Encoded: s)
    }
}

/// Keychain 封装（v2 修复）：
/// - 所有条目带固定 kSecAttrService 隔离，避免与其他 App 的同名 account 冲突。
/// - 固定 kSecAttrAccessible = AfterFirstUnlock，后台也可读取，且跨重装保留。
/// - 保留 readLegacy 仅用于迁移旧版无 service 的条目。
enum KeychainStore {
    private static let service = "dev.reloc.activation"

    private static func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }

    static func read(_ key: String) -> String? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 读取旧版（无 service）条目，仅用于一次性迁移
    static func readLegacy(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ value: String, key: String) -> Bool {
        let data = Data(value.utf8)
        var add = baseQuery(key)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(
                baseQuery(key) as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
        }
        return status == errSecSuccess
    }

    @discardableResult
    static func remove(_ key: String) -> Bool {
        SecItemDelete(baseQuery(key) as CFDictionary) == errSecSuccess
    }
}
