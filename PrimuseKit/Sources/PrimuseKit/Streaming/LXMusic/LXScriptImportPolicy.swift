import Foundation

public enum LXScriptImportError: Error, Equatable, LocalizedError {
    case empty
    case tooLarge(limit: Int)
    case notUTF8
    case missingHeader
    case missingName
    case looksLikeHTML
    case emptyAfterTrim

    public var errorDescription: String? {
        switch self {
        case .empty, .emptyAfterTrim:
            return "脚本是空的"
        case .tooLarge(let limit):
            return "脚本超过 \(limit / 1024) KB 上限"
        case .notUTF8:
            return "脚本不是 UTF-8 文本"
        case .missingHeader:
            return "脚本开头缺少 /** … */ 声明块"
        case .missingName:
            return "脚本声明块里缺少 @name"
        case .looksLikeHTML:
            return "这看起来是一个网页，不是 .js 脚本"
        }
    }
}

/// 脚本导入前的本地校验：编码、大小、声明块、以及"它像不像一段 JS 脚本"。
/// 这里不做网络请求，也不执行脚本。
public enum LXScriptImportPolicy {
    public static let maximumBytes = 2 * 1024 * 1024
    /// 设置页展示域名参考时最多列这么多，别把界面撑爆。
    public static let maximumHintedHosts = 20

    public static func validate(data: Data) throws -> LXScriptInfo {
        guard !data.isEmpty else { throw LXScriptImportError.empty }
        guard data.count <= maximumBytes else { throw LXScriptImportError.tooLarge(limit: maximumBytes) }
        guard let text = decodeUTF8(data) else { throw LXScriptImportError.notUTF8 }
        return try validate(text: text)
    }

    public static func validate(text: String) throws -> LXScriptInfo {
        let trimmed = text.trimmingCharactersIncludingBOM()
        guard !trimmed.isEmpty else { throw LXScriptImportError.emptyAfterTrim }
        guard trimmed.utf8.count <= maximumBytes else { throw LXScriptImportError.tooLarge(limit: maximumBytes) }
        guard LXScriptHeader.leadingBlockComment(in: trimmed) != nil else {
            throw LXScriptImportError.missingHeader
        }
        guard let info = LXScriptHeader.parse(trimmed) else { throw LXScriptImportError.missingName }
        if trimmed.hasPrefix("<") {
            throw LXScriptImportError.looksLikeHTML
        }
        return info
    }

    /// 脚本里出现的 http(s) 主机名，给导入确认页做"这个脚本会连去哪里"的提示。
    /// 只是提示，不构成白名单：真正的请求约束在运行时策略里。
    public static func hintedHosts(in text: String) -> [String] {
        let pattern = #"https?://([A-Za-z0-9._\-]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        var hosts: [String] = []
        var seen = Set<String>()
        for match in regex.matches(in: text, options: [], range: range) {
            guard match.numberOfRanges > 1,
                  let hostRange = Range(match.range(at: 1), in: text) else { continue }
            let host = String(text[hostRange]).lowercased()
            guard seen.insert(host).inserted else { continue }
            hosts.append(host)
            if hosts.count >= maximumHintedHosts { break }
        }
        return hosts
    }

    public static func decodeUTF8(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        // 有些脚本带 BOM，UTF-8 解码会失败，单独再试一次。
        if data.starts(with: [0xEF, 0xBB, 0xBF]),
           let text = String(data: data.dropFirst(3), encoding: .utf8) {
            return text
        }
        return nil
    }

    /// 落盘文件名：脚本目录里用 UUID，展示名走元数据，别让脚本名参与路径。
    public static func storageDirectoryName() -> String {
        UUID().uuidString.lowercased()
    }
}

extension String {
    func trimmingCharactersIncludingBOM() -> String {
        var text = self
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
