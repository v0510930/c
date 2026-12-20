import Foundation
import Combine

/// 设备绑定授权（支持有效期）：
/// - 永久码（旧格式）：Base32(HMAC(secret, 设备码)[:16])，26 字符，永不过期
/// - 限时码（新格式）：RLC2-YYYYMMDD-Base32(HMAC(secret, 设备码 + "|" + 到期日)[:16])
///   到期日被签名覆盖，篡改日期会使签名失效。
/// App 只内置共享密钥与校验逻辑，不签发激活码；不触碰定位 / 配对 / 回环逻辑。
///
/// v2 修复（针对"注册 30 天、5 天就失效"）：
/// - 旧版把授权记录写成 "设备码|到期日"，读取时要求 parts[0] == 当前设备码；
///   设备码一旦漂移，旧记录直接判未激活 -> 表现为"突然失效"。
/// - 新版记录改成 "到期日|签发时设备码"，有效性只看到期日，不再强绑定设备码；
///   签发设备码仅用于提示（设备码变化时明确告知"授权已自动延续"），不参与判定。
/// - 到期日解析固定 en_US_POSIX locale，与桌面/手机注册机保持同一"本地日历日"语义。
final class ActivationManager: ObservableObject {
    @Published private(set) var isActivated: Bool
    @Published private(set) var expiryDate: Date?   // nil = 永久授权
    /// 设备码相对签发时是否发生变化（仅提示，不影响授权有效性）
    @Published private(set) var deviceCodeChanged: Bool

    private static let recordKey = "dev.reloc.activation.v5"
    private static let legacyV4 = "dev.reloc.activation.v4"
    private static let legacyKey = "dev.reloc.activation.v3"

    /// 与注册机 keygen.py / KeygenEngine.swift 中的 SECRET 保持一致（32 字节）
    private static let secret: [UInt8] = [
        242, 69, 248, 169, 96, 183, 99, 119, 100, 52, 230, 200, 163, 206, 157, 183,
        100, 110, 143, 254, 155, 242, 196, 63, 143, 212, 91, 125, 9, 185, 254, 143
    ]

    init() {
        let (active, expiry, changed) = Self.evaluateStored()
        self.isActivated = active
        self.expiryDate = expiry
        self.deviceCodeChanged = changed
    }

    /// 展示给注册机的设备码
    var deviceCode: String { DeviceIdentity.code() }

    /// 供非 UI 入口（如快捷指令）即时检查当前授权状态，不涉及任何定位逻辑。
    static func isCurrentlyActivated() -> Bool {
        evaluateStored().0
    }

    /// 授权状态文案（供界面显示）
    var statusText: String {
        guard isActivated else { return "未激活" }
        let hint = deviceCodeChanged ? " · 设备码已更新，授权自动延续" : ""
        guard let expiry = expiryDate else { return "已激活 · 永久有效" + hint }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return "已激活 · 有效期至 \(f.string(from: expiry))" + hint
    }

    /// 校验并激活。支持永久码与限时码，兼容旧版已激活用户。
    @discardableResult
    func activate(with input: String) -> Bool {
        // 清理粘贴文本中的干扰字符：空格、换行、制表符，以及微信/备忘录常带入的零宽字符。
        // 只保留字母、数字与连字符；这样即使激活码被自动换行成两行也能正常校验。
        let code = input
            .uppercased()
            .filter { ch in
                if ch == "-" || ch.isLetter || ch.isNumber { return true }
                return false
            }

        let device = DeviceIdentity.code()

        if let result = Self.parseTimedCode(code, device: device) {
            Self.saveRecord(issuedDevice: device, expiryDay: result.day)
            isActivated = true
            expiryDate = result.date
            deviceCodeChanged = false
            return true
        }

        if Self.verifyPermanentCode(code, device: device) {
            Self.saveRecord(issuedDevice: device, expiryDay: nil)
            isActivated = true
            expiryDate = nil
            deviceCodeChanged = false
            return true
        }

        return false
    }

    func deactivate() {
        KeychainStore.remove(Self.recordKey)
        KeychainStore.remove(Self.legacyV4)
        KeychainStore.remove(Self.legacyKey)
        UserDefaults.standard.removeObject(forKey: Self.legacyKey)
        isActivated = false
        expiryDate = nil
        deviceCodeChanged = false
    }

    // MARK: - 校验逻辑

    private static func verifyPermanentCode(_ code: String, device: String) -> Bool {
        guard let provided = Base32.decode(code), provided.count == 16 else { return false }
        let mac = SimpleCrypto.hmacsha256(key: secret, message: Array(device.utf8))
        return Array(provided) == Array(mac.prefix(16))
    }

    /// 解析 RLC2-YYYYMMDD-签名，返回到期日（日期已过则视为无效）
    private static func parseTimedCode(_ code: String, device: String) -> (day: Int, date: Date)? {
        let parts = code.split(separator: "-")
        guard parts.count == 3, parts[0] == "RLC2" else { return nil }
        let dayString = String(parts[1])
        guard dayString.count == 8, let day = Int(dayString), Self.isValidDay(day) else { return nil }
        guard let date = Self.date(fromDay: day), date >= Self.todayStart() else { return nil }

        let signature = String(parts[2])
        guard let provided = Base32.decode(signature), provided.count == 16 else { return nil }
        let payload = "\(device)|\(dayString)"
        let mac = SimpleCrypto.hmacsha256(key: secret, message: Array(payload.utf8))
        guard Array(provided) == Array(mac.prefix(16)) else { return nil }
        return (day, date)
    }

    // MARK: - 存储与状态判定

    /// 记录格式（v5）："到期日|签发设备码"。
    /// 有效期判定只看第一段；第二段仅用于设备码变化提示，不参与有效性判定。
    private static func saveRecord(issuedDevice: String, expiryDay: Int?) {
        let expiryToken = expiryDay.map(String.init) ?? "PERMANENT"
        KeychainStore.save("\(expiryToken)|\(issuedDevice)", key: recordKey)
    }

    /// 读取存储记录，判断是否仍有效。
    /// 依次尝试 v5 / v4(Keychain) / v3(UserDefaults)，并迁移旧格式到 v5。
    /// 返回 (是否激活, 到期日, 设备码是否变化)。
    private static func evaluateStored() -> (Bool, Date?, Bool) {
        var expiryToken: String?
        var issuedDevice: String?

        if let stored = KeychainStore.read(recordKey), !stored.isEmpty {
            // v5 新格式：到期日|签发设备码
            let parts = stored.split(separator: "|", omittingEmptySubsequences: false)
            if parts.count == 2 {
                expiryToken = String(parts[0])
                issuedDevice = String(parts[1])
            } else {
                // 容错：只有一段时当作到期日
                expiryToken = stored
            }
        } else if let old = KeychainStore.readLegacy(legacyV4), !old.isEmpty {
            // v4 旧格式：设备码|到期日 -> 迁移到 v5
            let parts = old.split(separator: "|", omittingEmptySubsequences: false)
            if parts.count == 2 {
                issuedDevice = String(parts[0])
                expiryToken = String(parts[1])
                saveRecord(issuedDevice: issuedDevice ?? "", expiryDay: Int(expiryToken ?? ""))
            }
        } else if let old = KeychainStore.read(legacyV4), !old.isEmpty {
            let parts = old.split(separator: "|", omittingEmptySubsequences: false)
            if parts.count == 2 {
                issuedDevice = String(parts[0])
                expiryToken = String(parts[1])
                saveRecord(issuedDevice: issuedDevice ?? "", expiryDay: Int(expiryToken ?? ""))
            }
        } else if let legacy = UserDefaults.standard.string(forKey: legacyKey), !legacy.isEmpty {
            // 旧版永久授权（v3），存的是设备码，迁移为永久记录
            issuedDevice = legacy
            expiryToken = "PERMANENT"
            saveRecord(issuedDevice: legacy, expiryDay: nil)
        }

        guard let token = expiryToken else { return (false, nil, false) }

        let current = DeviceIdentity.code()
        let changed = issuedDevice.map { $0 != current && !$0.isEmpty } ?? false

        if token == "PERMANENT" { return (true, nil, changed) }
        guard let day = Int(token), let expiry = date(fromDay: day) else { return (false, nil, false) }

        if expiry < todayStart() {
            // 已过期，清除记录，回到未激活状态
            KeychainStore.remove(recordKey)
            return (false, expiry, changed)
        }
        return (true, expiry, changed)
    }

    // MARK: - 日期工具

    private static func todayStart() -> Date {
        Calendar.current.startOfDay(for: Date())
    }

    private static func isValidDay(_ day: Int) -> Bool {
        guard let date = date(fromDay: day) else { return false }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return Int(f.string(from: date)) == day
    }

    private static func date(fromDay day: Int) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        f.locale = Locale(identifier: "en_US_POSIX")
        // 不显式设 timeZone：与桌面 keygen.py / 手机 KeygenEngine.swift 的
        // "本地日历日"语义保持一致，避免三端差一天。
        return f.date(from: String(day))
    }
}
