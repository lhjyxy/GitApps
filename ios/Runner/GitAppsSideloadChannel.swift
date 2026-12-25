// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// MethodChannel com.lhjyxy99.gitapps/sideload
// EventChannel  com.lhjyxy99.gitapps/sideload_events
// 五种安装方式原生侧：①应用内 ②证书 ③巨魔/越狱跳转
// ④容器跳转 ⑤分享/下载。未接通返回 {ok:false,code,error}。
import Flutter
import UIKit
import Foundation
import GitAppsSideload
import UniformTypeIdentifiers

final class GitAppsSideloadChannel: NSObject, FlutterStreamHandler {
    static let shared = GitAppsSideloadChannel()
    private var eventSink: FlutterEventSink?
    private var pickerDelegate: DocumentPickerDelegate?

    private override init() { super.init() }

    func register(messenger: FlutterBinaryMessenger) {
        let method = FlutterMethodChannel(
            name: "com.lhjyxy99.gitapps/sideload", binaryMessenger: messenger)
        method.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result: result)
        }
        let events = FlutterEventChannel(
            name: "com.lhjyxy99.gitapps/sideload_events", binaryMessenger: messenger)
        events.setStreamHandler(self)
        GitAppsSideloadEngine.shared.onEvent = { [weak self] event in
            DispatchQueue.main.async { self?.eventSink?(event.dictionary) }
        }
    }

    func onListen(withArguments arguments: Any?,
                  eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        eventSink = events
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        eventSink = nil
        return nil
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        let engine = GitAppsSideloadEngine.shared
        do {
            switch call.method {
            case "status":
                result(engine.status())
            case "importCertificate":
                importCertificateFlow(args: args, result: result)
            case "deleteCertificate":
                result(["ok": engine.deleteCertificate()])
            case "importPairingFile":
                importPairingFlow(args: args, result: result)
            case "deletePairingFile":
                result(["ok": engine.deletePairingFile()])
            case "signInAppleId":
                runAsync(result) {
                    try await engine.signInAppleId(
                        email: args["email"] as? String ?? "",
                        password: args["password"] as? String ?? "",
                        anisetteSource: args["anisetteSource"] as? String ?? "auto",
                        loopbackBranch: args["loopbackBranch"] as? String ?? "auto")
                }
            case "submitTwoFactor":
                runAsync(result) {
                    try await engine.submitTwoFactor(
                        code: args["code"] as? String ?? "")
                }
            case "signOutAppleId":
                result(["ok": engine.signOutAppleId()])
            case "installInApp":
                runAsync(result) {
                    try await engine.installInApp(
                        ipaPath: args["ipaPath"] as? String ?? "",
                        bundleId: args["bundleId"] as? String,
                        anisetteSource: args["anisetteSource"] as? String ?? "auto",
                        loopbackBranch: args["loopbackBranch"] as? String ?? "auto")
                }
            case "installWithCertificate":
                runAsync(result) {
                    try await engine.installWithCertificate(
                        ipaPath: args["ipaPath"] as? String ?? "",
                        ppqPrefix: args["ppqPrefix"] as? Bool ?? true)
                }
            case "renew":
                runAsync(result) {
                    try await engine.renew(
                        bundleId: args["bundleId"] as? String ?? "",
                        method: args["method"] as? String ?? "inApp",
                        anisetteSource: args["anisetteSource"] as? String ?? "auto",
                        loopbackBranch: args["loopbackBranch"] as? String ?? "auto")
                }
            case "cancel":
                engine.cancel()
                result(["ok": true])
            case "openTrollStore":
                // 方式3：apple-magnifier 同 scheme 无法检测巨魔是否安装，
                // 如实回报系统打开结果，Dart 文案须提前说明。
                openJump(urlString: jumpURL(
                    scheme: "apple-magnifier://install",
                    ipaURL: args["ipaUrl"] as? String ?? ""), result: result)
            case "openSideStore":
                openJump(urlString: jumpURL(scheme: "sidestore://install",
                                            ipaURL: args["ipaUrl"] as? String ?? ""),
                         result: result)
            case "openAltStore":
                let classic = args["classic"] as? Bool ?? false
                openJump(urlString: jumpURL(
                    scheme: classic ? "altstore-classic://install" : "altstore://install",
                    ipaURL: args["ipaUrl"] as? String ?? ""), result: result)
            case "openLiveContainer":
                openJump(urlString: jumpURL(scheme: "livecontainer://install",
                                            ipaURL: args["ipaUrl"] as? String ?? ""),
                         result: result)
            case "openFeather":
                // Feather 路径式协议 feather://install/<IPA地址>（编码兼容待验）。
                let ipa = args["ipaUrl"] as? String ?? ""
                let encoded = ipa.addingPercentEncoding(
                    withAllowedCharacters: .urlPathAllowed) ?? ipa
                openJump(urlString: "feather://install/\(encoded)", result: result)
            case "canOpenTarget":
                let scheme = args["scheme"] as? String ?? ""
                let url = URL(string: scheme.contains("://") ? scheme : "\(scheme)://")
                // 弱检测：只证明有处理器，Dart 文案不得写「已安装」。
                DispatchQueue.main.async {
                    result(["ok": true, "canOpen": url.map {
                        UIApplication.shared.canOpenURL($0) } ?? false])
                }
            default:
                result(FlutterMethodNotImplemented)
            }
        } catch let failure as SideloadFailure {
            result(failure.dictionary)
        } catch {
            result(["ok": false, "code": "unknown",
                    "error": error.localizedDescription])
        }
    }



    /// 异步引擎调用统一回 Dart：成功给字典，失败给结构化错误。
    private func runAsync(_ result: @escaping FlutterResult,
                          _ work: @escaping () async throws -> [String: Any]) {
        Task {
            do {
                let value = try await work()
                DispatchQueue.main.async { result(value) }
            } catch let failure as SideloadFailure {
                DispatchQueue.main.async { result(failure.dictionary) }
            } catch {
                DispatchQueue.main.async {
                    result(["ok": false, "code": "unknown",
                            "error": error.localizedDescription])
                }
            }
        }
    }

    // MARK: - 文件导入（Document Picker；Dart 不传路径时原生选文件）

    private func importCertificateFlow(args: [String: Any],
                                       result: @escaping FlutterResult) {
        let p12Path = args["p12Path"] as? String ?? ""
        let provisionPath = args["provisionPath"] as? String ?? ""
        let password = args["password"] as? String ?? ""
        if !p12Path.isEmpty, !provisionPath.isEmpty, !password.isEmpty {
            finishImportCertificate(p12Path: p12Path,
                                    provisionPath: provisionPath,
                                    password: password, result: result)
            return
        }
        presentPicker(allowsMultiple: true) { [weak self] urls in
            guard let self else { return }
            guard !urls.isEmpty else {
                result(["ok": false, "code": "cancelled",
                        "error": "已取消导入证书"])
                return
            }
            let p12 = urls.first {
                $0.pathExtension.lowercased() == "p12"
            }
            let provision = urls.first {
                $0.pathExtension.lowercased() == "mobileprovision"
            }
            guard let p12, let provision else {
                result(["ok": false, "code": "invalid_argument",
                        "error": "请同时选择一个 .p12 证书和一个 .mobileprovision 描述文件"])
                return
            }
            self.promptCertificatePassword { password in
                guard let password else {
                    result(["ok": false, "code": "cancelled",
                            "error": "已取消导入证书"])
                    return
                }
                self.finishImportCertificate(
                    p12Path: p12.path,
                    provisionPath: provision.path,
                    password: password, result: result)
            }
        }
    }

    private func finishImportCertificate(p12Path: String,
                                         provisionPath: String,
                                         password: String,
                                         result: @escaping FlutterResult) {
        do {
            result(try GitAppsSideloadEngine.shared.importCertificate(
                p12Path: p12Path, provisionPath: provisionPath,
                password: password))
        } catch let failure as SideloadFailure {
            result(failure.dictionary)
        } catch {
            result(["ok": false, "code": "unknown",
                    "error": error.localizedDescription])
        }
    }

    private func importPairingFlow(args: [String: Any],
                                   result: @escaping FlutterResult) {
        let path = args["path"] as? String ?? ""
        if !path.isEmpty {
            finishImportPairing(path: path, result: result)
            return
        }
        presentPicker(allowsMultiple: false) { [weak self] urls in
            guard let self else { return }
            guard let url = urls.first else {
                result(["ok": false, "code": "cancelled",
                        "error": "已取消导入配对文件"])
                return
            }
            self.finishImportPairing(path: url.path, result: result)
        }
    }

    private func finishImportPairing(path: String,
                                     result: @escaping FlutterResult) {
        do {
            result(try GitAppsSideloadEngine.shared.importPairingFile(path: path))
        } catch let failure as SideloadFailure {
            result(failure.dictionary)
        } catch {
            result(["ok": false, "code": "unknown",
                    "error": error.localizedDescription])
        }
    }

    private func presentPicker(allowsMultiple: Bool,
                               completion: @escaping ([URL]) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  let vc = GitAppsPlatformChannel.shared.topViewController()
            else {
                completion([])
                return
            }
            let picker = UIDocumentPickerViewController(
                forOpeningContentTypes: [.data], asCopy: true)
            picker.allowsMultipleSelection = allowsMultiple
            let delegate = DocumentPickerDelegate(completion: completion)
            self.pickerDelegate = delegate
            picker.delegate = delegate
            vc.present(picker, animated: true)
        }
    }

    private func promptCertificatePassword(
        completion: @escaping (String?) -> Void
    ) {
        DispatchQueue.main.async {
            guard let vc = GitAppsPlatformChannel.shared.topViewController()
            else {
                completion(nil)
                return
            }
            let alert = UIAlertController(
                title: "证书密码",
                message: "输入 .p12 证书密码；密码只存入本机钥匙串，不上传。",
                preferredStyle: .alert)
            alert.addTextField { field in
                field.isSecureTextEntry = true
                field.placeholder = "证书密码"
                field.textContentType = .password
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
                completion(nil)
            })
            alert.addAction(UIAlertAction(title: "导入", style: .default) { _ in
                completion(alert.textFields?.first?.text ?? "")
            })
            vc.present(alert, animated: true)
        }
    }

    private func jumpURL(scheme: String, ipaURL: String) -> String {
        // urlQueryAllowed 不编码 & = ? #，嵌套直链带参数会被截断；
        // 整体编码只留非保留字符。
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = ipaURL.addingPercentEncoding(
            withAllowedCharacters: allowed) ?? ipaURL
        return "\(scheme)?url=\(encoded)"
    }

    private func openJump(urlString: String, result: @escaping FlutterResult) {
        guard let url = URL(string: urlString) else {
            result(["ok": false, "code": "invalid_argument", "error": "跳转链接无效"])
            return
        }
        DispatchQueue.main.async {
            UIApplication.shared.open(url, options: [:]) { ok in
                result(ok ? ["ok": true]
                          : ["ok": false, "code": "open_failed",
                             "error": "未能打开目标应用（可能未安装），文件已保留"])
            }
        }
    }
}

// sideload 方法账本（Dart 对接，作者 lhjyxy99）：
// status->{state,hasCertificate,hasPairingFile,hasAppleIdSession,
//          sideSignIntegrated,minimuxerIntegrated,zsignIntegrated}
// importCertificate{} 原生选 .p12+.mobileprovision 并弹密码框；也可传{p12Path,provisionPath,password}
// deleteCertificate/importPairingFile{path}/deletePairingFile
// signInAppleId{email,password,anisetteSource,loopbackBranch} submitTwoFactor{code}
// signOutAppleId installInApp{ipaPath,bundleId?}
// installWithCertificate{ipaPath,ppqPrefix} renew{bundleId,method,anisetteSource,loopbackBranch} cancel
// openTrollStore/openSideStore/openAltStore{classic}/openLiveContainer/
// openFeather {ipaUrl}->{ok,code?,error?}  canOpenTarget{scheme}->{ok,canOpen}
// EventChannel 事件：{state,progress,message}
