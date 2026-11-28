import Foundation
import PrimuseKit

/// 洛雪音源在 `SourceManager` 里的形态：没有目录、没有文件、没有写回，
/// 只把 `lxmusic://<provider>/<id>` 这类虚拟路径解析成可播直链。
actor LXMusicSource: MusicSourceConnector {
    let sourceID: String
    private let service: LXMusicService
    private var connected = false

    init(sourceID: String, service: LXMusicService = .shared) {
        self.sourceID = sourceID
        self.service = service
    }

    var supportsSidecarWriting: Bool { false }
    var directoryListingConcurrency: Int { 1 }

    func canRenameSongFile(_ song: Song) async -> Bool { false }

    func renameSongFile(_ song: Song, stem: String) async throws -> SongFileRenameResult {
        throw SourceFileMutationError.readOnly
    }

    func connect() async throws {
        _ = await service.ensureStarted()
        connected = await service.hasPlayableScript
        guard connected else { throw LXResolveError.noEnabledScript }
    }

    func disconnect() async {
        connected = false
    }

    func listFiles(at path: String) async throws -> [RemoteFileItem] {
        []
    }

    func localURL(for path: String) async throws -> URL {
        throw LXResolveError.unsupportedAction("localURL")
    }

    func streamData(for path: String) async throws -> AsyncThrowingStream<Data, Error> {
        throw LXResolveError.unsupportedAction("streamData")
    }

    func scanAudioFiles(from path: String) async throws -> AsyncThrowingStream<RemoteFileItem, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    /// 这条源没有真实的文件路径可供下载；`SourceManager.streamingURL(for:)` 只带
    /// 虚拟路径，平台、ID、标题都从路径里还原。拿到完整 `Song` 的路径走
    /// `LXMusicStreamResolver`。
    func streamingURL(for path: String) async throws -> URL? {
        try await service.resolveStream(forPath: path)
    }

    // MARK: - 分片与整段读取

    /// 直链拿到之后就是一段普通 HTTP 资源。离线缓存、断点续传、元数据探测都从
    /// 这里按 Range 取，不用再回问脚本；直链失效（多数源都有时效）时缓存那边
    /// 会按失败重试，重新解析一次。
    func fetchRange(path: String, offset: Int64, length: Int64) async throws -> Data {
        try await fetchRange(path: path, offset: offset, length: length, priority: .userInitiated)
    }

    func fetchRange(
        path: String,
        offset: Int64,
        length: Int64,
        priority: RangeFetchPriority
    ) async throws -> Data {
        guard length > 0 else { return Data() }
        guard let url = try await streamingURL(for: path) else {
            throw LXResolveError.noPlayableSource
        }
        let end = offset + length - 1
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
        let (data, response) = try await TrustedHTTPTransport.mediaData(
            for: request,
            session: Self.mediaSession,
            maxBytes: Int(length)
        )
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw LXResolveError.scriptFailed("直链返回 HTTP \(response.url?.absoluteString ?? "")")
        }
        return data
    }

    /// 有些旧路径按整段读取拿字节（例如把没写完整下载器的源当成一次性流）。
    /// 分块吐出去，别把整首歌读进内存。
    func streamData(for path: String) async throws -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let chunk: Int64 = 1 << 20
                    var offset: Int64 = 0
                    while true {
                        if Task.isCancelled { break }
                        let data = try await self.fetchRange(
                            path: path,
                            offset: offset,
                            length: chunk,
                            priority: .userInitiated
                        )
                        if data.isEmpty { break }
                        continuation.yield(data)
                        offset += Int64(data.count)
                        if data.count < chunk { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - 封面

    /// 封面引用有两种：搜索结果里带的直链（`http(s)://…`），以及需要回问脚本
    /// `pic` 的虚拟路径。其余情况当作没有封面。
    func imageURL(for path: String) async throws -> URL? {
        if let direct = URL(string: path),
           let scheme = direct.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return direct
        }
        return try await service.artworkURL(forPath: path)
    }

    func fetchArtworkData(
        for reference: String,
        maximumBytes: Int,
        purpose: ArtworkFetchPurpose
    ) async throws -> Data? {
        guard maximumBytes > 0 else { return nil }
        guard let url = try await imageURL(for: reference) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let (data, response) = try await TrustedHTTPTransport.mediaData(
            for: request,
            session: Self.mediaSession,
            maxBytes: maximumBytes
        )
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else { return nil }
        return data
    }

    private nonisolated static let mediaSession = TrustedHTTPTransport.makeMediaSession()
}
