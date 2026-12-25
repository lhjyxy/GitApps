// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 侧载原生封装（预览版2 接通上游）：
// ①应用内安装 SideSign 登录/2FA/anisette/注册/证书/描述文件/重签
//   + Minimuxer(em_proxy 回环) 配对安装/续签
// ②证书安装 SideSign AppBundleSigner(p12+描述文件) 重签 + 配对直装
// 密码与证书私钥只在原生层内存与钥匙串流转，不进 Dart、不落明文。
// 未真机验证：全链（配对→登录→重签→安装→续签）待 lhj 真机验收。
import Foundation
import Security
import SideSign
import Minimuxer
import Zsign

public enum SideloadErrorCode: String {
    case notIntegrated = "not_integrated"
    case invalidArgument = "invalid_argument"
    case fileNotFound = "file_not_found"
    case keychainFailure = "keychain_failure"
    case certificateInvalid = "certificate_invalid"
    case pairingMissing = "pairing_missing"
    case appleIdRequired = "apple_id_required"
    case twoFactorRequired = "two_factor_required"
    case unsupportedOS = "unsupported_os"
    case cancelled = "cancelled"
    case upstream = "upstream_error"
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
    public let progress: Double
    public let message: String
    public var dictionary: [String: Any] {
        ["state": state.rawValue, "progress": progress, "message": message]
    }
}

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
        add[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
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
        guard SecItemCopyMatching(query as CFDictionary, &item)
                == errSecSuccess else { return nil }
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

/// 双重认证桥：Dart 是两次调用（signIn 返回 two_factor_required，
/// 再 submitTwoFactor），SideSign 是回调挂起。用 continuation 对接：
/// 登录任务在 verificationHandler 里挂起等验证码，signIn 先返回
/// 需要验证码，submitTwoFactor 恢复任务并等其完成。
final class TwoFactorBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var codeContinuation:
        CheckedContinuation<TwoFactorResponse, Error>?
    private var notifyContinuation:
        CheckedContinuation<Bool, Never>?
    private var codeRequested = false
    private var finishedWithoutCode = false
    private(set) var task: Task<AuthSession, Error>?

    func setTask(_ task: Task<AuthSession, Error>) {
        lock.withLock { self.task = task }
    }

    /// SideSign verificationHandler 调用：挂起并通知 signIn 返回。
    func requestCode() async throws -> TwoFactorResponse {
        try await withCheckedThrowingContinuation { cont in
            lock.withLock {
                codeContinuation = cont
                codeRequested = true
                notifyContinuation?.resume(returning: true)
                notifyContinuation = nil
            }
        }
    }

    /// signIn 等待：true=需要验证码，false=任务已结束。
    func waitForCodeRequestOrFinish() async -> Bool {
        await withCheckedContinuation { cont in
            lock.withLock {
                // 通知丢失竞态修复：requestCode/finish 可能先于
                // wait 到达，靠状态标志回放，不挂死。
                if codeRequested {
                    cont.resume(returning: true)
                } else if finishedWithoutCode {
                    cont.resume(returning: false)
                } else {
                    notifyContinuation = cont
                }
            }
        }
    }

    func finishWithoutCode() {
        lock.withLock {
            finishedWithoutCode = true
            notifyContinuation?.resume(returning: false)
            notifyContinuation = nil
        }
    }

    func submit(code: String) -> Bool {
        lock.withLock {
            guard let cont = codeContinuation else { return false }
            codeContinuation = nil
            cont.resume(returning: .verificationCode(code))
            return true
        }
    }

    func cancel() {
        lock.withLock {
            codeContinuation?.resume(
                returning: .cancel)
            codeContinuation = nil
            finishedWithoutCode = true
            notifyContinuation?.resume(returning: false)
            notifyContinuation = nil
            task?.cancel()
            task = nil
        }
    }
}

public final class GitAppsSideloadEngine: @unchecked Sendable {
    public static let shared = GitAppsSideloadEngine()
    public var onEvent: ((SideloadEvent) -> Void)?
    public private(set) var state: SideloadState = .idle
    private var loginBridge: TwoFactorBridge?
    private var minimuxerStarted = false
    private init() {}

    private func emit(_ state: SideloadState, _ progress: Double,
                      _ message: String) {
        self.state = state
        onEvent?(SideloadEvent(state: state, progress: progress,
                               message: message))
    }

    private var supportDir: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(
            "GitAppsSideload", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        return dir
    }

    private func fail(_ code: SideloadErrorCode,
                      _ message: String) -> SideloadFailure {
        emit(.failed, 0, message)
        return SideloadFailure(code, message)
    }

    /// 先查大小再整读入：证书/配对/描述文件上限 16MB，
    /// 超限明确报错不整读撑爆内存（闪退源）。
    private func readCapped(_ path: String, maxBytes: Int = 16 * 1024 * 1024)
        -> Data? {
        let url = URL(fileURLWithPath: path)
        guard let size = (try? FileManager.default
            .attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue,
              size > 0, size <= maxBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    private func wrap(_ error: Error, _ what: String) -> SideloadFailure {
        if let failure = error as? SideloadFailure { return failure }
        return fail(.upstream, "\(what)失败：\(error.localizedDescription)")
    }

    // MARK: - 证书导入存储（真解析：KeyStore + ProvisioningProfile）

    public func importCertificate(p12Path: String, provisionPath: String,
                                  password: String) throws -> [String: Any] {
        emit(.importingCertificate, -1, "正在导入证书")
        guard let p12 = readCapped(p12Path),
              let prov = readCapped(provisionPath)
        else {
            throw fail(.fileNotFound, "证书或描述文件不存在或过大（上限 16MB）")
        }
        let keyStore: KeyStore
        do {
            keyStore = try KeyStore(p12Data: p12,
                                    password: password.isEmpty
                                        ? nil : password)
        } catch {
            throw fail(.certificateInvalid,
                       "证书解析失败（密码可能不正确）：\(error.localizedDescription)")
        }
        let profile: ProvisioningProfile
        do {
            profile = try ProvisioningProfile(data: prov)
        } catch {
            throw fail(.certificateInvalid,
                       "描述文件解析失败：\(error.localizedDescription)")
        }
        if profile.expirationDate < Date() {
            throw fail(.certificateInvalid, "描述文件已过期")
        }
        let p12Dest = supportDir.appendingPathComponent("cert.p12")
        let provDest = supportDir.appendingPathComponent(
            "cert.mobileprovision")
        do {
            try p12.write(to: p12Dest,
                          options: [.atomic, .completeFileProtection])
            try prov.write(to: provDest,
                           options: [.atomic, .completeFileProtection])
        } catch {
            throw fail(.keychainFailure,
                       "证书保存失败：\(error.localizedDescription)")
        }
        guard KeychainStore.save(key: "cert.password",
                                 data: Data(password.utf8)) else {
            throw fail(.keychainFailure, "证书密码未能存入钥匙串")
        }
        emit(.done, 1, "证书已导入")
        return [
            "ok": true, "p12Path": p12Dest.path,
            "provisionPath": provDest.path, "parsed": true,
            "bundleIdentifier": profile.bundleIdentifier,
            "teamIdentifier": profile.teamIdentifier,
            "expiryMs": Int(profile.expirationDate
                .timeIntervalSince1970 * 1000),
            "certificateName": keyStore.certificate.name,
        ]
    }

    public func hasCertificate() -> Bool {
        FileManager.default.fileExists(
            atPath: supportDir.appendingPathComponent("cert.p12").path)
            && KeychainStore.load(key: "cert.password") != nil
    }

    public func deleteCertificate() -> Bool {
        try? FileManager.default.removeItem(
            at: supportDir.appendingPathComponent("cert.p12"))
        try? FileManager.default.removeItem(
            at: supportDir.appendingPathComponent("cert.mobileprovision"))
        return KeychainStore.delete(key: "cert.password")
    }

    // MARK: - 配对文件导入存储

    public func importPairingFile(path: String) throws -> [String: Any] {
        emit(.importingPairing, -1, "正在导入配对文件")
        guard let data = readCapped(path), data.count > 50 else {
            throw fail(.fileNotFound, "配对文件不存在、不可读或过大（上限 16MB）")
        }
        let text = String(decoding: data, as: UTF8.self)
        let looksLikePairing = text.contains("HostID")
            || text.contains("SystemBUID") || text.contains("pairing")
            || (try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil)) != nil
        guard looksLikePairing else {
            throw fail(.certificateInvalid, "配对文件格式不正确")
        }
        let dest = supportDir.appendingPathComponent("pairing.plist")
        do {
            try data.write(to: dest,
                           options: [.atomic, .completeFileProtection])
        } catch {
            throw fail(.keychainFailure,
                       "配对文件保存失败：\(error.localizedDescription)")
        }
        minimuxerStarted = false
        emit(.done, 1, "配对文件已导入")
        return ["ok": true, "pairingPath": dest.path]
    }

    public func hasPairingFile() -> Bool {
        FileManager.default.fileExists(
            atPath: supportDir.appendingPathComponent("pairing.plist").path)
    }

    public func deletePairingFile() -> Bool {
        minimuxerStarted = false
        return (try? FileManager.default.removeItem(
            at: supportDir.appendingPathComponent("pairing.plist"))) != nil
    }

    // MARK: - 状态查询

    public func status() -> [String: Any] {
        [
            "state": state.rawValue,
            "hasCertificate": hasCertificate(),
            "hasPairingFile": hasPairingFile(),
            "hasAppleIdSession":
                KeychainStore.load(key: "appleid.session") != nil,
            "sideSignIntegrated": true,
            "minimuxerIntegrated": true,
            "zsignIntegrated": true,
        ]
    }

    // MARK: - anisette（远程多服务器轮换 / 机内 ODA）

    /// 远程服务器：SideStore 现行默认 new.ani.sidestore.io，
    /// 备选 ani.sidestore.io、mac-ani.jkcoxson.com（官方服务器列表）。
    private static let anisetteServers = [
        "https://new.ani.sidestore.io",
        "https://ani.sidestore.io",
        "https://mac-ani.jkcoxson.com",
    ]

    private func fetchAnisette(source: String) async throws -> AnisetteData {
        let identifier = anisetteIdentifier()
        if source == "local" {
            // 机内 ODA：需 ADI 库已就绪（远程 ODA 包下载缓存）。
            let manager = AnisetteDataManager.shared
            if manager.isReady() {
                let (data, _) = try await manager.fetchAnisetteData(
                    mode: .localODA(libsDir: manager.libsDir),
                    identifier: identifier)
                return data
            }
            // 本机库未就绪时明确报错，不静默切远程冒充本机。
            throw fail(.upstream,
                       "机内 Anisette 组件未就绪，请在设置改用自动或远程服务器")
        }
        let servers = Self.anisetteServers.compactMap(URL.init(string:))
        let manager = AnisetteDataManager.shared
        do {
            let (data, _) = try await manager
                .fetchAnisetteDataWithFailover(
                    servers: servers, identifier: identifier)
            return data
        } catch {
            throw wrap(error, "获取 Anisette 数据")
        }
    }

    private func anisetteIdentifier() -> UUID {
        if let data = KeychainStore.load(key: "anisette.identifier"),
           let uuid = UUID(uuidString: String(decoding: data, as: UTF8.self)) {
            return uuid
        }
        let uuid = UUID()
        _ = KeychainStore.save(key: "anisette.identifier",
                               data: Data(uuid.uuidString.utf8))
        return uuid
    }

    // MARK: - Apple ID 登录 / 双重认证

    public func signInAppleId(email: String, password: String,
                              anisetteSource: String,
                              loopbackBranch: String = "auto")
        async throws -> [String: Any] {
        guard !email.isEmpty, !password.isEmpty else {
            throw fail(.invalidArgument, "Apple ID 或密码为空")
        }
        emit(.signingIn, -1, "正在登录 Apple ID")
        let bridge = TwoFactorBridge()
        loginBridge = bridge
        let anisette = try await fetchAnisette(source: anisetteSource)
        let task = Task<AuthSession, Error> {
            try await DeveloperPortal.shared.authenticate(
                appleID: email, password: password,
                anisetteData: anisette, xcodeVersion: "26.0",
                verificationHandler: { _ in
                    try await bridge.requestCode()
                })
        }
        bridge.setTask(task)
        // 任务结束时通知 signIn（若未触发 2FA）。
        Task { _ = try? await task.value; bridge.finishWithoutCode() }
        let needsCode = await bridge.waitForCodeRequestOrFinish()
        if needsCode {
            emit(.awaitingTwoFactor, -1, "需要双重认证验证码")
            return ["ok": false, "code": SideloadErrorCode
                        .twoFactorRequired.rawValue,
                    "error": "需要双重认证验证码"]
        }
        return try await finishLogin(task: task)
    }

    public func submitTwoFactor(code: String)
        async throws -> [String: Any] {
        guard !code.isEmpty else {
            throw fail(.invalidArgument, "验证码为空")
        }
        guard let bridge = loginBridge, let task = bridge.task,
              bridge.submit(code: code) else {
            throw fail(.invalidArgument, "当前没有等待验证码的登录")
        }
        emit(.signingIn, -1, "正在验证")
        return try await finishLogin(task: task)
    }

    private func finishLogin(task: Task<AuthSession, Error>)
        async throws -> [String: Any] {
        do {
            let auth = try await task.value
            loginBridge = nil
            let data = try JSONEncoder().encode(auth)
            guard KeychainStore.save(key: "appleid.session", data: data)
            else {
                throw fail(.keychainFailure, "登录会话未能存入钥匙串")
            }
            emit(.done, 1, "Apple ID 登录成功")
            return ["ok": true, "appleId": auth.account.appleID,
                    "accountName": auth.account.name]
        } catch let failure as SideloadFailure {
            throw failure
        } catch {
            loginBridge = nil
            throw wrap(error, "Apple ID 登录")
        }
    }

    public func signOutAppleId() -> Bool {
        loginBridge?.cancel()
        loginBridge = nil
        _ = KeychainStore.delete(key: "appleid.keystore.p12")
        _ = KeychainStore.delete(key: "appleid.team")
        return KeychainStore.delete(key: "appleid.session")
    }

    private func loadSession() throws -> AuthSession {
        guard let data = KeychainStore.load(key: "appleid.session"),
              let auth = try? JSONDecoder().decode(
                AuthSession.self, from: data) else {
            throw fail(.appleIdRequired, "尚未登录 Apple ID")
        }
        return auth
    }

    // MARK: - Minimuxer 配对安装通道

    /// 启动回环（em_proxy）+ minimuxer，返回设备 UDID。
    /// loopbackBranch 只影响引导文案：回环应答都在本机 em_proxy，
    /// 外部隧道由 WireGuard/LocalDevVPN/代理客户端任一提供。
    private func startMinimuxer() async throws -> String {
        guard hasPairingFile() else {
            throw fail(.pairingMissing,
                       "尚未导入配对文件，请先用电脑配对一次")
        }
        let pairingURL = supportDir.appendingPathComponent("pairing.plist")
        guard let pairing = try? String(contentsOf: pairingURL,
                                        encoding: .utf8) else {
            throw fail(.pairingMissing, "配对文件不可读，请重新导入")
        }
        do {
            if !minimuxerStarted {
                try await Minimuxer.shared.emproxy.start()
                try await Minimuxer.shared.core.start(
                    pairingFile: pairing, mountPath: supportDir.path)
                minimuxerStarted = true
            }
            return try await Minimuxer.shared.core.fetchUDID()
        } catch {
            minimuxerStarted = false
            throw wrap(error,
                       "连接本机安装通道（请确认回环 VPN/代理反射已开启）")
        }
    }

    private func installSignedIPA(at ipaURL: URL,
                                  bundleId: String) async throws {
        emit(.installing, -1, "正在安装")
        // minimuxer sendIpaAfc 只收整包 Data，无法流式分片；
        // 安装前查文件大小与可用内存，超限明确报错不崩。
        let fileSize = (try? FileManager.default
            .attributesOfItem(atPath: ipaURL.path)[.size] as? NSNumber)?
            .int64Value ?? 0
        let physical = Int64(ProcessInfo.processInfo.physicalMemory)
        // 整包入内存 + 传输副本约需 2 倍包大小，留一半物理内存余量。
        if fileSize <= 0 || fileSize * 2 > physical / 2 {
            throw fail(
                .upstream,
                "安装包过大（\(fileSize / 1024 / 1024)MB），超出本机内存可承受范围，请改用分享给其他侧载工具或电脑安装")
        }
        do {
            let data = try Data(contentsOf: ipaURL, options: [.mappedIfSafe])
            try await Minimuxer.shared.core.sendIpaAfc(
                bundleId: bundleId, ipaBytes: data)
            try await Minimuxer.shared.core.installIpa(bundleId: bundleId)
        } catch {
            throw wrap(error, "安装")
        }
    }

    /// 保存原始 IPA 供续签（同 bundle ID 重签覆盖保数据）。
    private func stashForRenewal(ipaPath: String, bundleId: String) {
        let dir = supportDir.appendingPathComponent(
            "renew", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        let dest = dir.appendingPathComponent("\(bundleId).ipa")
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(
            at: URL(fileURLWithPath: ipaPath), to: dest)
    }

    private func renewalIPA(bundleId: String) -> String? {
        let path = supportDir.appendingPathComponent(
            "renew/\(bundleId).ipa").path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// 解包 IPA 到临时目录，返回 .app URL 与工作目录。
    private func unpack(_ ipaPath: String) throws -> (app: URL, work: URL) {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "gitapps-sign-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: work, withIntermediateDirectories: true)
        do {
            let app = try FileManager.default.unzipAppBundle(
                at: URL(fileURLWithPath: ipaPath), to: work)
            return (app, work)
        } catch {
            throw wrap(error, "解包 IPA")
        }
    }

    /// 改主程序与扩展 bundle ID（old 前缀换 new 前缀），返回是否改动。
    @discardableResult
    private func rewriteBundleIDs(appURL: URL, from old: String,
                                  to new: String) -> Bool {
        guard old != new else { return false }
        var changed = false
        func patch(_ bundleURL: URL) {
            let plistURL = bundleURL.appendingPathComponent("Info.plist")
            guard let data = try? Data(contentsOf: plistURL),
                  var plist = (try? PropertyListSerialization
                    .propertyList(from: data, options: [], format: nil))
                    as? [String: Any],
                  let current = plist["CFBundleIdentifier"] as? String,
                  current == old || current.hasPrefix(old + ".")
            else { return }
            plist["CFBundleIdentifier"] =
                new + current.dropFirst(old.count)
            if let out = try? PropertyListSerialization.data(
                fromPropertyList: plist, format: .xml, options: 0) {
                try? out.write(to: plistURL)
                changed = true
            }
        }
        patch(appURL)
        let plugins = appURL.appendingPathComponent("PlugIns")
        if let items = try? FileManager.default.contentsOfDirectory(
            at: plugins, includingPropertiesForKeys: nil) {
            items.forEach(patch)
        }
        return changed
    }

    private func bundleID(of appURL: URL) -> String? {
        let plistURL = appURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = (try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil))
                as? [String: Any] else { return nil }
        return plist["CFBundleIdentifier"] as? String
    }

    private func extensionBundleIDs(appURL: URL) -> [String] {
        let plugins = appURL.appendingPathComponent("PlugIns")
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: plugins, includingPropertiesForKeys: nil) else { return [] }
        return items.compactMap { bundleID(of: $0) }
    }

    // MARK: - 方式1 应用内安装 / 续签

    public func installInApp(ipaPath: String, bundleId: String?,
                             anisetteSource: String = "auto",
                             loopbackBranch: String = "auto")
        async throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: ipaPath) else {
            throw fail(.fileNotFound, "IPA 文件不存在")
        }
        var auth = try loadSession()
        // 刷新 anisette 后再走门户接口（旧数据会过期）。
        auth = AuthSession(
            account: auth.account,
            session: Session(
                dsid: auth.session.dsid,
                authToken: auth.session.authToken,
                anisetteData: try await fetchAnisette(
                    source: anisetteSource),
                xcodeVersion: auth.session.xcodeVersion,
                machinePassword: auth.session.machinePassword))
        let udid = try await startMinimuxer()
        let portal = DeveloperPortal.shared
        do {
            emit(.registeringDevice, -1, "正在准备签名")
            let teams = try await portal.fetchTeams(
                for: auth.account, session: auth.session)
            guard let team = teams.first else {
                throw fail(.upstream, "账号下没有开发团队")
            }
            // 设备注册（已注册会报错，忽略该类错误）。
            let devices = try await portal.fetchDevices(
                for: team, session: auth.session)
            if !devices.contains(where: { $0.identifier == udid }) {
                _ = try? await portal.registerDevice(
                    name: "GitApps Device", identifier: udid,
                    type: .iPhone, team: team, session: auth.session)
            }
            let keyStore = try await obtainKeyStore(
                portal: portal, team: team, session: auth.session)
            let (appURL, work) = try unpack(ipaPath)
            defer { try? FileManager.default.removeItem(at: work) }
            guard let originalID = bundleID(of: appURL) else {
                throw fail(.certificateInvalid, "IPA 缺少 bundle ID")
            }
            // 免费账号 bundle ID 须团队内唯一：加团队后缀（同 AltStore）。
            let suffix = team.identifier.lowercased()
            let mainID = originalID.hasSuffix("." + suffix)
                ? originalID : "\(originalID).\(suffix)"
            rewriteBundleIDs(appURL: appURL, from: originalID, to: mainID)
            var ids = [mainID]
            ids.append(contentsOf: extensionBundleIDs(appURL: appURL))
            let existing = try await portal.fetchAppIDs(
                for: team, session: auth.session)
            var profiles: [ProvisioningProfile] = []
            for id in ids {
                let appID: AppID
                if let found = existing.first(
                    where: { $0.bundleIdentifier == id }) {
                    appID = found
                } else {
                    appID = try await portal.addAppID(
                        withName: "GitApps \(id)", bundleIdentifier: id,
                        team: team, session: auth.session)
                }
                profiles.append(try await portal
                    .downloadProvisioningProfile(
                        for: appID, isTeamProfile: true,
                        team: team, session: auth.session))
            }
            emit(.resigning, -1, "正在重签")
            try await AppBundleSigner(team: team, keyStore: keyStore)
                .signApp(at: appURL, provisioningProfiles: profiles)
            let signed = try FileManager.default.zipAppBundle(at: appURL)
            try await installSignedIPA(at: signed, bundleId: mainID)
            stashForRenewal(ipaPath: ipaPath, bundleId: mainID)
            let expiry = profiles.map(\.expirationDate).min()
                ?? Date().addingTimeInterval(7 * 24 * 3600)
            emit(.done, 1, "安装完成")
            return ["ok": true, "bundleId": mainID,
                    "expiryMs": Int(expiry.timeIntervalSince1970 * 1000)]
        } catch let failure as SideloadFailure {
            throw failure
        } catch {
            throw wrap(error, "应用内安装")
        }
    }

    /// 复用钥匙串里的开发证书，没有/过期才新申请；
    /// 证书数超限时撤销最旧一张再申请（免费账号常见）。
    private func obtainKeyStore(portal: DeveloperPortal, team: Team,
                                session: Session) async throws -> KeyStore {
        if let data = KeychainStore.load(key: "appleid.keystore.p12"),
           let stored = try? KeyStore(p12Data: data, password: nil),
           stored.certificate.expiryDate > Date() {
            return stored
        }
        do {
            let created = try await portal.addCertificate(
                machineName: "GitApps", type: .development,
                to: team, session: session)
            if let p12 = try? created.exportP12() {
                _ = KeychainStore.save(key: "appleid.keystore.p12",
                                       data: p12)
            }
            return created
        } catch {
            // 超限兜底：撤销一张现有开发证书后重试一次。
            let certs = try await portal.fetchCertificates(
                for: team, session: session)
            guard let victim = certs.first else { throw error }
            _ = try await portal.revokeCertificate(
                victim, for: team, session: session)
            let created = try await portal.addCertificate(
                machineName: "GitApps", type: .development,
                to: team, session: session)
            if let p12 = try? created.exportP12() {
                _ = KeychainStore.save(key: "appleid.keystore.p12",
                                       data: p12)
            }
            return created
        }
    }

    // MARK: - 方式2 证书安装（SideSign 签名器 + 配对直装）

    public func installWithCertificate(ipaPath: String, ppqPrefix: Bool)
        async throws -> [String: Any] {
        if #available(iOS 16.0, *) {} else {
            throw fail(.unsupportedOS, "证书安装需要 iOS 16 或更高版本")
        }
        guard FileManager.default.fileExists(atPath: ipaPath) else {
            throw fail(.fileNotFound, "IPA 文件不存在")
        }
        guard hasCertificate(),
              let p12 = readCapped(supportDir
                .appendingPathComponent("cert.p12").path),
              let provData = readCapped(supportDir
                .appendingPathComponent("cert.mobileprovision").path),
              let passwordData = KeychainStore.load(key: "cert.password")
        else {
            throw fail(.certificateInvalid, "尚未导入证书")
        }
        let password = String(decoding: passwordData, as: UTF8.self)
        let keyStore: KeyStore
        let profile: ProvisioningProfile
        do {
            keyStore = try KeyStore(
                p12Data: p12, password: password.isEmpty ? nil : password)
            profile = try ProvisioningProfile(data: provData)
        } catch {
            throw fail(.certificateInvalid,
                       "证书解析失败：\(error.localizedDescription)")
        }
        if profile.expirationDate < Date() {
            throw fail(.certificateInvalid, "描述文件已过期，请换新证书")
        }
        _ = try await startMinimuxer()
        let (appURL, work) = try unpack(ipaPath)
        defer { try? FileManager.default.removeItem(at: work) }
        guard let originalID = bundleID(of: appURL) else {
            throw fail(.certificateInvalid, "IPA 缺少 bundle ID")
        }
        var mainID = originalID
        var note = ""
        if ppqPrefix {
            if profile.bundleIdentifier.contains("*") {
                // PPQ 规避：随机前缀换新 bundle ID（数据不保留已在界面提醒）。
                let rand = String(UUID().uuidString.prefix(6))
                    .lowercased()
                mainID = "ga\(rand).\(originalID)"
                rewriteBundleIDs(appURL: appURL,
                                  from: originalID, to: mainID)
            } else {
                note = "描述文件为固定 bundle ID，未加随机前缀"
            }
        }
        emit(.resigning, -1, "正在用证书重签")
        _ = keyStore // 证书真解析已在导入时完成，此处用 Zsign 重签
        // entitlements 从描述文件提取落临时文件供 Zsign 使用。
        var entitlementsPath = ""
        if !profile.entitlements.isEmpty,
           let data = try? PropertyListSerialization.data(
               fromPropertyList: profile.entitlements,
               format: .xml, options: 0) {
            let url = work.appendingPathComponent("entitlements.plist")
            if (try? data.write(to: url)) != nil {
                entitlementsPath = url.path
            }
        }
        let signedOK = await Task.detached(priority: .userInitiated) {
            Zsign.sign(
                appPath: appURL.path,
                provisionPath: self.supportDir
                    .appendingPathComponent("cert.mobileprovision").path,
                p12Path: self.supportDir
                    .appendingPathComponent("cert.p12").path,
                p12Password: password,
                entitlementsPath: entitlementsPath,
                customIdentifier: mainID == originalID ? "" : mainID)
        }.value
        guard signedOK else {
            throw fail(.upstream,
                       "证书重签失败（证书/描述文件与应用可能不匹配）")
        }
        let signed = try FileManager.default.zipAppBundle(at: appURL)
        try await installSignedIPA(at: signed, bundleId: mainID)
        stashForRenewal(ipaPath: ipaPath, bundleId: mainID)
        emit(.done, 1, "安装完成")
        return ["ok": true, "bundleId": mainID, "note": note,
                "expiryMs": Int(profile.expirationDate
                    .timeIntervalSince1970 * 1000)]
    }

    // MARK: - 续签（同方式同 bundle ID 重签覆盖）

    public func renew(bundleId: String, method: String,
                      anisetteSource: String = "auto",
                      loopbackBranch: String = "auto")
        async throws -> [String: Any] {
        guard !bundleId.isEmpty else {
            throw fail(.invalidArgument, "bundleId 为空")
        }
        guard let ipaPath = renewalIPA(bundleId: bundleId) else {
            throw fail(.fileNotFound,
                       "没有保留该应用的安装包，请重新下载安装一次")
        }
        emit(.renewing, -1, "正在续签")
        // 统一 id（inApp/certificate）与旧别名都认，按正确方式分发。
        if method == "certificate" {
            // 证书续签保持原 bundle ID（不再加随机前缀，保数据）。
            return try await installWithCertificate(
                ipaPath: ipaPath, ppqPrefix: false)
        }
        return try await installInApp(
            ipaPath: ipaPath, bundleId: bundleId,
            anisetteSource: anisetteSource,
            loopbackBranch: loopbackBranch)
    }

    public func cancel() {
        loginBridge?.cancel()
        loginBridge = nil
        emit(.idle, 0, "已取消")
    }
}
