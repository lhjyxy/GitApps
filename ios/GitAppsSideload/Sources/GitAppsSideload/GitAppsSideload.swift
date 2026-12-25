// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 侧载原生封装：证书/配对文件导入存储（真）、Apple ID 登录/重签/
// 安装/续签状态机接口（上游未接通时结构化报错，绝不假成功）。
// 密码与证书私钥只在原生层内存与钥匙串流转，不进 Dart、不落明文。
import Foundation
import Security

public enum SideloadErrorCode: String {
    case notIntegrated = "not_integrated"       // 上游未接通
    case invalidArgument = "invalid_argument"
    case fileNotFound = "file_not_found"
    case keychainFailure = "keychain_failure"
    case certificateInvalid = "certificate_invalid"
    case pairingMissing = "pairing_missing"
    case appleIdRequired = "apple_id_required"
    case unsupportedOS = "unsupported_os"
    case cancelled = "cancelled"
}

public struct SideloadFailure: Error {
    public let code: SideloadErrorCode
    public let message: String
    public init(_ code: SideloadErrorCode, _ message: String) {
        self.code = code
        self.message = message
    }
    public var dictionary: [String: Any] {
        ["ok": false, "code": code.rawValue, "error": message]
    }
}

public enum SideloadState: String {
    case idle, importingCertificate, importingPairing
    case signingIn, awaitingTwoFactor, registeringDevice
    case resigning, installing, renewing, done, failed
}

public struct SideloadEvent {
    public let state: SideloadState
    public let progress: Double // 0...1，-1 不确定
    public let message: String
    public var dictionary: [String: Any] {
        ["state": state.rawValue, "progress": progress, "message": message]
    }
}

/// 钥匙串小封装（本包内自用；主应用 platform 通道另有通用版）。
enum KeychainStore {
    static let service = "com.lhjyxy99.gitapps.sideload"

    static func save(key: String, data: Data) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func load(key: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    static func delete(key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

public final class GitAppsSideloadEngine {
    public static let shared = GitAppsSideloadEngine()
    public var onEvent: ((SideloadEvent) -> Void)?
    public private(set) var state: SideloadState = .idle
    private init() {}

    private func emit(_ state: SideloadState, _ progress: Double, _ message: String) {
        self.state = state
        onEvent?(SideloadEvent(state: state, progress: progress, message: message))
    }

    private var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("GitAppsSideload", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.complete])
        return dir
    }

    // MARK: - 证书导入存储（真实现：文件进沙盒受保护目录，密码进钥匙串）

    /// 导入 .p12 + .mobileprovision。只做存在性/可读性/粗格式校验，
    /// 真解析（到期/团队/UDID）等 ZsignSwift/SideSign 接通后补，
    /// 校验不过明确报错，不冒充导入成功。
    public func importCertificate(p12Path: String, provisionPath: String,
                                  password: String) throws -> [String: Any] {
        emit(.importingCertificate, -1, "正在导入证书")
        let fm = FileManager.default
        guard fm.fileExists(atPath: p12Path), fm.fileExists(atPath: provisionPath) else {
            emit(.failed, 0, "证书文件不存在")
            throw SideloadFailure(.fileNotFound, "证书或描述文件不存在")
        }
        guard let p12 = try? Data(contentsOf: URL(fileURLWithPath: p12Path)), p12.count > 100,
              let prov = try? Data(contentsOf: URL(fileURLWithPath: provisionPath)), prov.count > 100
        else {
            emit(.failed, 0, "证书文件不可读")
            throw SideloadFailure(.certificateInvalid, "证书文件不可读或过小")
        }
        // .mobileprovision 是 CMS 签名 plist，粗查关键标记防导错文件。
        let provText = String(decoding: prov, as: UTF8.self)
        guard provText.contains("ProvisionedDevices") || provText.contains("ProvisionsAllDevices")
                || provText.contains("ExpirationDate") else {
            emit(.failed, 0, "描述文件格式不正确")
            throw SideloadFailure(.certificateInvalid, "描述文件格式不正确")
        }
        let p12Dest = supportDir.appendingPathComponent("cert.p12")
        let provDest = supportDir.appendingPathComponent("cert.mobileprovision")
        do {
            try p12.write(to: p12Dest, options: [.atomic, .completeFileProtection])
            try prov.write(to: provDest, options: [.atomic, .completeFileProtection])
        } catch {
            emit(.failed, 0, "证书保存失败")
            throw SideloadFailure(.keychainFailure, "证书保存失败：\(error.localizedDescription)")
        }
        guard KeychainStore.save(key: "cert.password", data: Data(password.utf8)) else {
            emit(.failed, 0, "证书密码保存失败")
            throw SideloadFailure(.keychainFailure, "证书密码未能存入钥匙串")
        }
        emit(.done, 1, "证书已导入")
        return ["ok": true, "p12Path": p12Dest.path, "provisionPath": provDest.path,
                "parsed": false, "note": "证书真解析待签名层接通后提供"]
    }

    public func hasCertificate() -> Bool {
        FileManager.default.fileExists(atPath: supportDir.appendingPathComponent("cert.p12").path)
            && KeychainStore.load(key: "cert.password") != nil
    }

    public func deleteCertificate() -> Bool {
        try? FileManager.default.removeItem(at: supportDir.appendingPathComponent("cert.p12"))
        try? FileManager.default.removeItem(at: supportDir.appendingPathComponent("cert.mobileprovision"))
        return KeychainStore.delete(key: "cert.password")
    }

    // MARK: - 配对文件导入存储（真实现）

    public func importPairingFile(path: String) throws -> [String: Any] {
        emit(.importingPairing, -1, "正在导入配对文件")
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count > 50 else {
            emit(.failed, 0, "配对文件不存在或不可读")
            throw SideloadFailure(.fileNotFound, "配对文件不存在或不可读")
        }
        // 配对文件通常为 plist（含 HostID/SystemBUID 等键），粗校验防导错。
        let text = String(decoding: data, as: UTF8.self)
        let looksLikePairing = text.contains("HostID") || text.contains("SystemBUID")
            || text.contains("pairing") || (try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil)) != nil
        guard looksLikePairing else {
            emit(.failed, 0, "配对文件格式不正确")
            throw SideloadFailure(.certificateInvalid, "配对文件格式不正确")
        }
        let dest = supportDir.appendingPathComponent("pairing.plist")
        do {
            try data.write(to: dest, options: [.atomic, .completeFileProtection])
        } catch {
            emit(.failed, 0, "配对文件保存失败")
            throw SideloadFailure(.keychainFailure, "配对文件保存失败：\(error.localizedDescription)")
        }
        emit(.done, 1, "配对文件已导入")
        return ["ok": true, "pairingPath": dest.path]
    }

    public func hasPairingFile() -> Bool {
        FileManager.default.fileExists(atPath: supportDir.appendingPathComponent("pairing.plist").path)
    }

    public func deletePairingFile() -> Bool {
        (try? FileManager.default.removeItem(
            at: supportDir.appendingPathComponent("pairing.plist"))) != nil
    }

    // MARK: - 状态查询（真）

    public func status() -> [String: Any] {
        [
            "state": state.rawValue,
            "hasCertificate": hasCertificate(),
            "hasPairingFile": hasPairingFile(),
            "hasAppleIdSession": KeychainStore.load(key: "appleid.session") != nil,
            // 上游接通状态如实上报，Dart 侧据此隐藏/降级，不假装可用。
            "sideSignIntegrated": false,
            "minimuxerIntegrated": false,
            "zsignIntegrated": false,
        ]
    }

    // MARK: - 未接通操作（结构化报错，账本式卡点）

    private func notIntegrated(_ what: String, _ blocker: String) -> SideloadFailure {
        emit(.failed, 0, "\(what)尚未接通")
        return SideloadFailure(.notIntegrated, "\(what)尚未接通：\(blocker)")
    }

    /// Apple ID 登录。卡点：SideSign 未引入（见 Package.swift 账本），
    /// 且 anisette 双来源（远程/机内）策略待 Dart 设置侧定版对齐。
    /// 密码参数只在本函数内存短暂停留，未接通直接拒绝、不保存。
    public func signInAppleId(email: String, password: String,
                              anisetteSource: String,
                              loopbackBranch: String = "auto") throws -> [String: Any] {
        guard !email.isEmpty, !password.isEmpty else {
            throw SideloadFailure(.invalidArgument, "Apple ID 或密码为空")
        }
        throw notIntegrated("Apple ID 登录",
            "SideSign+anisette 未引入工程（依赖未锁版/最低系统未核；已选 anisette=\(anisetteSource)、回环=\(loopbackBranch)），密码未保存")
    }

    public func submitTwoFactor(code: String) throws -> [String: Any] {
        guard !code.isEmpty else {
            throw SideloadFailure(.invalidArgument, "验证码为空")
        }
        throw notIntegrated("双重认证", "Apple ID 登录未接通")
    }

    public func signOutAppleId() -> Bool {
        KeychainStore.delete(key: "appleid.session")
    }

    /// 方式1 应用内安装：SideSign 重签 + minimuxer 配对直装。
    public func installInApp(ipaPath: String, bundleId: String?,
                             anisetteSource: String = "auto",
                             loopbackBranch: String = "auto") throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: ipaPath) else {
            throw SideloadFailure(.fileNotFound, "IPA 文件不存在")
        }
        guard hasPairingFile() else {
            throw SideloadFailure(.pairingMissing, "尚未导入配对文件，请先用电脑配对一次")
        }
        throw notIntegrated("应用内安装",
            "SideSign/minimuxer 未引入工程（见 Package.swift 账本；已选 anisette=\(anisetteSource)、回环=\(loopbackBranch)），文件已保留可改走分享/跳转")
    }

    /// 方式2 证书安装：ZsignSwift 重签 + 本地 OTA/配对直装（iOS 16+）。
    public func installWithCertificate(ipaPath: String, ppqPrefix: Bool) throws -> [String: Any] {
        if #available(iOS 16.0, *) {} else {
            throw SideloadFailure(.unsupportedOS, "证书安装需要 iOS 16 或更高版本")
        }
        guard FileManager.default.fileExists(atPath: ipaPath) else {
            throw SideloadFailure(.fileNotFound, "IPA 文件不存在")
        }
        guard hasCertificate() else {
            throw SideloadFailure(.certificateInvalid, "尚未导入证书")
        }
        throw notIntegrated("证书安装",
            "ZsignSwift 未引入工程（Feather 子模块仅二手核实），文件已保留可改走分享/跳转")
    }

    /// 续签：同方式同 bundle ID 覆盖保数据，前置条件同安装。
    public func renew(bundleId: String, method: String,
                      anisetteSource: String = "auto",
                      loopbackBranch: String = "auto") throws -> [String: Any] {
        guard !bundleId.isEmpty else {
            throw SideloadFailure(.invalidArgument, "bundleId 为空")
        }
        throw notIntegrated("续签",
            "签名/安装层未接通（见 Package.swift 账本；已选 anisette=\(anisetteSource)、回环=\(loopbackBranch)）")
    }

    public func cancel() {
        emit(.idle, 0, "已取消")
    }
}
