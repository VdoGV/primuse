import Foundation
import PrimuseKit

/// 洛雪音源的运行时中心：管理脚本实例、聚合搜索结果、解析播放直链。
/// Kit 侧的 `LXMusicStreamResolver` 通过 `LXMusicStreamProviding` 转到这里。
actor LXMusicService: LXMusicStreamProviding {
    static let shared = LXMusicService()

    private let store: LXScriptStore
    private let searchClient: LXSearchClient
    private var runtimes: [String: LXScriptRuntime] = [:]
    private var registrations: [String: LXScriptRegistration] = [:]
    private var records: [String: LXStoredScript] = [:]
    private var started = false
    private var generation = 0

    private struct ResolvedEntry: Sendable {
        let scriptID: String
        let name: String
        let registration: LXSourceRegistration
    }

    init(store: LXScriptStore = .shared, searchClient: LXSearchClient = LXSearchClient()) {
        self.store = store
        self.searchClient = searchClient
    }

    // MARK: - 生命周期

    /// 导入/启用/删除脚本后调用，让下一次使用重新加载。
    func invalidate() {
        generation += 1
        started = false
        for runtime in runtimes.values {
            runtime.stop()
        }
        runtimes.removeAll()
        registrations.removeAll()
        records.removeAll()
    }

    /// 按需启动所有已启用脚本。单个脚本失败不影响其他脚本。
    @discardableResult
    func ensureStarted() async -> [String: LXScriptRegistration] {
        if started, !registrations.isEmpty { return registrations }
        let currentGeneration = generation
        let scripts = await store.enabledScripts()
        var newRuntimes: [String: LXScriptRuntime] = [:]
        var newRegistrations: [String: LXScriptRegistration] = [:]
        var newRecords: [String: LXStoredScript] = [:]
        for script in scripts {
            guard let text = await store.readScriptText(id: script.id),
                  let info = LXScriptHeader.parse(text) else { continue }
            let runtime = LXScriptRuntime(info: info, policy: LXMusicSettings.httpPolicy)
            let scriptID = script.id
            runtime.onUpdateAlert = { payload in
                Task { await LXScriptStore.shared.noteUpdateAlert(id: scriptID, payloadJSON: payload) }
            }
            do {
                let registration = try await runtime.start()
                newRuntimes[script.id] = runtime
                newRegistrations[script.id] = registration
                newRecords[script.id] = script
            } catch {
                runtime.stop()
            }
        }
        guard currentGeneration == generation else { return registrations }
        for (identifier, runtime) in runtimes where newRuntimes[identifier] == nil {
            runtime.stop()
        }
        runtimes = newRuntimes
        registrations = newRegistrations
        records = newRecords
        started = true
        return registrations
    }

    // MARK: - 搜索

    func search(keyword: String, page: Int = 1, limit: Int = 20) async throws -> [LXSearchResult] {
        _ = await ensureStarted()
        let providers = availableProviders()
        guard !providers.isEmpty else { throw LXResolveError.noEnabledScript }
        return try await searchClient.search(
            keyword: keyword,
            providers: providers,
            page: page,
            limit: limit
        )
    }

    func availableProviders() -> [LXMusicProvider] {
        var seen = Set<LXMusicProvider>()
        var providers: [LXMusicProvider] = []
        for registration in registrations.values {
            for source in registration.playableSources where source.provider != .local {
                if seen.insert(source.provider).inserted { providers.append(source.provider) }
            }
        }
        return providers.sorted { $0.rawValue < $1.rawValue }
    }

    var hasPlayableScript: Bool {
        registrations.values.contains { !$0.playableSources.isEmpty }
    }

    /// 界面展示用：脚本名 + 它支持的源与音质。停用的脚本不启动，但也要列出来，
    /// 否则用户在设置页看不到自己导入过的脚本。
    func scriptSummaries() async -> [LXScriptSummary] {
        _ = await ensureStarted()
        let stored = await store.loadAll()
        return stored
            .sorted { $0.importedAt > $1.importedAt }
            .map { record in
                let registration = registrations[record.id]
                let quality = registration?.bestQuality
                return LXScriptSummary(
                    id: record.id,
                    name: record.name,
                    version: record.version,
                    author: record.author,
                    homepage: record.homepage,
                    providers: registration?.playableSources.map(\.provider) ?? [],
                    qualities: quality.map { [$0] } ?? [],
                    isEnabled: record.isEnabled,
                    hintedHosts: record.hintedHosts,
                    availableUpdateVersion: record.availableUpdateVersion,
                    availableUpdateNote: record.availableUpdateNote
                )
            }
    }

    // MARK: - 播放解析

    func lxStream(for song: Song, source: MusicSource) async throws -> ResolvedStream {
        let resolution = try await resolveURL(for: song)
        return ResolvedStream(url: resolution.url)
    }

    func resolveURL(for song: Song) async throws -> (url: URL, quality: LXMusicQuality?) {
        _ = await ensureStarted()
        let candidates = try candidateEntries(for: song)
        guard !candidates.isEmpty else { throw LXResolveError.noPlayableSource }
        var failures: [String] = []
        for entry in candidates {
            let preferred = LXMusicSettings.preferredQuality
            let quality: LXMusicQuality?
            if entry.registration.provider == .local {
                quality = LXMusicQuality.best(preferred: preferred, available: entry.registration.qualities)
            } else {
                quality = LXMusicQuality.best(preferred: preferred, available: entry.registration.qualities) ?? .k128
            }
            let info = LXMusicInfo(song: song, provider: entry.registration.provider)
            guard let runtime = runtimes[entry.scriptID] else { continue }
            do {
                let payload = try await runtime.request(
                    provider: entry.registration.provider,
                    action: .musicUrl,
                    musicInfo: info,
                    quality: quality
                )
                guard case .url(let url) = payload else {
                    failures.append("\(entry.name)：返回的不是 URL")
                    continue
                }
                return (url, quality)
            } catch {
                failures.append("\(entry.name)：\(error.localizedDescription)")
            }
        }
        throw LXResolveError.scriptFailed(failures.joined(separator: "；"))
    }

    /// 播放链路只拿到路径（`SourceManager.streamingURL(for:)` 的签名没有 `Song`），
    /// 这里从虚拟路径里还原平台、ID 和标题/歌手。
    func resolveStream(forPath path: String) async throws -> URL {
        guard let parsed = LXVirtualPath.parse(path) else {
            throw LXResolveError.invalidURL(path)
        }
        _ = await ensureStarted()
        var failures: [String] = []
        let preferred = LXMusicSettings.preferredQuality
        for (scriptID, registration) in registrations {
            guard let source = registration.registration(for: parsed.provider),
                  source.supports(.musicUrl),
                  let runtime = runtimes[scriptID] else { continue }
            let quality = LXMusicQuality.best(preferred: preferred, available: source.qualities) ?? .k128
            do {
                let payload = try await runtime.request(
                    provider: parsed.provider,
                    action: .musicUrl,
                    musicInfo: parsed.musicInfo,
                    quality: quality
                )
                guard case .url(let url) = payload else {
                    failures.append("\(records[scriptID]?.name ?? scriptID)：返回的不是 URL")
                    continue
                }
                return url
            } catch {
                failures.append("\(records[scriptID]?.name ?? scriptID)：\(error.localizedDescription)")
            }
        }
        throw LXResolveError.scriptFailed(failures.joined(separator: "；"))
    }

    /// 歌词与封面只有脚本的 `local` 源会声明；平台信息照样从虚拟路径里带过去。
    /// 返回纯文本（LRC 或逐行），解析交给调用方。
    func lyricsText(forPath path: String) async throws -> String? {
        guard let parsed = LXVirtualPath.parse(path) else {
            throw LXResolveError.invalidURL(path)
        }
        _ = await ensureStarted()
        var failures: [String] = []
        for (scriptID, registration) in registrations {
            guard let source = registration.registration(for: .local),
                  source.supports(.lyric),
                  let runtime = runtimes[scriptID] else { continue }
            do {
                let payload = try await runtime.request(
                    provider: .local,
                    action: .lyric,
                    musicInfo: parsed.musicInfo,
                    quality: nil
                )
                switch payload {
                case .lyrics(let lyrics):
                    if let text = lyrics.primaryText, !text.isEmpty { return text }
                case .text(let text):
                    if !text.isEmpty { return text }
                case .url:
                    failures.append("\(records[scriptID]?.name ?? scriptID)：歌词返回了地址而不是文本")
                }
            } catch {
                failures.append("\(records[scriptID]?.name ?? scriptID)：\(error.localizedDescription)")
            }
        }
        for (scriptID, registration) in registrations {
            guard let source = registration.registration(for: parsed.provider),
                  source.supports(.lyric),
                  let runtime = runtimes[scriptID] else { continue }
            do {
                let payload = try await runtime.request(
                    provider: parsed.provider,
                    action: .lyric,
                    musicInfo: parsed.musicInfo,
                    quality: nil
                )
                if case .lyrics(let lyrics) = payload, let text = lyrics.primaryText, !text.isEmpty {
                    return text
                }
            } catch {
                failures.append("\(records[scriptID]?.name ?? scriptID)：\(error.localizedDescription)")
            }
        }
        if failures.isEmpty { return nil }
        throw LXResolveError.scriptFailed(failures.joined(separator: "；"))
    }

    /// 封面同理，返回脚本给的 http(s) 地址。
    func artworkURL(forPath path: String) async throws -> URL? {
        guard let parsed = LXVirtualPath.parse(path) else {
            throw LXResolveError.invalidURL(path)
        }
        _ = await ensureStarted()
        for (scriptID, registration) in registrations {
            guard let source = registration.registration(for: .local),
                  source.supports(.pic),
                  let runtime = runtimes[scriptID] else { continue }
            if let payload = try? await runtime.request(
                provider: .local,
                action: .pic,
                musicInfo: parsed.musicInfo,
                quality: nil
            ), case .url(let url) = payload {
                return url
            }
        }
        return nil
    }

    /// 按优先级排列可用的 (脚本, 源)：先按歌曲虚拟路径里的平台，其次 local 源。
    private func candidateEntries(for song: Song) throws -> [ResolvedEntry] {
        var entries: [ResolvedEntry] = []
        var seen = Set<String>()
        func append(provider: LXMusicProvider, requireIdentifier: Bool) {
            for (scriptID, registration) in registrations {
                guard let source = registration.registration(for: provider),
                      source.supports(.musicUrl) else { continue }
                if requireIdentifier,
                   LXVirtualPath.providerIdentifier(in: song.filePath, provider: provider) == nil {
                    continue
                }
                let key = "\(scriptID)-\(provider.rawValue)"
                guard seen.insert(key).inserted else { continue }
                entries.append(ResolvedEntry(
                    scriptID: scriptID,
                    name: records[scriptID]?.name ?? provider.rawValue,
                    registration: source
                ))
            }
        }
        if let parsed = LXVirtualPath.parse(song.filePath) {
            append(provider: parsed.provider, requireIdentifier: false)
        }
        append(provider: .local, requireIdentifier: false)
        return entries
    }

    // MARK: - 歌词与封面（local 源可用时）

    func lyrics(for song: Song) async throws -> LXScriptLyrics {
        _ = await ensureStarted()
        for (scriptID, registration) in registrations {
            guard let source = registration.registration(for: .local),
                  source.supports(.lyric),
                  let runtime = runtimes[scriptID] else { continue }
            let info = LXMusicInfo(song: song, provider: .local)
            if let payload = try? await runtime.request(
                provider: .local,
                action: .lyric,
                musicInfo: info,
                quality: nil
            ), case .lyrics(let lyrics) = payload {
                return lyrics
            }
        }
        throw LXResolveError.unsupportedAction("lyric")
    }

    func coverURL(for song: Song) async throws -> URL {
        _ = await ensureStarted()
        for (scriptID, registration) in registrations {
            guard let source = registration.registration(for: .local),
                  source.supports(.pic),
                  let runtime = runtimes[scriptID] else { continue }
            let info = LXMusicInfo(song: song, provider: .local)
            if let payload = try? await runtime.request(
                provider: .local,
                action: .pic,
                musicInfo: info,
                quality: nil
            ), case .url(let url) = payload {
                return url
            }
        }
        throw LXResolveError.unsupportedAction("pic")
    }

    /// 把洛雪解析器挂进共享注册表：tvOS 侧的播放链路和 App 内需要完整
    /// `Song` 的路径都从这里取直链。iOS 的 `SourceManager` 走 connector，
    /// 两边最终都落到同一份脚本运行时。
    static func installResolver() {
        StreamResolverRegistry.shared.register(
            LXMusicStreamResolver(provider: shared),
            for: [.lxMusic]
        )
    }
}

/// 给设置页展示的脚本摘要。
struct LXScriptSummary: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let version: String?
    let author: String?
    var homepage: String? = nil
    let providers: [LXMusicProvider]
    let qualities: [LXMusicQuality]
    let isEnabled: Bool
    /// 脚本里出现的主机名，导入确认页和设置页用来提示"它会连去哪里"。
    var hintedHosts: [String] = []
    /// 脚本通过 `updateAlert` 事件报上来的新版本；为空表示没报过。
    var availableUpdateVersion: String?
    var availableUpdateNote: String?
}
