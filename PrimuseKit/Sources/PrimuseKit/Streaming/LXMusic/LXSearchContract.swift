import Foundation

/// C 形态用到的一条在线搜索结果：平台、平台 ID、标题艺术家，够拼出脚本的 musicInfo。
public struct LXSearchResult: Equatable, Sendable, Identifiable {
    public let provider: LXMusicProvider
    public let songID: String
    public let title: String
    public let artistName: String
    public let albumName: String?
    public let duration: TimeInterval?
    public let coverURL: URL?
    public let secondaryIDs: [String: String]

    public var id: String { "\(provider.rawValue):\(songID)" }

    public init(
        provider: LXMusicProvider,
        songID: String,
        title: String,
        artistName: String,
        albumName: String? = nil,
        duration: TimeInterval? = nil,
        coverURL: URL? = nil,
        secondaryIDs: [String: String] = [:]
    ) {
        self.provider = provider
        self.songID = songID
        self.title = title
        self.artistName = artistName
        self.albumName = albumName
        self.duration = duration
        self.coverURL = coverURL
        self.secondaryIDs = secondaryIDs
    }

    /// 交给脚本的 musicInfo。
    public var musicInfo: LXMusicInfo {
        LXMusicInfo(
            provider: provider,
            title: title,
            artistName: artistName,
            albumName: albumName,
            duration: duration,
            primaryID: songID,
            secondaryIDs: secondaryIDs
        )
    }

    /// 在线歌曲在前台只以虚拟路径存在，不进曲库；标题/歌手/时长一起带上，
    /// 播放时脚本即便需要名字也有得用。
    public var virtualPath: String {
        LXVirtualPath.make(
            provider: provider,
            songID: songID,
            title: title,
            artistName: artistName,
            duration: duration
        )
    }
}

public enum LXSearchError: Error, Equatable, LocalizedError {
    case invalidBaseURL
    case httpStatus(Int)
    case invalidResponse
    case emptyKeyword

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL: return "搜索服务地址无效"
        case .httpStatus(let code): return "搜索服务返回 HTTP \(code)"
        case .invalidResponse: return "搜索服务返回的内容无法解析"
        case .emptyKeyword: return "搜索关键词是空的"
        }
    }
}

/// 搜索通道的约定。仓库不内置任何服务地址，也不内置任何平台的搜索实现：
/// 用户填一个自己信任的地址，返回下面的结构即可。
///
/// 请求：`GET {base}/search?keyword=…&source=kw,kg,…&page=1&limit=20`
/// 响应（任一形态都接受）：
/// - `[{…}]`
/// - `{"code":0,"data":[{…}]}` / `{"data":{"list":[{…}]}}` / `{"result":[…]}` / `{"songs":[…]}`
/// 单条记录的字段按常见叫法做兼容，见 `LXSearchResponseDecoder.fieldCandidates`。
public struct LXSearchRequest: Sendable, Equatable {
    public let baseURL: URL
    public let keyword: String
    public let providers: [LXMusicProvider]
    public let page: Int
    public let limit: Int

    public init(baseURL: URL, keyword: String, providers: [LXMusicProvider], page: Int = 1, limit: Int = 20) {
        self.baseURL = baseURL
        self.keyword = keyword
        self.providers = providers
        self.page = page
        self.limit = limit
    }

    public var url: URL? {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents(url: baseURL.appendingPathComponent("search"), resolvingAgainstBaseURL: false)
        var items = components?.queryItems ?? []
        items.append(URLQueryItem(name: "keyword", value: trimmed))
        items.append(URLQueryItem(name: "source", value: providers.map(\.rawValue).joined(separator: ",")))
        items.append(URLQueryItem(name: "page", value: String(page)))
        items.append(URLQueryItem(name: "limit", value: String(limit)))
        components?.queryItems = items
        return components?.url
    }
}

public enum LXSearchResponseDecoder {
    static let listKeys = ["data", "result", "list", "songs", "items"]
    static let identifierKeys = ["songmid", "songId", "songid", "id", "hash", "musicId", "copyrightId", "rid"]
    static let titleKeys = ["name", "songname", "songName", "title"]
    static let artistKeys = ["singer", "artist", "singers", "artists"]
    static let albumKeys = ["albumName", "albumname", "album"]
    static let durationKeys = ["interval", "duration", "time"]
    static let coverKeys = ["pic", "cover", "img", "artwork", "image"]
    static let secondaryKeys = ["strMediaMid", "mediaMid", "albumId", "albummid", "copyrightId", "hash"]

    public static func decode(
        data: Data,
        requestedProvider: LXMusicProvider,
        limit: Int = 40
    ) throws -> [LXSearchResult] {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw LXSearchError.invalidResponse
        }
        guard let items = itemArray(from: object) else { throw LXSearchError.invalidResponse }
        var results: [LXSearchResult] = []
        for item in items {
            guard let record = item as? [String: Any],
                  let result = makeResult(from: record, fallbackProvider: requestedProvider) else { continue }
            results.append(result)
            if results.count >= limit { break }
        }
        return results
    }

    static func itemArray(from object: Any) -> [Any]? {
        if let array = object as? [Any] { return array }
        guard let dictionary = object as? [String: Any] else { return nil }
        for key in listKeys {
            guard let value = dictionary[key] else { continue }
            if let array = value as? [Any] { return array }
            if let nested = value as? [String: Any], let array = itemArray(from: nested) { return array }
        }
        // 单条结果也接受。
        if dictionary.keys.contains(where: { identifierKeys.contains($0) }) { return [dictionary] }
        return nil
    }

    static func makeResult(from record: [String: Any], fallbackProvider: LXMusicProvider) -> LXSearchResult? {
        let provider = (record["source"] as? String).flatMap(LXMusicProvider.init(rawValue:)) ?? fallbackProvider
        guard let identifier = stringValue(in: record, keys: identifierKeys) else { return nil }
        guard let title = stringValue(in: record, keys: titleKeys), !title.isEmpty else { return nil }
        let artist = artistText(in: record) ?? ""
        let album = stringValue(in: record, keys: albumKeys)
        let duration = durationValue(in: record)
        let cover = stringValue(in: record, keys: coverKeys).flatMap { URL(string: $0) }
        var secondary: [String: String] = [:]
        for key in secondaryKeys {
            if let value = stringValue(in: record, keys: [key]), value != identifier {
                secondary[key] = value
            }
        }
        return LXSearchResult(
            provider: provider,
            songID: identifier,
            title: title,
            artistName: artist,
            albumName: album,
            duration: duration,
            coverURL: cover,
            secondaryIDs: secondary
        )
    }

    static func stringValue(in record: [String: Any], keys: [String]) -> String? {
        for key in keys {
            switch record[key] {
            case let value as String where !value.isEmpty:
                return value
            case let value as NSNumber:
                return value.stringValue
            case let value as Int:
                return String(value)
            default:
                continue
            }
        }
        return nil
    }

    /// 艺术家可能是字符串（"周杰伦/费玉清"）、对象（`{name:"…"}`）或数组。
    static func artistText(in record: [String: Any]) -> String? {
        for key in artistKeys {
            if let value = record[key] as? String, !value.isEmpty {
                return value
            }
            if let values = record[key] as? [String] {
                let joined = values.filter { !$0.isEmpty }.joined(separator: "/")
                if !joined.isEmpty { return joined }
            }
            if let values = record[key] as? [[String: Any]] {
                let names = values.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
                if !names.isEmpty { return names.joined(separator: "/") }
            }
            if let value = record[key] as? [String: Any],
               let name = value["name"] as? String, !name.isEmpty {
                return name
            }
        }
        return nil
    }

    static func durationValue(in record: [String: Any]) -> TimeInterval? {
        for key in durationKeys {
            guard let raw = record[key] else { continue }
            let seconds: Double?
            switch raw {
            case let value as NSNumber: seconds = value.doubleValue
            case let value as String: seconds = Double(value)
            default: seconds = nil
            }
            guard var seconds else { continue }
            // 有些服务给的是毫秒。
            if seconds > 3600 * 6 { seconds /= 1000 }
            guard seconds > 0 else { continue }
            return seconds
        }
        return nil
    }
}
