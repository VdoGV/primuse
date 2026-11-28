import Foundation
import Observation
import PrimuseKit

/// 搜索页上的洛雪在线结果。只在用户配置了搜索通道、且至少有一个启用脚本时工作；
/// 结果不进曲库，点开时按虚拟路径即时解析直链。
@MainActor
@Observable
final class LXSongSearchService {
    private(set) var hits: [LXSearchResult] = []
    private(set) var isSearching = false
    private(set) var activeQuery = ""
    private(set) var message: String?
    private(set) var hasCompletedQuery = false

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private let debounce: Duration

    init(debounce: Duration = .milliseconds(450)) {
        self.debounce = debounce
    }
}

extension LXSongSearchService {
    /// 配了搜索地址才可能出结果；没配时这一块完全不出现。
    static var isConfigured: Bool {
        !LXMusicSettings.searchBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func clear() {
        task?.cancel()
        task = nil
        generation &+= 1
        hits = []
        isSearching = false
        activeQuery = ""
        message = nil
        hasCompletedQuery = false
    }

    func search(query: String) {
        task?.cancel()
        generation &+= 1
        let myGeneration = generation

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Self.isConfigured else {
            hits = []
            isSearching = false
            activeQuery = ""
            message = nil
            hasCompletedQuery = false
            return
        }

        activeQuery = trimmed
        isSearching = true
        message = nil
        hasCompletedQuery = false

        let debounce = self.debounce
        task = Task { [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled, let self else { return }
            guard self.generation == myGeneration else { return }
            do {
                let results = try await LXMusicService.shared.search(keyword: trimmed)
                guard !Task.isCancelled, self.generation == myGeneration else { return }
                self.hits = results
                self.isSearching = false
                self.hasCompletedQuery = true
                self.message = results.isEmpty ? String(localized: "lx.search.empty") : nil
            } catch {
                guard !Task.isCancelled, self.generation == myGeneration else { return }
                self.hits = []
                self.isSearching = false
                self.hasCompletedQuery = true
                self.message = error.localizedDescription
            }
        }
    }

    /// 在线结果 → 可播队列条目。路径里带着平台、ID、标题，播放时不需要再回查。
    static func song(for result: LXSearchResult) -> Song {
        // 体积按 320 kbps 估：离线缓存和进度条只拿它当参考，
        // 真正下多少还是按直链返回的字节算。
        let duration = result.duration ?? 0
        let estimatedBytes = duration > 0 ? Int64(duration * 40_000) : 0
        return Song(
            id: result.virtualPath,
            title: result.title,
            albumTitle: result.albumName,
            artistName: result.artistName,
            duration: duration,
            fileFormat: .mp3,
            filePath: result.virtualPath,
            sourceID: LXMusicSourceProvisioner.sourceID,
            fileSize: estimatedBytes,
            // 搜索结果自带封面直链；连接器认得 http(s) 引用，直接下载并进封面缓存。
            coverArtFileName: result.coverURL?.absoluteString
        )
    }
}
