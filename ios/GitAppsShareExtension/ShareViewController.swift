// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 分享扩展：接收 GitHub 链接 / .ipa/.tipa 文件，暂存 App Groups
// 后打开主应用处理。App Groups 被侧载重签剥离时暂存会失败，
// 此时如实提示，不假装已接收。
import UIKit
import Social
import UniformTypeIdentifiers

final class ShareViewController: SLComposeServiceViewController {
    private let appGroup = "group.com.lhjyxy99.gitapps"

    override func isContentValid() -> Bool { true }

    override func didSelectPost() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            finish(success: false)
            return
        }
        let providers = items.flatMap { $0.attachments ?? [] }
        handle(providers: providers, index: 0)
    }

    private func handle(providers: [NSItemProvider], index: Int) {
        guard index < providers.count else {
            finish(success: false)
            return
        }
        let provider = providers[index]
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            || provider.hasItemConformingToTypeIdentifier("com.apple.itunes.ipa")
            || provider.hasItemConformingToTypeIdentifier("com.lhjyxy99.gitapps.tipa") {
            let type = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                ? UTType.fileURL.identifier : UTType.data.identifier
            provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, _ in
                guard let self, let url else {
                    self?.handle(providers: providers, index: index + 1)
                    return
                }
                let ok = self.stageFile(url)
                DispatchQueue.main.async { self.finish(success: ok) }
            }
            return
        }
        if provider.canLoadObject(ofClass: NSURL.self) {
            _ = provider.loadObject(ofClass: NSURL.self) { [weak self] object, _ in
                guard let self, let url = object as? URL else {
                    self?.handle(providers: providers, index: index + 1)
                    return
                }
                let ok = self.stageURL(url.absoluteString)
                DispatchQueue.main.async { self.finish(success: ok) }
            }
            return
        }
        if provider.canLoadObject(ofClass: NSString.self) {
            _ = provider.loadObject(ofClass: NSString.self) { [weak self] text, _ in
                guard let self, let nsText = text as? NSString,
                      let url = Self.firstURL(in: nsText as String) else {
                    self?.handle(providers: providers, index: index + 1)
                    return
                }
                let ok = self.stageURL(url)
                DispatchQueue.main.async { self.finish(success: ok) }
            }
            return
        }
        handle(providers: providers, index: index + 1)
    }

    private func stageURL(_ string: String) -> Bool {
        guard let defaults = UserDefaults(suiteName: appGroup) else { return false }
        defaults.set(string, forKey: "gitapps.pendingSharedURL")
        return true
    }

    private func stageFile(_ url: URL) -> Bool {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroup),
              let defaults = UserDefaults(suiteName: appGroup) else { return false }
        let dir = container.appendingPathComponent("SharedIncoming", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
        } catch { return false }
        defaults.set(dest.path, forKey: "gitapps.pendingSharedFile")
        return true
    }

    private func finish(success: Bool) {
        if success {
            openMainApp()
        }
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    private func openMainApp() {
        guard let url = URL(string: "gitapps://shared") else { return }
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: nil)
                return
            }
            responder = current.next
        }
    }

    private static func firstURL(in text: String) -> String? {
        let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector?.firstMatch(in: text, range: range)?.url?.absoluteString
    }

    override func configurationItems() -> [Any]! { [] }
}
