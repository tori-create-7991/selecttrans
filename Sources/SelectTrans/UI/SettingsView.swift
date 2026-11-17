import AppKit
import SwiftUI
import KeyboardShortcuts

struct SettingsView: View {
    @StateObject private var loginItems = LoginItemController()
    @StateObject private var geminiModels = GeminiModelCatalog()
    @State private var translateModel = ModelStore.model(for: .translate)
    @State private var proofreadModel = ModelStore.model(for: .proofread)
    @State private var fastLiteralDisplay = TranslationPreferenceStore().isFastLiteralDisplayEnabled
    @State private var geminiKey = KeychainStore.get(.geminiAPIKey) ?? ""
    @State private var engine = TranslationEngineStore().selected
    @State private var modelPath = LocalModelStore().qwenModelURL?.path ?? "未設定"
    @State private var downloadPath = LocalModelStore().qwenDownloadDirectory?.path ?? QwenModelDownloader.defaultDownloadDirectory.path
    @State private var savedAt: Date?
    @State private var foundationModelStatus = "確認中…"
    @State private var qwenModelStatus = "確認中…"
    @StateObject private var qwenDownloader = QwenModelDownloader()

    var body: some View {
        ScrollView {
            settingsForm
        }
        .padding(20).frame(width: 520, height: 500)
        .onAppear(perform: loginItems.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            loginItems.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItems.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .translationSettingsDidOpen)) { _ in
            guard engine == .gemini else { return }
            Task { await geminiModels.refresh(apiKey: geminiKey) }
        }
        .task(id: engine == .gemini ? geminiKey : "") {
            guard engine == .gemini else { return }
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            await geminiModels.refresh(apiKey: geminiKey)
        }
        .task {
            await refreshFoundationModelStatus()
            await refreshQwenModelStatus()
        }
        .onChange(of: qwenDownloader.state) { _, _ in Task { await refreshQwenModelStatus() } }
    }

    private var settingsForm: some View {
        Form {
            Section("一般") {
                Toggle("ログイン時に起動", isOn: Binding(
                    get: { loginItems.isOn },
                    set: { loginItems.setEnabled($0) }
                ))
                Text("変更はすぐに反映されます。")
                    .font(.caption).foregroundStyle(.secondary)
                if loginItems.requiresApproval {
                    Text("macOSの承認待ちです。自動起動を有効にするには、システム設定でSelectTransを許可してください。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("ログイン項目の設定を開く", action: loginItems.openSystemSettings)
                }
                if loginItems.status == .notFound {
                    Text("ログイン項目を確認できません。SelectTrans.appから起動してください。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let message = loginItems.errorMessage {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
            }
            Section("ショートカット") {
                KeyboardShortcuts.Recorder("翻訳を起動:", name: .translate)
                KeyboardShortcuts.Recorder("スクショ翻訳:", name: .translateCapture)
            }
            Section("翻訳エンジン") {
                Picker("使用するエンジン:", selection: $engine) {
                    ForEach(TranslationEngineID.allCases) { Text($0.displayName).tag($0) }
                }
                Text(engine.usesNetworkForTranslation ? "Gemini翻訳はネットワークを使用します。" : "翻訳時はネットワークを使用しません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if engine == .gemini {
                Section("Gemini") {
                    SecureField("API Key", text: $geminiKey)
                    Picker("翻訳:", selection: $translateModel) {
                        ForEach(geminiModelOptions, id: \.self) { Text(geminiModelLabel($0)).tag($0) }
                    }
                    Picker("添削:", selection: $proofreadModel) {
                        ForEach(geminiModelOptions, id: \.self) { Text(geminiModelLabel($0)).tag($0) }
                    }
                    HStack {
                        Button("モデル一覧を更新") {
                            Task { await geminiModels.refresh(apiKey: geminiKey, force: true) }
                        }
                        .disabled(geminiModels.isLoading || geminiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if geminiModels.isLoading { ProgressView().controlSize(.small) }
                    }
                    Text("設定画面を開くと、選択できるモデルの一覧を自動更新します。")
                        .font(.caption).foregroundStyle(.secondary)
                    if geminiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("APIキーを入力すると、利用可能なモデルを取得します。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let updatedAt = geminiModels.updatedAt {
                        Text("\(geminiModels.modelIDs.count)件のモデル・更新 \(updatedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let message = geminiModels.errorMessage {
                        Text(message).font(.caption).foregroundStyle(.red)
                        if !geminiModels.modelIDs.isEmpty {
                            Text("前回取得した一覧を表示しています。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("翻訳の表示") {
                Toggle("直訳を先に表示", isOn: $fastLiteralDisplay)
                Text("ONでは直訳を先に表示し、その後に解説を追記します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if engine == .qwenMLX {
                Section("Qwen 1.5B MLX") {
                    Text("約869MB。ダウンロード時だけHugging Faceへ接続し、翻訳時は完全にローカルです。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("ダウンロード先: \(downloadPath)").font(.caption).textSelection(.enabled)
                    Text(modelPath).font(.caption).textSelection(.enabled)
                    Text(qwenModelStatus).font(.caption)
                        .foregroundStyle(qwenModelStatus == "利用できます" ? .green : .secondary)
                    HStack {
                        Button("Qwenをダウンロード") { qwenDownloader.download() }
                            .disabled(qwenIsDownloading)
                        Button("フォルダを選択", action: chooseModelFolder)
                            .disabled(qwenIsDownloading)
                    }
                    Button("ダウンロード先を選択", action: chooseDownloadDirectory)
                        .disabled(qwenIsDownloading)
                    downloadState
                }
            }
            if engine == .foundationModels {
                Section("Apple Foundation Models") {
                    Text("Apple Intelligenceが有効で、システムモデルの準備完了時に利用できます。翻訳は端末上で実行します。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(foundationModelStatus).font(.caption)
                        .foregroundStyle(foundationModelStatus == "利用できます" ? .green : .secondary)
                }
            }
            Section("履歴") {
                Text("翻訳履歴は端末のApplication Support内にMarkdownで保存されます。Notionには送信しません。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("履歴フォルダを開く", action: openHistoryFolder)
            }
            HStack {
                Spacer()
                if savedAt != nil { Text("保存しました").font(.caption).foregroundStyle(.green) }
                Button("保存", action: save).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var geminiModelOptions: [String] {
        geminiModels.options(including: [translateModel, proofreadModel])
    }

    private func geminiModelLabel(_ id: String) -> String {
        if geminiModels.updatedAt != nil, !geminiModels.modelIDs.contains(id) {
            return "\(id)（保存済み・一覧外）"
        }
        return id
    }

    @ViewBuilder private var downloadState: some View {
        switch qwenDownloader.state {
        case .idle: EmptyView()
        case .downloading(let file, let index, let total):
            ProgressView("ダウンロード中 (\(index)/\(total)): \(file)")
                .controlSize(.small)
        case .ready: Text("Qwenモデルを準備しました。保存を押して有効化してください。").font(.caption).foregroundStyle(.green)
        case .failed(let message): Text(message).font(.caption).foregroundStyle(.red)
        }
    }

    private func chooseModelFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? LocalModelStore().setQwenModelURL(url)
        modelPath = url.path
        Task { await refreshQwenModelStatus() }
    }

    private func chooseDownloadDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.message = "Qwenモデルを保存する親フォルダを選択してください"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? LocalModelStore().setQwenDownloadDirectory(url)
        downloadPath = url.path
    }

    private var qwenIsDownloading: Bool {
        if case .downloading = qwenDownloader.state { return true }
        return false
    }

    private func openHistoryFolder() {
        let directory = MarkdownHistoryStore.defaultDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    private func save() {
        ModelStore.set(translateModel, for: .translate); ModelStore.set(proofreadModel, for: .proofread)
        TranslationEngineStore().selected = engine
        TranslationPreferenceStore().isFastLiteralDisplayEnabled = fastLiteralDisplay
        KeychainStore.set(geminiKey, for: .geminiAPIKey)
        modelPath = LocalModelStore().qwenModelURL?.path ?? "未設定"; savedAt = Date()
    }

    private func refreshFoundationModelStatus() async {
        let availability = await FoundationModelsTranslationEngine().availability()
        foundationModelStatus = availability.isAvailable ? "利用できます" : (availability.reason ?? "利用できません")
    }

    private func refreshQwenModelStatus() async {
        let availability = await QwenMLXTranslationEngine().availability()
        qwenModelStatus = availability.isAvailable ? "利用できます" : (availability.reason ?? "利用できません")
    }
}

extension Notification.Name {
    static let translationSettingsDidOpen = Notification.Name("SelectTrans.translationSettingsDidOpen")
}
