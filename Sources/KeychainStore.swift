// KeychainStore.swift — 登录密码的本地存储
//
// 安全模型（为什么从明文文件改成系统钥匙串）：
//   · 旧实现把密码以 0600 权限写在
//     ~/Library/Application Support/NearbyPass/secret.bin。
//     0600 只挡别的用户，挡不住以当前用户身份运行的任何进程，也挡不住
//     Time Machine / 整个用户目录备份 —— 拿到备份的人可以直接读出开机密码。
//   · 现在存进 macOS 登录钥匙串的 generic password 项。钥匙串库由系统加密，
//     项级 ACL 默认只信任创建它的 App；其他 App / 命令行读取会要求用户授权。
//     这里显式使用文件钥匙串（kSecUseDataProtectionKeychain = false），
//     文件钥匙串项不参与 iCloud 同步，也不会被普通文件备份直接读出。
//   · 自动解锁必须在锁屏、无人值守时读取密码，不能依赖每次弹框授权：
//     钥匙串项由本 App 创建，系统默认信任创建者，后续读取不弹框。App 每次启动
//     都会先读一次（AppDelegate 里 registerSecret 那一步），任何一次授权框都
//     发生在用户已登录、屏幕未锁的时候。稳定签名（build.sh 的固定证书）下这条
//     信任跨版本有效；ad-hoc 签名每次重编后，第一次启动需点一次「始终允许」。
//   · 迁移：启动时如果发现旧 secret.bin，先写入钥匙串并回读校验，确认一致后
//     才覆写并删除旧文件；任一步失败都保留旧文件，下次启动重试，不会丢密码。
//   · 边界：以当前用户身份执行代码的攻击者仍可诱导本 App（或仿冒同一签名的
//     副本）读出密码 —— 这是「无人值守自动解锁」的固有限制，和存储方式无关。
//     本改动消除的是明文落盘、离线备份泄漏，以及其他 App 直接读取。
import Foundation
import Security

final class KeychainStore {
    static let shared = KeychainStore()

    private let service = "com.lcg.nearbypass"
    private let account = "login-password"
    private let legacyFileName = "secret.bin"

    /// 最近一次钥匙串操作的状态。调用方据此区分「没设密码」和「钥匙串被系统拦住」。
    private(set) var lastStatus: OSStatus = errSecSuccess

    /// 密码项存在但上次读取被钥匙串拒绝（如更新重签后用户误点了「拒绝」或尚未点「始终允许」）
    var isAccessBlocked: Bool {
        lastStatus == errSecAuthFailed
            || lastStatus == errSecUserCanceled
            || lastStatus == errSecInteractionNotAllowed
    }

    /// hasPassword 的结果缓存。设置页每秒刷新一次，不能每秒都去敲钥匙串：
    /// 项还没被信任时会反复弹授权框。启动时的 load() 会把这里填上。
    private var cachedHasPassword: Bool?

    private init() {
        migrateLegacyPlaintextIfNeeded()
    }

    // MARK: - 钥匙串查询

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            // 明确用登录（文件）钥匙串：数据保护钥匙串需要 entitlement，本 App 没有。
            kSecUseDataProtectionKeychain as String: false,
        ]
    }

    // MARK: - 读写

    /// 写入密码。返回是否成功（成功前会回读校验一次）。
    @discardableResult
    func save(_ password: String) -> Bool {
        guard !password.isEmpty else { return false }

        var data = Data(password.utf8)
        defer { KeychainStore.zeroData(&data) }

        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: "NearbyPass 登录密码",
            kSecAttrDescription as String: "自动填授权弹窗与锁屏自动解锁使用",
        ]

        lastStatus = SecItemAdd(baseQuery.merging(attrs) { _, new in new } as CFDictionary, nil)
        if lastStatus == errSecDuplicateItem {
            lastStatus = SecItemUpdate(
                baseQuery as CFDictionary,
                [
                    kSecValueData as String: data,
                    kSecAttrLabel as String: "NearbyPass 登录密码",
                ] as CFDictionary
            )
        }
        guard lastStatus == errSecSuccess else {
            Log.error("保存密码到钥匙串失败：\(statusText(lastStatus))")
            return false
        }

        // 回读校验：确认写入的是完整、可读的同一串，避免 ACL / 编码问题留下坏项。
        guard let readBack = load(), readBack == password else {
            Log.error("密码已写入钥匙串，但回读校验失败：\(statusText(lastStatus))")
            return false
        }
        cachedHasPassword = true
        // 迁移失败后用户又手动保存过密码：这次写入已经校验通过，旧明文可以删了。
        if hasLegacyPlaintextFile { shredLegacyFile() }
        return true
    }

    /// 读取密码；没有、或钥匙串拒绝访问则返回 nil。
    func load() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        lastStatus = SecItemCopyMatching(query as CFDictionary, &item)
        guard lastStatus == errSecSuccess else {
            if lastStatus == errSecItemNotFound {
                cachedHasPassword = false
            } else {
                Log.warn("从钥匙串读取密码失败：\(statusText(lastStatus))")
            }
            return nil
        }
        cachedHasPassword = true
        guard var data = item as? Data, !data.isEmpty else {
            Log.warn("钥匙串里的密码项为空")
            return nil
        }
        defer { KeychainStore.zeroData(&data) }
        return String(data: data, encoding: .utf8)
    }

    func hasPassword() -> Bool {
        if let cached = cachedHasPassword { return cached }

        var query = baseQuery
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        lastStatus = SecItemCopyMatching(query as CFDictionary, &item)
        // 读属性被系统拦住时，项通常是存在的（只是本次运行还没被信任）。
        // 不能当成「没设密码」，否则界面会把入口藏起来，自动填密也会直接跳过。
        let exists = lastStatus == errSecSuccess || lastStatus == errSecInteractionNotAllowed
        cachedHasPassword = exists
        return exists
    }

    @discardableResult
    func delete() -> Bool {
        lastStatus = SecItemDelete(baseQuery as CFDictionary)
        let ok = lastStatus == errSecSuccess || lastStatus == errSecItemNotFound
        if ok { cachedHasPassword = false }
        return ok
    }

    // MARK: - 旧明文文件迁移

    private var legacyFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("NearbyPass", isDirectory: true)
            .appendingPathComponent(legacyFileName)
    }

    /// 旧明文文件是否还在（迁移失败时用来提示用户）
    var hasLegacyPlaintextFile: Bool {
        FileManager.default.fileExists(atPath: legacyFileURL.path)
    }

    private func migrateLegacyPlaintextIfNeeded() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyFileURL.path) else { return }

        guard var raw = try? Data(contentsOf: legacyFileURL), !raw.isEmpty else {
            Log.warn("发现旧的密码文件但读不出内容，保留原文件")
            return
        }
        defer { KeychainStore.zeroData(&raw) }

        guard var password = String(data: raw, encoding: .utf8), !password.isEmpty else {
            Log.warn("发现旧的密码文件但读不出内容，保留原文件")
            return
        }
        defer { KeychainStore.zeroString(&password) }

        // 先读钥匙串：已有项就以钥匙串为准；读不到且不是「没有项」说明被拦住，
        // 这时不能再写一次（会重复弹框），保留旧文件下次再试。
        if var existing = load() {
            let same = existing == password
            KeychainStore.zeroString(&existing)
            if same {
                Log.info("旧密码文件与钥匙串一致，删除明文文件")
            } else {
                Log.warn("钥匙串与旧密码文件不一致，以钥匙串为准，删除旧文件")
            }
            shredLegacyFile()
            return
        }
        guard lastStatus == errSecItemNotFound else {
            Log.warn("钥匙串里已有密码项但本次读不到（\(statusText(lastStatus))），保留旧文件")
            return
        }

        guard save(password) else {
            Log.error("明文密码迁移到钥匙串失败，保留原文件，下次启动重试")
            return
        }
        shredLegacyFile()
        Log.info("已将明文密码迁移到系统钥匙串并删除原文件")
    }

    /// 覆写后删除旧文件。APFS 上不保证物理擦除，但至少不再留可直接读取的明文路径。
    private func shredLegacyFile() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyFileURL.path) else { return }
        if let attrs = try? fm.attributesOfItem(atPath: legacyFileURL.path),
           let size = attrs[.size] as? Int, size > 0 {
            var junk = Data(count: size)
            let rc = junk.withUnsafeMutableBytes { buf -> OSStatus in
                guard let base = buf.baseAddress else { return errSecParam }
                return SecRandomCopyBytes(kSecRandomDefault, size, base)
            }
            if rc == errSecSuccess {
                // 原地覆写（不要 .atomic：原子写会新建文件，旧明文块仍留在原 inode）
                try? junk.write(to: legacyFileURL)
            }
        }
        do {
            try fm.removeItem(at: legacyFileURL)
            Log.info("旧明文密码文件已删除")
        } catch {
            Log.warn("旧明文密码文件删除失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 错误信息

    private func statusText(_ status: OSStatus) -> String {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "未知错误"
        return "\(status) \(message)"
    }

    // MARK: - 内存擦除

    static func zeroData(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            memset_s(base, raw.count, 0, raw.count)
        }
    }

    static func zeroString(_ s: inout String) {
        guard !s.isEmpty else { return }
        var chars = Array(s.utf8)
        chars.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            memset_s(base, raw.count, 0, raw.count)
        }
        s = ""
    }
}
