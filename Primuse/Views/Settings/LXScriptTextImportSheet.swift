import SwiftUI

/// 脚本导入的两种文本通道：粘贴脚本正文、或给一个 http(s) 直链由 App 取回。
/// 文件通道在设置页用系统文档选择器完成，不经过这里。
enum LXScriptImportMode: String, Identifiable, CaseIterable {
    case paste
    case url

    var id: String { rawValue }

    var titleKey: LocalizedStringKey {
        switch self {
        case .paste: return "lx.import.paste.title"
        case .url: return "lx.import.url.title"
        }
    }
}

struct LXScriptTextImportSheet: View {
    let mode: LXScriptImportMode
    let onImport: (_ text: String, _ origin: String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var scriptText = ""
    @State private var linkText = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var isPaste: Bool { mode == .paste }

    private var canSubmit: Bool {
        guard !isWorking else { return false }
        return isPaste
            ? !scriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            : !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if isPaste {
                    Section {
                        TextEditor(text: $scriptText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 220)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    } footer: {
                        Text("lx.import.paste.footer")
                    }
                } else {
                    Section {
                        TextField("lx.import.url.placeholder", text: $linkText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    } header: {
                        Text("lx.import.url.title")
                    } footer: {
                        Text("lx.import.url.footer")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(verbatim: errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(mode.titleKey)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await submit() }
                    } label: {
                        if isWorking {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("lx.import.confirm")
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
        }
    }

    private func submit() async {
        errorMessage = nil
        if isPaste {
            onImport(scriptText, "paste")
            return
        }
        let raw = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            errorMessage = String(localized: "lx.import.url.invalid")
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let text = try await LXScriptLinkFetcher.fetchText(from: url)
            onImport(text, "url")
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 拉取脚本文本。这里只做一次 GET，不解析、不执行；校验统一交给导入策略。
enum LXScriptLinkFetcher {
    static func fetchText(from url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("text/plain, application/javascript;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession(configuration: configuration).data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LXScriptLinkFetchError.httpStatus(http.statusCode)
        }
        guard data.count <= LXScriptImportPolicy.maximumBytes else {
            throw LXScriptImportError.tooLarge(limit: LXScriptImportPolicy.maximumBytes)
        }
        guard let text = LXScriptImportPolicy.decodeUTF8(data) else {
            throw LXScriptImportError.notUTF8
        }
        return text
    }
}

enum LXScriptLinkFetchError: Error, LocalizedError {
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code): return String(
            format: String(localized: "lx.import.url.httpError"),
            code
        )
        }
    }
}
