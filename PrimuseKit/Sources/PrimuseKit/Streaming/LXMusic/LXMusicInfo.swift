import Foundation

/// 交给脚本的 `info.musicInfo`。字段名沿用洛雪各平台的叫法，
/// 脚本里可以直接 `musicInfo.songmid`、`musicInfo.hash` 这样取。
public struct LXMusicInfo: Equatable, Sendable {
    public let provider: LXMusicProvider
    public let title: String
    public let artistName: String
    public let albumName: String?
    public let duration: TimeInterval?
    /// 平台主键：`kw`/`tx` 是 songmid，`kg` 是 hash，`wy` 是 id，`mg` 是 copyrightId。
    public let primaryID: String?
    /// 次要键：`tx.strMediaMid`、`kg.albumId`、`kw.albumId` 之类。
    public let secondaryIDs: [String: String]

    public init(
        provider: LXMusicProvider,
        title: String,
        artistName: String,
        albumName: String? = nil,
        duration: TimeInterval? = nil,
        primaryID: String? = nil,
        secondaryIDs: [String: String] = [:]
    ) {
        self.provider = provider
        self.title = title
        self.artistName = artistName
        self.albumName = albumName
        self.duration = duration
        self.primaryID = primaryID
        self.secondaryIDs = secondaryIDs
    }

    /// 用曲库里的一首歌凑出脚本能接受的 `musicInfo`。没有平台 ID 时 `musicUrl`
    /// 只有实现了 `local` 源的脚本才可能解析成功，这一点由调用方决定要不要尝试。
    public init(song: Song, provider: LXMusicProvider) {
        let album = song.albumTitle
        self.init(
            provider: provider,
            title: song.title,
            artistName: song.artistName ?? song.albumArtistName ?? "",
            albumName: album,
            duration: song.duration > 0 ? song.duration : nil,
            primaryID: LXVirtualPath.providerIdentifier(in: song.filePath, provider: provider),
            secondaryIDs: [:]
        )
    }

    /// 组装成脚本侧能直接 JSON.parse 的结构。
    public func jsonObject() -> [String: Any] {
        var info: [String: Any] = [
            "source": provider.rawValue,
            "name": title,
            "singer": artistName,
            "interval": Int((duration ?? 0).rounded())
        ]
        if let albumName { info["albumName"] = albumName }
        switch provider {
        case .kw:
            info["songmid"] = primaryID ?? ""
        case .tx:
            info["songmid"] = primaryID ?? ""
            info["strMediaMid"] = secondaryIDs["strMediaMid"] ?? primaryID ?? ""
        case .kg:
            info["hash"] = primaryID ?? ""
            if let albumID = secondaryIDs["albumId"] { info["albumId"] = albumID }
        case .wy:
            info["id"] = primaryID.flatMap(Int.init) ?? 0
        case .mg:
            info["copyrightId"] = primaryID ?? ""
        case .local:
            info["songmid"] = primaryID ?? ""
        }
        for (key, value) in secondaryIDs where info[key] == nil {
            info[key] = value
        }
        return info
    }

    /// 宿主把这段 JSON 直接喂给脚本，避免在 Swift 侧构造 JS 对象。
    public func jsonString() throws -> String {
        let data = try JSONSerialization.data(withJSONObject: jsonObject(), options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw LXMusicInfoError.unencodable
        }
        return text
    }
}

public enum LXMusicInfoError: Error, Equatable {
    case unencodable
}

/// 在线结果在曲库里只能用一条虚拟路径保存：`lxmusic://<provider>/<id>?n=&a=&t=`。
/// 解析器据此知道该问哪个源、拿哪个 ID；标题/歌手/时长只是给脚本的参考信息，
/// 缺了也不影响按 ID 取值。
public struct LXOnlinePath: Equatable, Sendable {
    public let provider: LXMusicProvider
    public let songID: String
    public let title: String?
    public let artistName: String?
    public let duration: TimeInterval?

    public init(
        provider: LXMusicProvider,
        songID: String,
        title: String? = nil,
        artistName: String? = nil,
        duration: TimeInterval? = nil
    ) {
        self.provider = provider
        self.songID = songID
        self.title = title
        self.artistName = artistName
        self.duration = duration
    }

    public var musicInfo: LXMusicInfo {
        LXMusicInfo(
            provider: provider,
            title: title ?? songID,
            artistName: artistName ?? "",
            duration: duration,
            primaryID: songID
        )
    }
}

public enum LXVirtualPath {
    public static let scheme = "lxmusic"
    public static let separator = "/"

    public static func make(
        provider: LXMusicProvider,
        songID: String,
        title: String? = nil,
        artistName: String? = nil,
        duration: TimeInterval? = nil
    ) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedID = songID.addingPercentEncoding(withAllowedCharacters: allowed) ?? songID
        var path = "\(scheme)://\(provider.rawValue)\(separator)\(encodedID)"
        var items: [String] = []
        if let title, !title.isEmpty,
           let value = title.addingPercentEncoding(withAllowedCharacters: allowed) {
            items.append("n=\(value)")
        }
        if let artistName, !artistName.isEmpty,
           let value = artistName.addingPercentEncoding(withAllowedCharacters: allowed) {
            items.append("a=\(value)")
        }
        if let duration, duration > 0 {
            items.append("t=\(Int(duration.rounded()))")
        }
        if !items.isEmpty {
            path += "?" + items.joined(separator: "&")
        }
        return path
    }

    public static func parse(_ path: String) -> LXOnlinePath? {
        guard path.hasPrefix("\(scheme)://") else { return nil }
        let remainder = path.dropFirst(scheme.count + 3)
        let pathPart = remainder.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard let separatorIndex = pathPart.firstIndex(of: "/") else { return nil }
        let providerKey = String(pathPart[pathPart.startIndex..<separatorIndex])
        let encodedID = String(pathPart[pathPart.index(after: separatorIndex)...])
        guard let provider = LXMusicProvider(rawValue: providerKey), !encodedID.isEmpty else { return nil }
        let songID = encodedID.removingPercentEncoding ?? encodedID
        guard !songID.isEmpty else { return nil }

        var title: String?
        var artist: String?
        var duration: TimeInterval?
        if let queryStart = remainder.firstIndex(of: "?") {
            let query = remainder[remainder.index(after: queryStart)...]
            for pair in query.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let value = String(parts[1]).removingPercentEncoding ?? String(parts[1])
                switch parts[0] {
                case "n": title = value
                case "a": artist = value
                case "t": duration = Double(value)
                default: break
                }
            }
        }
        return LXOnlinePath(
            provider: provider,
            songID: songID,
            title: title,
            artistName: artist,
            duration: duration
        )
    }

    public static func providerIdentifier(in path: String, provider: LXMusicProvider) -> String? {
        guard let parsed = parse(path), parsed.provider == provider else { return nil }
        return parsed.songID
    }
}
