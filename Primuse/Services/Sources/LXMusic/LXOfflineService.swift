import Foundation
import PrimuseKit

/// 把一首洛雪在线歌下到本地，并把它记进离线索引。
/// 下载本身交给现有的离线批量管线，这里只负责“下完以后把这首记下来”，
/// 好让「离线下载」页和断网列表找得到它。
@MainActor
enum LXOfflineService {
    @discardableResult
    static func download(_ result: LXSearchResult, sourceManager: SourceManager) async -> Bool {
        let song = LXSongSearchService.song(for: result)
        _ = await sourceManager.downloadForOfflineBatch(songs: [song])
        guard let cachedURL = sourceManager.cachedURL(for: song) else { return false }
        let byteCount = (try? FileManager.default.attributesOfItem(atPath: cachedURL.path)[.size] as? Int64) ?? song.fileSize
        await LXOfflineLibrary.shared.upsert(
            LXOfflineRecord(result: result, byteCount: max(byteCount, 0))
        )
        NotificationCenter.default.post(name: .primuseAudioCacheFilesDidChange, object: nil)
        return true
    }

    /// 首页「接着听」用的最近播放：只取已经下到本地的那几首，路径还得对得上索引。
    static func recentSongs(limit: Int = 6) async -> [Song] {
        let recent = await LXOfflineLibrary.shared.recentPaths()
        guard !recent.isEmpty else { return [] }
        let records = await LXOfflineLibrary.shared.records()
        let byPath = Dictionary(records.map { ($0.virtualPath, $0.song) }, uniquingKeysWith: { first, _ in first })
        return Array(recent.compactMap { byPath[$0] }.prefix(limit))
    }

    /// 「离线下载」页读取时顺带核对：缓存里已经没有的条目从索引里清掉，
    /// 用户直接在存储管理里删文件也不会留下一条点不开的记录。
    static func offlineItems(sourceManager: SourceManager) async -> [SourceManager.OfflineDownloadItem] {
        let records = await LXOfflineLibrary.shared.records()
        guard !records.isEmpty else { return [] }
        let songs = records.map(\.song)
        let items = await sourceManager.offlineDownloadItems(in: songs)
        let present = Set(items.map(\.id))
        let missing = Set(records.map(\.virtualPath)).subtracting(present)
        if !missing.isEmpty {
            await LXOfflineLibrary.shared.remove(virtualPaths: missing)
        }
        return items
    }
}
