import Foundation

/// 洛雪自定义源脚本头注释里声明的元信息。
///
/// 脚本开头必须是一段块注释，里面用 `@name` / `@description` / `@version` /
/// `@author` / `@homepage` 声明信息。只有 `@name` 是必须的。
public struct LXScriptInfo: Equatable, Sendable {
    public let name: String
    public let summary: String?
    public let version: String?
    public let author: String?
    public let homepage: String?
    public let rawText: String

    public init(
        name: String,
        summary: String? = nil,
        version: String? = nil,
        author: String? = nil,
        homepage: String? = nil,
        rawText: String = ""
    ) {
        self.name = name
        self.summary = summary
        self.version = version
        self.author = author
        self.homepage = homepage
        self.rawText = rawText
    }
}

/// 只负责解析脚本头，不做文件大小、编码之类的策略判断，那些在导入策略里。
public enum LXScriptHeader {
    /// 头部注释只在脚本开头，解析时读取前 4 KB 就够。
    public static let headerScanLimit = 4096

    /// 从脚本正文里取出头部注释并解析。没有 `@name` 时返回 nil。
    public static func parse(_ text: String) -> LXScriptInfo? {
        let head = String(text.prefix(headerScanLimit))
        guard let block = leadingBlockComment(in: head) else { return nil }
        var fields: [String: String] = [:]
        for rawLine in block.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("*") {
                line.removeFirst()
                line = line.trimmingCharacters(in: .whitespaces)
            }
            guard line.hasPrefix("@") else { continue }
            let body = line.dropFirst()
            let key = body.prefix { !$0.isWhitespace }
            let value = body.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            // 同一个 key 出现多次时以第一次为准，避免脚本里的普通注释覆盖头声明。
            if fields[String(key)] == nil { fields[String(key)] = value }
        }
        guard let name = fields["name"], !name.isEmpty else { return nil }
        return LXScriptInfo(
            name: name,
            summary: fields["description"],
            version: fields["version"],
            author: fields["author"],
            homepage: fields["homepage"],
            rawText: text
        )
    }

    /// 去掉 BOM 与前置空行后，取第一段块注释（`/** … */` 或 `/* … */`）。
    static func leadingBlockComment(in text: String) -> String? {
        var scan = text[...]
        if scan.hasPrefix("\u{FEFF}") { scan = scan.dropFirst() }
        while let first = scan.first, first.isWhitespace || first.isNewline {
            scan = scan.dropFirst()
        }
        guard scan.hasPrefix("/*") else { return nil }
        guard let end = scan.range(of: "*/") else { return nil }
        return String(scan[scan.startIndex..<end.upperBound])
    }
}
