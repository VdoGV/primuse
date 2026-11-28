import Foundation

/// 洛雪脚本能登记的音乐源。取值与脚本 `inited` 事件里的 key 一一对应。
///
/// `local` 是脚本里的"本地/通用"入口：只有它能同时声明 `lyric` 和 `pic`，
/// 其余平台源按官方约定只允许 `musicUrl`。
public enum LXMusicProvider: String, CaseIterable, Codable, Sendable {
    case kw
    case kg
    case tx
    case wy
    case mg
    case local

    public static let declaredValues: Set<String> = Set(LXMusicProvider.allCases.map(\.rawValue))

    /// 平台源需要脚本头部声明里带上的平台 ID 才能取直链；`local` 不需要。
    public var requiresProviderIdentifier: Bool { self != .local }
}

/// 脚本对某个源声明的操作能力。
public enum LXSourceAction: String, CaseIterable, Codable, Sendable {
    case musicUrl
    case lyric
    case pic

    public static let declaredValues: Set<String> = Set(LXSourceAction.allCases.map(\.rawValue))

    /// 只有 `local` 源能声明歌词与封面。
    public var isLocalOnly: Bool { self != .musicUrl }
}

/// 一条脚本登记项。校验规则：源 key 合法、type 必须是 music、
/// 非 local 源只留 musicUrl、音质只留白名单内的取值。
public struct LXSourceRegistration: Equatable, Sendable, Identifiable {
    public let provider: LXMusicProvider
    public let displayName: String?
    public let actions: [LXSourceAction]
    public let qualities: [LXMusicQuality]

    public var id: String { provider.rawValue }

    public init?(
        providerKey: String,
        name: String? = nil,
        type: String = "music",
        actions: [String] = [],
        qualities: [String] = []
    ) {
        guard type == "music", let provider = LXMusicProvider(rawValue: providerKey) else { return nil }
        let normalizedActions = actions
            .compactMap(LXSourceAction.init(rawValue:))
            .filter { provider == .local || !$0.isLocalOnly }
        // musicUrl 是每个源都隐含支持的核心能力；脚本漏写时补上，写了别的也保留 musicUrl。
        let actionSet = Set(normalizedActions + [.musicUrl])
        let orderedActions = LXSourceAction.allCases.filter { actionSet.contains($0) }
        let qualityList = qualities
            .compactMap(LXMusicQuality.init(rawValue:))
            .reduce(into: [LXMusicQuality]()) { result, quality in
                if !result.contains(quality) { result.append(quality) }
            }
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.provider = provider
        self.displayName = name?.isEmpty == false ? name : nil
        self.actions = orderedActions
        // 平台源至少要能取 128k；脚本声明空音质数组时按最低音质兜底。
        self.qualities = provider == .local ? [] : (qualityList.isEmpty ? [.k128] : qualityList)
    }

    public func supports(_ action: LXSourceAction) -> Bool {
        actions.contains(action)
    }

    public func supports(quality: LXMusicQuality) -> Bool {
        provider == .local || qualities.contains(quality)
    }
}

/// 脚本 `inited` 事件的解析结果。
public struct LXScriptRegistration: Equatable, Sendable {
    public let sources: [LXSourceRegistration]

    public init(sources: [LXSourceRegistration]) {
        self.sources = sources
    }

    /// 能从原始 key 列表里挑出可用的源；非法条目直接丢弃，不让一条坏声明拖垮整份脚本。
    public static func parse(entries: [LXRegistrationEntry]) -> LXScriptRegistration {
        let sources = entries.compactMap { entry in
            LXSourceRegistration(
                providerKey: entry.providerKey,
                name: entry.name,
                type: entry.type,
                actions: entry.actions,
                qualities: entry.qualities
            )
        }
        return LXScriptRegistration(sources: sources)
    }

    /// 有 `musicUrl` 能力的源才算真正可用。
    public var playableSources: [LXSourceRegistration] {
        sources.filter { $0.supports(.musicUrl) }
    }

    public func registration(for provider: LXMusicProvider) -> LXSourceRegistration? {
        sources.first { $0.provider == provider }
    }

    /// 脚本里所有源支持的最高音质，用于设置页展示。
    public var bestQuality: LXMusicQuality? {
        sources.flatMap(\.qualities).max { $0.rank < $1.rank }
    }
}

/// 从 JS 侧读出来的一条原始登记信息，保持纯值类型便于跨线程传递。
public struct LXRegistrationEntry: Equatable, Sendable {
    public let providerKey: String
    public let name: String?
    public let type: String
    public let actions: [String]
    public let qualities: [String]

    public init(providerKey: String, name: String?, type: String, actions: [String], qualities: [String]) {
        self.providerKey = providerKey
        self.name = name
        self.type = type
        self.actions = actions
        self.qualities = qualities
    }
}
