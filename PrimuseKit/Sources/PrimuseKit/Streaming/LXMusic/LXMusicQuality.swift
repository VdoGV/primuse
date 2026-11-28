import Foundation

/// 洛雪自定义源允许声明并请求的音质。
///
/// 原始取值就是脚本里那几个字符串，顺序代表从高到低，降级链直接按顺序走。
public enum LXMusicQuality: String, CaseIterable, Codable, Sendable {
    case flac24bit
    case flac
    case k320 = "320k"
    case k128 = "128k"

    /// 脚本 `inited` 事件里 `qualitys` 数组的合法取值。
    public static let declaredValues: Set<String> = Set(LXMusicQuality.allCases.map(\.rawValue))

    public var rank: Int {
        switch self {
        case .flac24bit: return 4
        case .flac: return 3
        case .k320: return 2
        case .k128: return 1
        }
    }

    /// 界面上给人看的说法。这里不放本地化 key，Kit 只做数据。
    public var label: String {
        switch self {
        case .flac24bit: return "Hi-Res"
        case .flac: return "Lossless"
        case .k320: return "320 kbps"
        case .k128: return "128 kbps"
        }
    }

    /// 优先取用户想要的音质；不支持时按从高到低退让，最低退到 128k。
    /// 空列表说明脚本没声明任何音质，调用方应视作不支持。
    public static func best(
        preferred: LXMusicQuality?,
        available: [LXMusicQuality]
    ) -> LXMusicQuality? {
        guard !available.isEmpty else { return nil }
        let ordered = available.sorted { $0.rank > $1.rank }
        if let preferred, let exact = ordered.first(where: { $0 == preferred }) {
            return exact
        }
        return ordered.first
    }

    /// 把降级链转成界面上可选的一串音质，用于设置页展示。
    public static func orderedList(_ available: [LXMusicQuality]) -> [LXMusicQuality] {
        available.sorted { $0.rank > $1.rank }
    }
}
