import SwiftUI
import SiftCore
import SiftTranscription

private enum CloudSettingsTab { case keys, models, usage }

struct SettingsCloud: View {
    @Environment(\.interfaceLanguage) private var language
    @State private var section: CloudSettingsTab = .keys

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 18) {
                SettingsTab(title: language.text("API 키", "API keys"), selected: section == .keys) { section = .keys }
                SettingsTab(title: language.text("기본 모델", "Default models"), selected: section == .models) { section = .models }
                SettingsTab(title: language.text("호출 한도", "Call limit"), selected: section == .usage) { section = .usage }
            }
            switch section {
            case .keys: ProviderKeys()
            case .models: CloudModelDefaults()
            case .usage: SettingsCloudUsage()
            }
        }
    }
}

private struct ProviderKeys: View {
    @Environment(\.interfaceLanguage) private var language
    @State private var provider: CloudProvider = .openAI

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection(title: language.text("제공업체", "Provider"),
                            detail: language.text("키를 저장하면 모델을 조회합니다. API 요약은 버튼을 누르거나 자동 요약을 켠 녹음이 끝나면 전사를 보냅니다. 오디오 전송은 별도로 확인합니다.",
                                                  "Saving a key fetches models. API summaries send the transcript on click or after recording if automatic summaries are on. Audio uploads require separate confirmation.")) {
                VStack(spacing: 2) {
                    ForEach(CloudProvider.allCases) { item in
                        SettingsChoice(title: item.displayName, detail: capabilities(item), selected: provider == item) {
                            provider = item
                        }
                    }
                }
            }
            Divider()
            ProviderKeyEditor(provider: provider).id(provider)
        }
    }

    private func capabilities(_ provider: CloudProvider) -> String {
        let kinds = Set(CloudCatalog.presets.filter { $0.provider == provider }.map(\.kind))
        var labels = [String]()
        if kinds.contains(.transcription) { labels.append(language.text("오디오 전사", "Audio transcription")) }
        if kinds.contains(.summary) { labels.append(language.text("텍스트 요약", "Text summaries")) }
        return labels.joined(separator: " · ")
    }
}

struct ProviderKeyEditor: View {
    @EnvironmentObject private var listing: ProviderModelListing
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    let provider: CloudProvider
    @State private var key = ""
    @State private var stored: Bool?
    @State private var error: String?
    @State private var confirmingRemoval = false
    @State private var needsConnection = false

    var body: some View {
        SettingsSection(title: language.text("\(provider.displayName) API 키", "\(provider.displayName) API key")) {
            HStack {
                SecureField(language.text("API 키 입력", "Enter API key"), text: $key)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(language.text("\(provider.displayName) API 키", "\(provider.displayName) API key"))
                    .onSubmit { if !cleanKey.isEmpty { save() } }
                Button(language.text("저장하고 모델 조회", "Save and fetch models"), action: save).disabled(cleanKey.isEmpty)
            }
            HStack(spacing: 10) {
                if needsConnection {
                    Label(language.text("키 연결 필요", "Key needs reconnecting"), systemImage: "key")
                        .font(SiftTypography.secondary).foregroundStyle(.secondary)
                } else if let stored {
                    Label(stored ? language.text("키체인에 저장됨", "Saved in Keychain") : language.text("저장된 키 없음", "No saved key"),
                          systemImage: stored ? "lock" : "key").font(SiftTypography.secondary).foregroundStyle(.secondary)
                }
                Link(language.text("키 발급", "Get a key"), destination: provider.keyURL)
                Spacer()
                if stored == true {
                    Button(language.text("키 삭제…", "Delete key…")) { confirmingRemoval = true }
                        .buttonStyle(.borderless)
                }
            }
            if needsConnection {
                Button(language.text("기존 키 연결", "Connect previous key")) {
                    do {
                        try SecureKeyStore.connectPreviousKey(provider: provider)
                        checkKey()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(ReaderButtonStyle())
            }
            if let error { Text(error).font(SiftTypography.secondary).textSelection(.enabled) }
            if case .loading = listing.status[provider] {
                ProgressView(language.text("모델 목록 조회 중…", "Fetching models…")).controlSize(.small)
            } else if case .loaded(let models) = listing.status[provider] {
                Text(provider == .deepgram
                    ? language.text("공개 목록에서 지원 모델 \(models.count)개를 확인했습니다.", "Found \(models.count) supported models in the public list.")
                    : language.text("이 키로 지원 모델 \(models.count)개를 확인했습니다.", "Found \(models.count) supported models for this key."))
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
            } else if case .failed = listing.status[provider] {
                Text(language.text("모델 목록 조회에 실패했습니다. 네트워크와 API 키 권한을 확인하세요.", "Could not fetch the model list. Check your connection and key permissions."))
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
            }
        }
        .onAppear { checkKey() }
        .onDisappear { key = "" }
        .alert(language.text("\(provider.displayName) 키를 삭제할까요?", "Delete the \(provider.displayName) key?"), isPresented: $confirmingRemoval) {
            Button(language.text("취소", "Cancel"), role: .cancel) {}
            Button(language.text("키 삭제", "Delete key"), role: .destructive, action: delete)
        }
    }

    private var cleanKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func checkKey() {
        needsConnection = false
        do { stored = try SecureKeyStore.load(provider: provider) != nil; error = nil }
        catch is KeyAccessError {
            stored = true
            needsConnection = true
            error = language.text("이전 버전에서 저장한 키는 한 번만 연결해 주세요. 새 키를 입력해도 됩니다.",
                                  "Reconnect a key saved by an earlier version once, or enter a new key.")
        }
        catch { stored = nil; self.error = error.localizedDescription }
    }

    private func save() {
        do {
            try SecureKeyStore.save(cleanKey, provider: provider)
            key = ""; stored = true; needsConnection = false; error = nil
            listing.refresh(provider, model: model)
        }
        catch { self.error = error.localizedDescription }
    }

    private func delete() {
        do { try SecureKeyStore.delete(provider: provider); listing.clear(provider); key = ""; stored = false; needsConnection = false; error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct CloudModelDefaults: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @State private var kind: CloudTaskKind = .transcription

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SettingsTab(title: language.text("오디오 전사", "Audio transcription"), selected: kind == .transcription) { kind = .transcription }
                SettingsTab(title: language.text("텍스트 요약", "Text summaries"), selected: kind == .summary) { kind = .summary }
            }
            SettingsProviderModels(kind: kind)
        }
    }
}

extension CloudPreset {
    func settingsDetail(in language: InterfaceLanguage) -> String {
        var details = [String]()
        if kind == .summary {
            details.append(language.text("요약 및 제목 생성", "Summary and title"))
        } else {
            if supportsSpeakers { details.append(language.text("화자 구분", "Speaker labels")) }
            if supportsTimestamps { details.append(language.text("타임스탬프", "Timestamps")) }
            if supportsReferences { details.append(language.text("자료 용어 참고", "Reference terms")) }
            if id == "sift-dual-pass" { details.append(language.text("오디오 두 번 전송", "Uploads audio twice")) }
        }
        if let deprecationDate { details.append(language.text("\(deprecationDate) 지원 종료 예정", "Retires \(deprecationDate)")) }
        return details.joined(separator: " · ")
    }
}
