import SwiftUI
import SiftCore
import SiftTranscription

@MainActor
final class ProviderModelListing: ObservableObject {
    enum Status {
        case loading, missingKey, failed
        case loaded([CloudPreset])
    }
    @Published private(set) var status: [CloudProvider: Status] = [:]
    private var tasks: [CloudProvider: Task<Void, Never>] = [:]
    private var tokens: [CloudProvider: UUID] = [:]
    private let fetch: @Sendable (CloudProvider, String?) async throws -> [CloudPreset]

    init(fetch: @escaping @Sendable (CloudProvider, String?) async throws -> [CloudPreset] = {
        try await ProviderModelDiscovery.available(provider: $0, apiKey: $1)
    }) {
        self.fetch = fetch
    }

    func clear(_ provider: CloudProvider) {
        tasks.removeValue(forKey: provider)?.cancel()
        tokens[provider] = nil
        status[provider] = nil
    }

    @discardableResult
    func refresh(_ provider: CloudProvider, model: WorkspaceModel) -> Task<Void, Never> {
        clear(provider)
        let token = UUID()
        tokens[provider] = token
        status[provider] = .loading
        let task = Task {
            defer { if tokens[provider] == token { tasks[provider] = nil } }
            guard !Task.isCancelled, tokens[provider] == token else { return }
            do {
                let key = provider == .deepgram ? nil : try model.providerKeyLoader(provider)
                if provider != .deepgram && (key?.isEmpty ?? true) { status[provider] = .missingKey; return }
                let models = try await fetch(provider, key)
                guard tokens[provider] == token else { return }
                status[provider] = .loaded(models)
            } catch {
                if tokens[provider] == token { status[provider] = .failed }
            }
        }
        tasks[provider] = task
        return task
    }
}

struct SettingsProviderModels: View {
    @EnvironmentObject private var model: WorkspaceModel
    @EnvironmentObject private var listing: ProviderModelListing
    @Environment(\.interfaceLanguage) private var language
    @State private var browsing: CloudProvider?
    @State private var editingKey = false
    let kind: CloudTaskKind

    private var selectedID: String { kind == .summary ? model.preferences.cloud.summaryPresetID : model.preferences.cloud.transcriptionPresetID }
    private var providers: [CloudProvider] { CloudProvider.allCases.filter { provider in CloudCatalog.presets(for: kind).contains { $0.provider == provider } } }
    private var provider: CloudProvider {
        if let browsing, providers.contains(browsing) { return browsing }
        return CloudCatalog.preset(id: selectedID)?.provider ?? .openAI
    }
    private var choices: [CloudPreset] {
        if case let .loaded(items) = listing.status[provider] { return items.filter { $0.kind == kind } }
        return CloudCatalog.presets(for: kind).filter { $0.provider == provider }
    }
    private var isLoading: Bool { if case .loading = listing.status[provider] { return true }; return false }

    var body: some View {
        SettingsSection(title: language.text("제공업체와 모델", "Provider and model")) {
            HStack(spacing: 14) {
                ForEach(providers) { item in
                    SettingsTab(title: item.displayName, selected: provider == item) { browsing = item }
                }
            }
            HStack {
                Button { listing.refresh(provider, model: model) } label: {
                    Label(language.text("모델 목록 조회", "Fetch models"), systemImage: "arrow.clockwise")
                }.buttonStyle(ReaderButtonStyle()).disabled(isLoading)
                Button(language.text("API 키 관리", "Manage API key")) { editingKey = true }.buttonStyle(ReaderButtonStyle())
                if isLoading { ProgressView().controlSize(.small) }
            }
            Text(statusText).font(SiftTypography.secondary).foregroundStyle(.secondary)
            ForEach(choices) { preset in
                SettingsChoice(title: preset.displayName,
                               detail: (preset.isRecommendedForProvider ? language.text("추천 · ", "Recommended · ") : "") + preset.settingsDetail(in: language),
                               selected: selectedID == preset.id) {
                    if kind == .summary { model.preferences.cloud.summaryPresetID = preset.id }
                    else { model.preferences.cloud.transcriptionPresetID = preset.id }
                }
            }
            if case .loaded = listing.status[provider], let saved = CloudCatalog.preset(id: selectedID),
               saved.provider == provider, !choices.contains(saved) {
                Text(language.text("저장한 \(saved.displayName) 모델이 조회 목록에 없습니다. 다른 모델을 선택할 수 있습니다.", "Your saved model, \(saved.displayName), was absent from this list. You can select a different model."))
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $editingKey) {
            VStack(alignment: .leading, spacing: 20) {
                ProviderKeyEditor(provider: provider)
                HStack { Spacer(); Button(language.text("완료", "Done")) { editingKey = false }.keyboardShortcut(.cancelAction) }
            }.padding(24).frame(width: 530)
                .siftInterfaceLanguage(language)
        }
    }

    private var statusText: String {
        switch listing.status[provider] {
        case .loaded where choices.isEmpty: language.text("이 작업에 사용할 수 있는 Sift 지원 모델이 조회되지 않았습니다.", "The provider returned no Sift-supported models for this task.")
        case .loaded: provider == .deepgram
            ? language.text("Deepgram의 공개 목록에서 Sift가 지원하는 모델입니다.", "Sift-supported models from Deepgram’s public list.")
            : language.text("이 키로 조회한 목록에서 Sift가 지원하는 모델입니다.", "Sift-supported models returned for this key.")
        case .missingKey: language.text("모델을 조회하려면 API 키를 먼저 저장하세요.", "Save an API key to fetch your model list.")
        case .failed: language.text("모델 목록을 조회할 수 없습니다. 네트워크와 API 키 권한을 확인하고 다시 시도하세요.", "Could not fetch models. Check your connection and key permissions, then retry.")
        case .loading: language.text("모델 목록을 확인하는 중…", "Checking model availability…")
        case nil: language.text("Sift의 지원 목록입니다. 조회하면 제공업체가 반환한 모델만 표시합니다.", "Sift’s supported presets. Fetch models to show only those returned by the provider.")
        }
    }
}
