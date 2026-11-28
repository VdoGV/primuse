import Foundation

/// 真正去跑脚本的那一层在 App target（Kit 里不能碰 JavaScriptCore 和网络会话）。
/// 这里只留一个可注入的出口，让 `StreamResolverRegistry` 能把它当成普通源使用。
public protocol LXMusicStreamProviding: Sendable {
    func lxStream(for song: Song, source: MusicSource) async throws -> ResolvedStream
}

/// 洛雪音源的播放解析：把 `lxmusic://<provider>/<id>` 还原成脚本返回的直链。
public struct LXMusicStreamResolver: StreamResolver {
    private let provider: any LXMusicStreamProviding

    public init(provider: any LXMusicStreamProviding) {
        self.provider = provider
    }

    public func streamURL(
        for song: Song,
        source: MusicSource,
        credential: SourceCredential?
    ) async throws -> URL {
        try await resolve(for: song, source: source, credential: credential).url
    }

    public func resolve(
        for song: Song,
        source: MusicSource,
        credential: SourceCredential?
    ) async throws -> ResolvedStream {
        try await provider.lxStream(for: song, source: source)
    }
}

public enum LXResolveError: Error, Equatable, LocalizedError {
    case noEnabledScript
    case noMatchingSource(provider: LXMusicProvider)
    case unsupportedAction(String)
    case scriptFailed(String)
    case invalidURL(String)
    case noPlayableSource

    public var errorDescription: String? {
        switch self {
        case .noEnabledScript: return "没有启用的洛雪音源脚本"
        case .noMatchingSource(let provider): return "没有脚本支持 \(provider.rawValue) 源"
        case .unsupportedAction(let action): return "脚本不支持 \(action) 操作"
        case .scriptFailed(let reason): return "脚本执行失败：\(reason)"
        case .invalidURL(let value): return "脚本返回的地址无效：\(value)"
        case .noPlayableSource: return "所有洛雪音源都给不出可播地址"
        }
    }
}

/// 脚本对一次请求的返回值。`musicUrl` 期望 `.url`，`pic` 期望 `.url`，
/// `lyric` 返回几种歌词文本，宿主再决定用哪一种。
public enum LXScriptPayload: Equatable, Sendable {
    case url(URL)
    case lyrics(LXScriptLyrics)
    case text(String)
}

public struct LXScriptLyrics: Equatable, Sendable {
    public let lyric: String?
    public let translated: String?
    public let romanized: String?

    public init(lyric: String?, translated: String? = nil, romanized: String? = nil) {
        self.lyric = lyric
        self.translated = translated
        self.romanized = romanized
    }

    /// 优先原词；只有翻译时用翻译，免得歌词页空白。
    public var primaryText: String? {
        if let lyric, !lyric.isEmpty { return lyric }
        if let translated, !translated.isEmpty { return translated }
        return nil
    }
}
