import Foundation
import PrimuseKit

/// 洛雪音源在「我的音乐源」里是一个固定身份的条目：脚本在设置页导入，
/// 载体这条源只提供 id，让播放链路能按 `sourceID` 找到连接器和解析器。
/// 仓库不分发脚本，所以这条源默认没有任何播放能力，直到用户导入并启用脚本。
@MainActor
enum LXMusicSourceProvisioner {
    /// 固定 id：脚本目录、虚拟路径、播放缓存都按它对齐，跨设备也用同一个值。
    static let sourceID = "lxmusic-scripts"

    static let sourceNameKey = "lx.source.defaultName"

    @discardableResult
    static func ensure(in store: SourcesStore) -> MusicSource {
        if let existing = store.allSources.first(where: { $0.id == sourceID && !$0.isDeleted }) {
            return existing
        }
        let source = MusicSource(
            id: sourceID,
            name: String(localized: "lx.source.defaultName"),
            type: .lxMusic,
            autoConnect: false,
            isEnabled: true,
            extraConfig: nil
        )
        store.add(source)
        return source
    }
}

extension LXMusicSourceProvisioner {
    /// 启动时只在确实导入过脚本的情况下补建这条源：没装脚本的用户不该在
    /// 「我的音乐源」里看到一条空条目。
    static func ensureIfScriptsExist(in store: SourcesStore) {
        Task { @MainActor in
            let scripts = await LXScriptStore.shared.loadAll()
            guard !scripts.isEmpty else { return }
            ensure(in: store)
        }
    }
}
