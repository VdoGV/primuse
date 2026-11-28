import Foundation
import PrimuseKit

/// 一条已导入的脚本（不含脚本文本本身，正文在脚本目录的 `script.js` 里）。
struct LXStoredScript: Codable, Identifiable, Sendable, Equatable {
    let id: String
    var name: String
    var summary: String?
    var version: String?
    var author: String?
    var homepage: String?
    var isEnabled: Bool
    var importedAt: Date
    /// `file` / `paste` / `url`，只用于界面展示来源。
    var origin: String
    var hintedHosts: [String]
    /// 脚本自己用 `lx.send(lx.EVENT_NAMES.updateAlert, …)` 报上来的新版本号与说明。
    var availableUpdateVersion: String?
    var availableUpdateNote: String?
}

enum LXScriptStoreError: Error, Equatable {
    case notFound
    case writeFailed(String)
    case alreadyExists(String)
}

/// 批量导入的一行：文件名只用于失败时告诉用户是哪个没导进去。
struct LXScriptImportEntry: Sendable {
    let name: String
    let text: String
}

/// 一次批量导入的结果。界面只用来拼一句"导入几个、更新几个、失败几个"。
struct LXScriptBatchResult: Sendable {
    var imported: [LXStoredScript] = []
    var updated: [LXStoredScript] = []
    var failures: [String] = []

    var isEmpty: Bool { imported.isEmpty && updated.isEmpty && failures.isEmpty }
}

/// 脚本落盘：`Application Support/PrimuseLXMusic/<uuid>/{script.js, meta.json}`。
/// 仓库不随包携带任何脚本，全部由用户导入。
actor LXScriptStore {
    static let shared = LXScriptStore()

    private let fileManager = FileManager.default
    private let root: URL
    private var cachedScripts: [LXStoredScript]?

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.primuseDirectoryURL(for: .applicationSupportDirectory)
            .appendingPathComponent("PrimuseLXMusic", isDirectory: true)
        self.root = base
    }

    var directoryURL: URL { root }

    func loadAll() -> [LXStoredScript] {
        if let cachedScripts { return cachedScripts }
        let scripts = readFromDisk()
        cachedScripts = scripts
        return scripts
    }

    func enabledScripts() -> [LXStoredScript] {
        loadAll().filter(\.isEnabled)
    }

    @discardableResult
    func importScript(text: String, origin: String) throws -> LXStoredScript {
        let info: LXScriptInfo
        do {
            info = try LXScriptImportPolicy.validate(text: text)
        } catch let error as LXScriptImportError {
            throw error
        }
        var existing = loadAll()
        if let sameName = existing.first(where: { $0.name == info.name }) {
            if readScriptText(id: sameName.id) == info.rawText {
                throw LXScriptStoreError.alreadyExists(sameName.name)
            }
            // 同名不同版本：就地替换正文，保留 id 与开关，顺便清掉脚本自己报上来的更新提醒。
            let directory = root.appendingPathComponent(sameName.id, isDirectory: true)
            do {
                try Data(info.rawText.utf8).write(to: directory.appendingPathComponent("script.js"), options: .atomic)
            } catch {
                throw LXScriptStoreError.writeFailed(error.localizedDescription)
            }
            var updated = sameName
            updated.summary = info.summary
            updated.version = info.version
            updated.author = info.author
            updated.homepage = info.homepage
            updated.hintedHosts = LXScriptImportPolicy.hintedHosts(in: info.rawText)
            updated.importedAt = Date()
            updated.origin = origin
            updated.availableUpdateVersion = nil
            updated.availableUpdateNote = nil
            do {
                try writeMeta(updated, in: directory)
            } catch {
                throw LXScriptStoreError.writeFailed(error.localizedDescription)
            }
            if let index = existing.firstIndex(where: { $0.id == updated.id }) {
                existing[index] = updated
            }
            cachedScripts = existing
            return updated
        }
        let identifier = LXScriptImportPolicy.storageDirectoryName()
        let directory = root.appendingPathComponent(identifier, isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try enforceNoBackup(on: directory)
            try Data(info.rawText.utf8).write(to: directory.appendingPathComponent("script.js"), options: .atomic)
        } catch {
            throw LXScriptStoreError.writeFailed(error.localizedDescription)
        }
        let record = LXStoredScript(
            id: identifier,
            name: info.name,
            summary: info.summary,
            version: info.version,
            author: info.author,
            homepage: info.homepage,
            isEnabled: true,
            importedAt: Date(),
            origin: origin,
            hintedHosts: LXScriptImportPolicy.hintedHosts(in: info.rawText)
        )
        do {
            try writeMeta(record, in: directory)
        } catch {
            throw LXScriptStoreError.writeFailed(error.localizedDescription)
        }
        existing.append(record)
        cachedScripts = existing
        return record
    }

    /// 一次导多个文件。逐个走 `importScript`，同名的当更新处理，失败的只记原因不中断整批。
    func importScripts(entries: [LXScriptImportEntry], origin: String) -> LXScriptBatchResult {
        var result = LXScriptBatchResult()
        for entry in entries {
            let before = loadAll().first { $0.name == entry.name }?.version
            do {
                let record = try importScript(text: entry.text, origin: origin)
                if before != nil, before != record.version {
                    result.updated.append(record)
                } else {
                    result.imported.append(record)
                }
            } catch LXScriptStoreError.alreadyExists {
                result.failures.append(entry.name)
            } catch {
                result.failures.append("\(entry.name)：\(error.localizedDescription)")
            }
        }
        return result
    }

    /// 脚本自己报「有新版本」时记下来，设置页据此显示一条可更新的提示。
    func noteUpdateAlert(id: String, payloadJSON: String) {
        var scripts = loadAll()
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        let payload = (try? JSONSerialization.jsonObject(with: Data(payloadJSON.utf8)))
            as? [String: Any]
        let version = (payload?["version"] as? String)
            ?? (payload?["version"] as? NSNumber)?.stringValue
        let note = (payload?["desc"] as? String) ?? (payload?["message"] as? String) ?? (payload?["note"] as? String)
        scripts[index].availableUpdateVersion = version
        scripts[index].availableUpdateNote = note
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try? writeMeta(scripts[index], in: directory)
        cachedScripts = scripts
    }

    func dismissUpdateAlert(id: String) {
        var scripts = loadAll()
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts[index].availableUpdateVersion = nil
        scripts[index].availableUpdateNote = nil
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try? writeMeta(scripts[index], in: directory)
        cachedScripts = scripts
    }

    func setEnabled(_ enabled: Bool, id: String) throws {
        var scripts = loadAll()
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { throw LXScriptStoreError.notFound }
        scripts[index].isEnabled = enabled
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try writeMeta(scripts[index], in: directory)
        cachedScripts = scripts
    }

    func remove(id: String) throws {
        var scripts = loadAll()
        guard scripts.contains(where: { $0.id == id }) else { throw LXScriptStoreError.notFound }
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try? fileManager.removeItem(at: directory)
        scripts.removeAll { $0.id == id }
        cachedScripts = scripts
    }

    func readScriptText(id: String) -> String? {
        let url = root.appendingPathComponent(id, isDirectory: true).appendingPathComponent("script.js")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return LXScriptImportPolicy.decodeUTF8(data)
    }

    func scriptInfo(id: String) -> LXScriptInfo? {
        guard let text = readScriptText(id: id) else { return nil }
        return LXScriptHeader.parse(text)
    }

    // MARK: - 磁盘

    private func readFromDisk() -> [LXStoredScript] {
        guard let children = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var scripts: [LXStoredScript] = []
        for child in children {
            let metaURL = child.appendingPathComponent("meta.json")
            guard let data = try? Data(contentsOf: metaURL),
                  let record = try? JSONDecoder().decode(LXStoredScript.self, from: data) else { continue }
            scripts.append(record)
        }
        return scripts.sorted { $0.importedAt > $1.importedAt }
    }

    private func writeMeta(_ record: LXStoredScript, in directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(record)
        try data.write(to: directory.appendingPathComponent("meta.json"), options: .atomic)
    }

    private func enforceNoBackup(on directory: URL) throws {
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}

/// 设置项。脚本本身放在 `LXScriptStore`，这里只放开关和搜索通道地址。
enum LXMusicSettings {
    static let qualityKey = "primuse.lxMusic.quality.v1"
    static let searchBaseURLKey = "primuse.lxMusic.searchBaseURL.v1"
    static let allowLocalNetworkKey = "primuse.lxMusic.allowLocalNetwork.v1"

    static var preferredQuality: LXMusicQuality {
        get {
            UserDefaults.standard.string(forKey: qualityKey)
                .flatMap(LXMusicQuality.init(rawValue:)) ?? .k320
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: qualityKey) }
    }

    static var searchBaseURL: String {
        get { UserDefaults.standard.string(forKey: searchBaseURLKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: searchBaseURLKey) }
    }

    static var allowLocalNetwork: Bool {
        get { UserDefaults.standard.bool(forKey: allowLocalNetworkKey) }
        set { UserDefaults.standard.set(newValue, forKey: allowLocalNetworkKey) }
    }

    static var httpPolicy: LXScriptHTTPPolicy {
        LXScriptHTTPPolicy(allowsLocalNetworkHost: allowLocalNetwork)
    }
}
