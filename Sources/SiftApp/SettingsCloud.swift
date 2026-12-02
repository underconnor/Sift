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
                SettingsTab(title: language.text("예산과 사용량", "Budget & usage"), selected: section == .usage) { section = .usage }
            }
            switch section {
            case .keys: ProviderKeys()
            case .models: CloudModelDefaults()
            case .usage: SettingsCloudBudget()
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
                            detail: language.text("녹음 문서에서 전송을 승인할 때만 API를 사용합니다. 사용할 업체의 키를 추가하세요.",
                                                  "Add a key for a provider you want to use. Each transfer requires your approval in the recording.")) {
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

private struct ProviderKeyEditor: View {
    @Environment(\.interfaceLanguage) private var language
    let provider: CloudProvider
    @State private var key = ""
    @State private var stored: Bool?
    @State private var error: String?
    @State private var confirmingRemoval = false

    var body: some View {
        SettingsSection(title: language.text("\(provider.displayName) API 키", "\(provider.displayName) API key")) {
            HStack {
                SecureField(language.text("API 키 입력", "Enter API key"), text: $key)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(language.text("\(provider.displayName) API 키", "\(provider.displayName) API key"))
                    .onSubmit { if !cleanKey.isEmpty { save() } }
                Button(language.text("키 저장", "Save key"), action: save).disabled(cleanKey.isEmpty)
            }
            HStack(spacing: 10) {
                if let stored {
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
            if let error { Text(error).font(SiftTypography.secondary).textSelection(.enabled) }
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
        do { stored = try SecureKeyStore.contains(provider: provider); error = nil }
        catch { stored = nil; self.error = error.localizedDescription }
    }

    private func save() {
        do { try SecureKeyStore.save(cleanKey, provider: provider); key = ""; stored = true; error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func delete() {
        do { try SecureKeyStore.delete(provider: provider); key = ""; stored = false; error = nil }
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
            ForEach(CloudProvider.allCases) { provider in
                let presets = CloudCatalog.presets(for: kind).filter { $0.provider == provider }
                if let first = presets.first {
                    SettingsSection(title: provider.displayName) {
                        VStack(spacing: 2) {
                            ForEach(presets) { preset in
                                SettingsChoice(title: preset.displayName,
                                               detail: preset.settingsDetail(in: language),
                                               selected: preset.id == selectedID) {
                                    if kind == .transcription { model.preferences.cloud.transcriptionPresetID = preset.id }
                                    else { model.preferences.cloud.summaryPresetID = preset.id }
                                }
                            }
                        }
                        Link(language.text("공식 요금표", "Provider pricing"), destination: first.pricingURL)
                            .font(SiftTypography.secondary)
                    }
                }
            }
        }
    }

    private var selectedID: String {
        kind == .transcription ? model.preferences.cloud.transcriptionPresetID : model.preferences.cloud.summaryPresetID
    }
}

extension CloudPreset {
    func settingsDetail(in language: InterfaceLanguage) -> String {
        let usd: (Double) -> String = { $0.formatted(.currency(code: "USD").precision(.fractionLength(2...5)).locale(language.locale)) }
        var details = [String]()
        if kind == .summary {
            details.append(language.text("100만 토큰당 입력 \(usd(inputRate)) · 출력 \(usd(outputRate))",
                                         "\(usd(inputRate)) input · \(usd(outputRate)) output per million tokens"))
        } else {
            details.append(language.text("분당 \(usd(minuteRate))", "\(usd(minuteRate))/min"))
            if supportsSpeakers { details.append(language.text("화자 구분", "Speaker labels")) }
            if supportsTimestamps { details.append(language.text("타임스탬프", "Timestamps")) }
            if supportsReferences { details.append(language.text("자료 용어 참고", "Reference terms")) }
            if id == "sift-dual-pass" { details.append(language.text("오디오 두 번 전송", "Uploads audio twice")) }
            if provider == .deepgram {
                details.append(language.text("모델 개선 참여 여부에 따라 요금이 달라질 수 있음", "Rate varies with model improvement opt-in"))
            }
        }
        if let deprecationDate { details.append(language.text("\(deprecationDate) 지원 종료 예정", "Retires \(deprecationDate)")) }
        return details.joined(separator: " · ")
    }
}
