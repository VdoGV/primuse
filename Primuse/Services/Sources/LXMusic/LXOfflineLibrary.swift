import Foundation
import PrimuseKit

/// 一首下到本地的洛雪在线歌。曲库里没有它，所以另存一份索引：
/// 「离线下载」页、断网列表和再次播放都从这份记录还原 `Song`。
struct LXOfflineRecord: Codable, Identifiable, Sendable, Equatable {
    let virtualPath: String
    var title: String
    var artistName: String
    var albumName: String?
    var duration: TimeInterval
    var coverURL: String?
    var byteCount: Int64
    var downloadedAt: Date

    var id: String { virtualPath }

    init(result: LXSearchResult, byteCount: Int64, downloadedAt: Date = Date()) {
        self.virtualPath = result.virtualPath
        self.title = result.title
        self.artistName = result.artistName
        self.albumName = result.albumName
        self.duration = result.duration ?? 0
        self.coverURL = result.coverURL?.absoluteString
        self.byteCount = byteCount
        self.downloadedAt = downloadedAt
    }

    var song: Song {
        Song(
            id: virtualPath,
            title: title,
            albumTitle: albumName,
            artistName: artistName,
            duration: duration,
            fileFormat: .mp3,
            filePath: virtualPath,
            sourceID: LXMusicSourceProvisioner.sourceID,
            fileSize: byteCount,
            coverArtFileName: coverURL
        )
    }
}

/// 离线索引落盘：`Application Support/PrimuseLXMusic/offline.json`。
/// 只是索引，音频本身在音频缓存里，按 `virtualPath` 对得上。
actor LXOfflineLibrary {
    static let shared = LXOfflineLibrary()

    private let fileManager = FileManager.default
    private let fileURL: URL
    private let recentURL: URL
    private var cached: [LXOfflineRecord]?
    private var cachedRecent: [String]?

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.primuseDirectoryURL(for: .applicationSupportDirectory)
            .appendingPathComponent("PrimuseLXMusic", isDirectory: true)
        self.fileURL = base.appendingPathComponent("offline.json")
        self.recentURL = base.appendingPathComponent("recent.json")
    }

    func records() -> [LXOfflineRecord] {
        if let cached { return cached }
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([LXOfflineRecord].self, from: data) else {
            cached = []
            return []
        }
        cached = decoded.sorted { $0.downloadedAt > $1.downloadedAt }
        return cached ?? []
    }

    func record(for virtualPath: String) -> LXOfflineRecord? {
        records().first { $0.virtualPath == virtualPath }
    }

    func upsert(_ record: LXOfflineRecord) {
        var all = records()
        all.removeAll { $0.virtualPath == record.virtualPath }
        all.insert(record, at: 0)
        persist(all)
    }

    // MARK: - 最近播放

    /// 洛雪歌不在曲库里，「最近播放」进不去，这里单独记一小串路径。
    func recentPaths() -> [String] {
        if let cachedRecent { return cachedRecent }
        guard let data = try? Data(contentsOf: recentURL),
              let decoded = try? JSONDecoder().decode([String].self, from: data) else {
            cachedRecent = []
            return []
        }
        cachedRecent = decoded
        return decoded
    }

    func notePlayed(_ virtualPath: String) {
        guard !virtualPath.isEmpty else { return }
        var paths = recentPaths()
        paths.removeAll { $0 == virtualPath }
        paths.insert(virtualPath, at: 0)
        if paths.count > 20 { paths.removeLast(paths.count - 20) }
        cachedRecent = paths
        do {
            try fileManager.createDirectory(
                at: recentURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(paths)
            try data.write(to: recentURL, options: .atomic)
        } catch {
            plog("🎵 LX recent list write failed: \(error.localizedDescription)")
        }
    }

    func remove(virtualPaths: Set<String>) {
        if !virtualPaths.isEmpty {
            let remaining = recentPaths().filter { !virtualPaths.contains($0) }
            cachedRecent = remaining
            try? JSONEncoder().encode(remaining).write(to: recentURL, options: .atomic)
        }
        guard !virtualPaths.isEmpty else { return }
        let all = records().filter { !virtualPaths.contains($0.virtualPath) }
        persist(all)
    }

    private func persist(_ records: [LXOfflineRecord]) {
        cached = records
        do {
            try fileManager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(records)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            plog("🎵 LX offline index write failed: \(error.localizedDescription)")
        }
    }
}
