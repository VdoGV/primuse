import SwiftUI
import UniformTypeIdentifiers
import PrimuseKit

/// 洛雪音源的设置页：脚本管理（文件 / 粘贴 / 链接三种导入）、音质、搜索通道。
/// 仓库不随包携带脚本，这一页只负责装用户自己的脚本。
struct LXMusicSettingsView: View {
    @Environment(SourcesStore.self) private var sourceStore

    @State private var summaries: [LXScriptSummary] = []
    @State private var isLoading = true
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var showsFileImporter = false
    @State private var textImportMode: LXScriptImportMode?

    @AppStorage(LXMusicSettings.qualityKey) private var qualityRaw = LXMusicQuality.k320.rawValue
    @AppStorage(LXMusicSettings.searchBaseURLKey) private var searchBaseURL = ""
    @AppStorage(LXMusicSettings.allowLocalNetworkKey) private var allowsLocalNetwork = false

    /// 洛雪脚本是 `.js` 文本；有的浏览器下载后会落成 `.txt`，一并放开。
    private static var importableTypes: [UTType] {
        var types: [UTType] = [.plainText, .text]
        if let js = UTType(filenameExtension: "js") { types.insert(js, at: 0) }
        return types
    }

    private var qualityBinding: Binding<LXMusicQuality> {
        Binding(
            get: { LXMusicQuality(rawValue: qualityRaw) ?? .k320 },
            set: { qualityRaw = $0.rawValue }
        )
    }

    var body: some View {
        Form {
            scriptsSection
            playbackSection
            searchSection
            disclosureSection
        }
        .navigationTitle("lx.settings.title")
        .toolbarTitleDisplayMode(.inlineLarge)
        .task {
            LXMusicSourceProvisioner.ensure(in: sourceStore)
            await reload()
        }
        .fileImporter(
            isPresented: $showsFileImporter,
            allowedContentTypes: Self.importableTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                Task { await importFiles(at: urls) }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .sheet(item: $textImportMode) { mode in
            LXScriptTextImportSheet(mode: mode) { text, origin in
                textImportMode = nil
                Task { await importScript(text: text, origin: origin) }
            }
        }
        .alert("lx.settings.error.title", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("ok") { errorMessage = nil }
        } message: {
            Text(verbatim: errorMessage ?? "")
        }
        .alert("lx.settings.notice.title", isPresented: Binding(
            get: { noticeMessage != nil },
            set: { if !$0 { noticeMessage = nil } }
        )) {
            Button("ok") { noticeMessage = nil }
        } message: {
            Text(verbatim: noticeMessage ?? "")
        }
    }

    // MARK: - 脚本

    private var scriptsSection: some View {
        Section {
            if isLoading {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("lx.settings.loading")
                        .foregroundStyle(.secondary)
                }
            } else if summaries.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("lx.settings.empty")
                        .font(.subheadline)
                    Text("lx.settings.empty.hint")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(summaries) { summary in
                    scriptRow(summary)
                }
            }

            Button {
                showsFileImporter = true
            } label: {
                Label("lx.settings.import.file", systemImage: "doc.badge.plus")
            }
            .disabled(isWorking)

            Button {
                textImportMode = .paste
            } label: {
                Label("lx.settings.import.paste", systemImage: "doc.on.clipboard")
            }
            .disabled(isWorking)

            Button {
                textImportMode = .url
            } label: {
                Label("lx.settings.import.url", systemImage: "link.badge.plus")
            }
            .disabled(isWorking)
        } header: {
            Text("lx.settings.scripts")
        } footer: {
            Text("lx.settings.scripts.footer")
        }
    }

    private func scriptRow(_ summary: LXScriptSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: summary.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                if let version = summary.version, !version.isEmpty {
                    Text(verbatim: "v\(version)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Toggle("", isOn: Binding(
                    get: { summary.isEnabled },
                    set: { value in Task { await setEnabled(value, id: summary.id) } }
                ))
                .labelsHidden()
                .disabled(isWorking)
            }

            let meta = scriptMetaText(summary)
            if !meta.isEmpty {
                Text(verbatim: meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if let update = summary.availableUpdateVersion {
                HStack(spacing: 8) {
                    Label(
                        String(format: String(localized: "lx.settings.update.badge"), update),
                        systemImage: "arrow.up.circle.fill"
                    )
                    .font(.caption2)
                    .foregroundStyle(.tint)
                    .labelStyle(.titleAndIcon)
                    if let note = summary.availableUpdateNote, !note.isEmpty {
                        Text(verbatim: note)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let homepage = summary.homepage, let url = URL(string: homepage) {
                        Link("lx.settings.update.open", destination: url)
                            .font(.caption2)
                    }
                    Button("lx.settings.update.ignore") {
                        Task { await dismissUpdate(summary) }
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                }
            }

            if !summary.providers.isEmpty {
                Text(verbatim: summary.providers.map { $0.rawValue }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(PMColor.textMuted)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button(role: .destructive) {
                Task { await remove(summary) }
            } label: {
                Label("lx.settings.script.delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task { await remove(summary) }
            } label: {
                Label("delete", systemImage: "trash")
            }
        }
    }

    private func scriptMetaText(_ summary: LXScriptSummary) -> String {
        var parts: [String] = []
        if let author = summary.author?.trimmingCharacters(in: .whitespaces), !author.isEmpty {
            parts.append(author)
        }
        if let quality = summary.qualities.first {
            parts.append(quality.label)
        }
        if let host = summary.hintedHosts.first {
            parts.append(host)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 播放与搜索

    private var playbackSection: some View {
        Section {
            Picker("lx.settings.quality", selection: qualityBinding) {
                ForEach(LXMusicQuality.allCases, id: \.self) { quality in
                    Text(verbatim: quality.label).tag(quality)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text("lx.settings.playback")
        } footer: {
            Text("lx.settings.quality.footer")
        }
    }

    private var searchSection: some View {
        Section {
            TextField("lx.settings.search.placeholder", text: $searchBaseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Toggle("lx.settings.localNetwork", isOn: $allowsLocalNetwork)
        } header: {
            Text("lx.settings.search")
        } footer: {
            Text("lx.settings.search.footer")
        }
    }

    private var disclosureSection: some View {
        Section {
            Text("lx.settings.disclaimer")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 动作

    private func reload() async {
        isLoading = true
        summaries = await LXMusicService.shared.scriptSummaries()
        isLoading = false
    }

    private func refreshAfterChange() async {
        await LXMusicService.shared.invalidate()
        summaries = await LXMusicService.shared.scriptSummaries()
    }

    private func importFile(at url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard let text = LXScriptImportPolicy.decodeUTF8(data) else {
                throw LXScriptImportError.notUTF8
            }
            await performImport(text: text, origin: "file")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importFiles(at urls: [URL]) async {
        var entries: [LXScriptImportEntry] = []
        var unreadable: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let name = url.deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf: url),
                  let text = LXScriptImportPolicy.decodeUTF8(data) else {
                unreadable.append(name)
                continue
            }
            entries.append(LXScriptImportEntry(name: name, text: text))
        }
        guard !entries.isEmpty else {
            errorMessage = unreadable.isEmpty
                ? String(localized: "lx.settings.batch.empty")
                : unreadable.joined(separator: "、")
            return
        }
        await performBatch(entries: entries, unreadable: unreadable)
    }

    private func importScript(text: String, origin: String) async {
        await performImport(text: text, origin: origin)
    }

    /// 批量导入：同名的当更新，听起来和单独导入一样，只是把结果合成一句话。
    private func performBatch(
        entries: [LXScriptImportEntry],
        unreadable: [String] = []
    ) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let result = await LXScriptStore.shared.importScripts(entries: entries, origin: "file")
        LXMusicSourceProvisioner.ensure(in: sourceStore)
        await refreshAfterChange()
        var failures = result.failures
        failures.append(contentsOf: unreadable)
        var message = String(
            format: String(localized: "lx.settings.batch.summary"),
            result.imported.count,
            result.updated.count,
            failures.count
        )
        if !failures.isEmpty {
            message += "\n" + failures.prefix(3).joined(separator: "\n")
        }
        if result.imported.isEmpty && result.updated.isEmpty {
            errorMessage = message
        } else {
            noticeMessage = message
        }
    }

    private func dismissUpdate(_ summary: LXScriptSummary) async {
        await LXScriptStore.shared.dismissUpdateAlert(id: summary.id)
        await refreshAfterChange()
    }

    private func performImport(text: String, origin: String) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let record = try await LXScriptStore.shared.importScript(text: text, origin: origin)
            LXMusicSourceProvisioner.ensure(in: sourceStore)
            await refreshAfterChange()
            noticeMessage = String(
                format: String(localized: "lx.settings.imported"),
                record.name
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func setEnabled(_ enabled: Bool, id: String) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await LXScriptStore.shared.setEnabled(enabled, id: id)
            await refreshAfterChange()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ summary: LXScriptSummary) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await LXScriptStore.shared.remove(id: summary.id)
            await refreshAfterChange()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
