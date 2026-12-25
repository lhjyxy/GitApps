// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// Flutter 宿主 VC：键盘快捷键、iPad 拖放接收、摇一摇反馈。
// 分屏/台前调度靠 UIRequiresFullScreen=false + Flutter 自适应，
// 多场景（多窗口）Flutter 不支持，如实不声明。
import Flutter
import UIKit
import UniformTypeIdentifiers

final class GitAppsFlutterViewController: FlutterViewController {
    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(title: "搜索", action: #selector(onSearch),
                         input: "f", modifierFlags: .command),
            UIKeyCommand(title: "刷新", action: #selector(onRefresh),
                         input: "r", modifierFlags: .command),
            UIKeyCommand(title: "后退", action: #selector(onBack),
                         input: "[", modifierFlags: .command),
            UIKeyCommand(title: "前进", action: #selector(onForward),
                         input: "]", modifierFlags: .command),
        ]
    }

    @objc private func onSearch() {
        GitAppsPlatformChannel.shared.notifyKeyCommand("search")
    }
    @objc private func onRefresh() {
        GitAppsPlatformChannel.shared.notifyKeyCommand("refresh")
    }
    @objc private func onBack() {
        GitAppsPlatformChannel.shared.notifyKeyCommand("back")
    }
    @objc private func onForward() {
        GitAppsPlatformChannel.shared.notifyKeyCommand("forward")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addInteraction(UIDropInteraction(delegate: self))
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            GitAppsPlatformChannel.shared.notifyShake()
        }
        super.motionEnded(motion, with: event)
    }
}

extension GitAppsFlutterViewController: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction,
                         canHandle session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: [
            UTType.url.identifier,
            "com.apple.itunes.ipa",
            "com.lhjyxy99.gitapps.tipa",
            UTType.fileURL.identifier,
        ])
    }

    func dropInteraction(_ interaction: UIDropInteraction,
                         sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction,
                         performDrop session: UIDropSession) {
        for item in session.items {
            let provider = item.itemProvider
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadFileRepresentation(
                    forTypeIdentifier: UTType.fileURL.identifier) { url, _ in
                    guard let url else { return }
                    // loadFileRepresentation 的临时文件回调后即删，先复制。
                    let dest = FileManager.default.temporaryDirectory
                        .appendingPathComponent(url.lastPathComponent)
                    try? FileManager.default.removeItem(at: dest)
                    try? FileManager.default.copyItem(at: url, to: dest)
                    DispatchQueue.main.async {
                        GitAppsPlatformChannel.shared
                            .handleIncomingFile(dest, isInitial: false)
                    }
                }
            } else if provider.canLoadObject(ofClass: NSURL.self) {
                _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                    guard let url = object as? URL else { return }
                    DispatchQueue.main.async {
                        GitAppsPlatformChannel.shared.handleIncoming(
                            urlString: url.absoluteString, isInitial: false)
                    }
                }
            }
        }
    }
}
