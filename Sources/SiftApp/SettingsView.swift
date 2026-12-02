import SwiftUI
import SiftCore
import SiftTranscription
import SiftSummary
import SiftSpeakers

let transcriptionModels: [(id: String, title: String, description: String)] = [
    ("sift-dual-pass", "정밀 검토 · 화자 + 용어", "화자 전사 + GPT Transcribe 재검토 · 오디오를 두 번 전송"),
    ("gpt-transcribe", "최신 전사 · 용어 참고", "GPT Transcribe · 문맥 지원, 구간 단위 시간, 화자 분리 없음"),
    ("gpt-4o-transcribe-diarize", "고품질 · 화자 분리", "GPT-4o Transcribe Diarize · 화자와 타임스탬프"),
    ("gpt-4o-transcribe", "고품질 · 문맥 반영", "GPT-4o Transcribe · 자료의 전문 용어 참고"),
    ("gpt-4o-mini-transcribe", "빠르고 경제적으로", "GPT-4o Mini Transcribe · 문맥 반영"),
    ("whisper-1", "Whisper", "Whisper · 구간별 타임스탬프")
]

enum SettingsPage: String, CaseIterable {
    static let defaultsKey = "sift.settings.page"
    case recording = "녹음", models = "전사 모델", summary = "요약", storage = "저장 공간", connections = "외부 연결"
    var symbol: String {
        switch self {
        case .recording: return "mic"
        case .models: return "waveform"
        case .summary: return "text.alignleft"
        case .storage: return "internaldrive"
        case .connections: return "link"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @AppStorage(SettingsPage.defaultsKey) private var page: SettingsPage = .recording
    @State private var key = ""
    @State private var keyMessage: String?

    private var catalog: [LocalModelDescriptor] { LocalModelDescriptor.catalog }
    private var selectedSummary: LocalSummaryModel {
        LocalSummaryModel(rawValue: model.preferences.summaryModelID) ?? .recommended
    }
    private var automatic: Bool {
        if case .automatic = model.preferences.modelSelection { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsPage.allCases, id: \.self, selection: Binding<SettingsPage?>(get: { page }, set: { if let value = $0 { page = value } })) { item in
                Label(item.rawValue, systemImage: item.symbol).labelStyle(SidebarLabelStyle()).font(SiftTypography.sidebar).tag(item)
            }.listStyle(.sidebar).frame(width: 150)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(page.rawValue).font(.system(size: 19, weight: .semibold))
                    .padding(.horizontal, 28).padding(.top, 24)
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if let error = model.errorMessage {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .font(.callout).textSelection(.enabled)
                                Spacer(minLength: 6)
                                Button("닫기") { model.errorMessage = nil }
                                    .buttonStyle(.borderless).accessibilityLabel("오류 안내 닫기")
                            }
                        }
                        switch page {
                        case .recording: recording
                        case .models: models
                        case .summary: summary
                        case .storage: storage
                        case .connections: connections
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28).padding(.vertical, 20)
                }
            }
        }
        .tint(.primary).toggleStyle(SettingsSwitchStyle()).labeledContentStyle(SettingsValueStyle())
        .onChange(of: page, initial: true) { _, new in
            if new == .connections { model.keyConfigured = (try? SecureKeyStore.load())?.isEmpty == false }
            else { key = ""; keyMessage = nil }
        }
    }

    private var recording: some View {
        PreferencesSection {
            Picker("오디오 입력", selection: $model.preferences.captureSource) {
                Text("마이크").tag(AudioSource.microphone)
                Text("시스템 오디오").tag(AudioSource.system)
                Text("마이크와 시스템 오디오").tag(AudioSource.mixed)
            }
            Picker("전사 언어", selection: $model.preferences.language) {
                Text("한국어").tag(LocalLanguage.ko)
                Text("English").tag(LocalLanguage.en)
                Text("한국어와 English · 자동 감지").tag(LocalLanguage.mixed)
                Text("자동 감지").tag(LocalLanguage.auto)
            }
        } footer: {
            Text("새 녹음은 이 설정으로 바로 시작합니다. 실시간 전사 모델은 이 Mac에서 실행됩니다.")
        }
    }

    private var models: some View {
        Group {
            PreferencesSection("모델 선택") {
                Toggle("이 Mac에 맞게 선택", isOn: Binding(get: { automatic }, set: { enabled in
                    if enabled { model.preferences.modelSelection = .automatic }
                    else if let id = model.selectedLocalModel?.id ?? model.recommendedLocalModel?.id ?? catalog.first?.id { model.preferences.modelSelection = .manual(id: id) }
                }))
                if automatic {
                    qualityControl
                } else {
                    Picker("수동 모델", selection: Binding(get: {
                        if case .manual(let id) = model.preferences.modelSelection { return id }
                        return ""
                    }, set: { model.preferences.modelSelection = .manual(id: $0) })) {
                        if case .manual(let id) = model.preferences.modelSelection, !catalog.contains(where: { $0.id == id }) {
                            Text("이전 선택 · \(id)").tag(id)
                        }
                        ForEach(catalog, id: \.id) { Text($0.displayName).tag($0.id) }
                    }
                }
                if let recommended = model.recommendedLocalModel {
                    LabeledContent("이 Mac의 권장 모델", value: recommended.displayName)
                    LabeledContent("기기 메모리", value: "\(model.hardwareProfile.memoryGiB) GiB")
                }
            }.disabled(model.localDownloadProgress != nil)
            PreferencesSection("선택한 모델") {
                if let selected = model.selectedLocalModel {
                    DownloadModelRow(title: selected.displayName, bytes: selected.downloadSizeBytes, installed: model.localModelInstalled,
                                     progress: model.localDownloadProgress, download: { model.downloadLocalModel() }, cancel: { model.cancelLocalDownload() })
                } else {
                    Text("사용 가능한 모델을 선택하세요.").foregroundStyle(.secondary)
                }
                if !model.localModelStatus.isEmpty { Text(model.localModelStatus).font(.caption).foregroundStyle(.secondary) }
            }
            PreferencesSection {
                Toggle("녹음 후 화자 구분", isOn: $model.preferences.diarizationEnabled)
                DownloadModelRow(title: "SpeakerKit", bytes: LocalSpeakerService.downloadBytes, installed: model.speakerModelInstalled,
                                 progress: model.speakerDownloadProgress, download: { model.downloadSpeakerModel() }, cancel: { model.cancelSpeakerDownload() })
            } footer: {
                Text("목소리가 비슷한 구간을 추정해 묶습니다. 전사에서 화자 이름을 수정할 수 있습니다.")
            }
        }
    }

    @ViewBuilder
    private var qualityControl: some View {
        let choices = distinctQualityChoices
        if choices.count > 1 {
            let selected = choices.firstIndex { $0.model.id == model.recommendedLocalModel?.id } ?? 0
            VStack(alignment: .leading, spacing: 6) {
                Text("전사 우선순위").font(.callout)
                Slider(value: Binding(
                    get: { Double(selected) },
                    set: { value in
                        let index = Int(value.rounded())
                        if choices.indices.contains(index) { model.preferences.quality = choices[index].quality }
                    }
                ), in: 0...Double(choices.count - 1), step: 1)
                .labelsHidden().frame(maxWidth: .infinity)
                .accessibilityLabel("전사 우선순위")
                .accessibilityValue("\(qualityLabel(selected, count: choices.count)), \(choices[selected].model.displayName)")
                HStack(spacing: 0) {
                    ForEach(choices.indices, id: \.self) { index in
                        if index > 0 { Spacer() }
                        Text(qualityLabel(index, count: choices.count))
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var distinctQualityChoices: [(quality: LocalQuality, model: LocalModelDescriptor)] {
        var modelIDs = Set<String>()
        return LocalQuality.allCases.compactMap { quality in
            var candidate = model.preferences
            candidate.quality = quality
            guard let recommended = candidate.recommendedModel(hardware: model.hardwareProfile),
                  modelIDs.insert(recommended.id).inserted else { return nil }
            return (quality, recommended)
        }
    }

    private func qualityLabel(_ index: Int, count: Int) -> String {
        if index == 0 { return "속도 우선" }
        return index == count - 1 ? "정확도 우선" : "균형"
    }

    private var summary: some View {
        Group {
            PreferencesSection {
                Toggle("자동 요약 사용", isOn: $model.preferences.autoSummary)
                Toggle("녹음 종료 직후 실행", isOn: $model.preferences.summaryAfterStop)
                    .disabled(!model.preferences.autoSummary)
                Toggle("생성한 제목 적용", isOn: $model.preferences.autoTitle)
            } footer: {
                Text(model.preferences.shouldSummarizeAfterStop ? "녹음을 저장한 뒤 요약합니다. 직접 편집한 제목은 유지됩니다." : "녹음 문서에서 요약 생성을 눌러 실행합니다. 직접 편집한 제목은 유지됩니다.")
            }
            PreferencesSection("요약 모델") {
                Picker("로컬 모델", selection: $model.preferences.summaryModelID) {
                    Text("자동 · \(summaryLabel(.recommended))").tag("automatic")
                    ForEach(LocalSummaryModel.allCases, id: \.self) { item in
                        Text(summaryLabel(item)).tag(item.rawValue)
                    }
                }.disabled(model.summaryDownloadProgress != nil)
                DownloadModelRow(title: summaryLabel(selectedSummary), bytes: selectedSummary.downloadBytes, installed: model.summaryModelInstalled,
                                 progress: model.summaryDownloadProgress, download: { model.downloadSummaryModel() }, cancel: { model.cancelSummaryDownload() })
            }
        }
    }

    private func summaryLabel(_ model: LocalSummaryModel) -> String {
        model == .compact ? "\(model.displayName) · 핵심 발췌" : model.displayName
    }

    private var storage: some View {
        PreferencesSection("로컬 라이브러리") {
            LabeledContent("녹음", value: "\(model.documents.count)개")
            if let root = model.store?.rootURL {
                Text(root.path(percentEncoded: false)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Button("Finder에서 열기") { NSWorkspace.shared.open(root) }
            }
        }
    }

    private var connections: some View {
        Group {
            PreferencesSection("OpenAI") {
                SecureField("OpenAI API 키", text: $key)
                HStack {
                    Text(model.keyConfigured ? "키체인에 저장됨" : "저장된 키 없음").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if model.keyConfigured {
                        Button("삭제") {
                            do { try SecureKeyStore.delete(); model.keyConfigured = false; keyMessage = "키를 삭제했습니다." }
                            catch { keyMessage = error.localizedDescription }
                        }
                    }
                    Button("저장") {
                        do {
                            try SecureKeyStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
                            key = ""; model.keyConfigured = true; keyMessage = "키를 저장했습니다."
                        } catch { keyMessage = error.localizedDescription }
                    }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Picker("클라우드 전사 기본값", selection: $model.defaultModel) {
                    ForEach(transcriptionModels, id: \.id) { Text($0.title).tag($0.id) }
                }.onChange(of: model.defaultModel) { _, value in UserDefaults.standard.set(value, forKey: "transcriptionModel") }
                if let keyMessage { Text(keyMessage).font(.caption).foregroundStyle(.secondary) }
            } footer: {
                Text("녹음 문서에서 외부 전송을 확인한 경우에만 사용됩니다. API 사용 요금이 발생합니다.")
            }
            PreferencesSection {
                Link(destination: URL(string: "https://github.com/underconnor/Sift/blob/main/docs/mcp.md")!) {
                    Text("MCP 연결 안내").underline()
                }.buttonStyle(.plain).foregroundStyle(.primary)
            }
        }
    }
}

private struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 16)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

private struct SettingsValueStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 16)
            configuration.content.foregroundStyle(.secondary)
        }
    }
}

private struct PreferencesSection<Content: View, Footer: View>: View {
    let title: String?
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    init(_ title: String? = nil, @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.content = content()
        self.footer = footer()
    }

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) where Footer == EmptyView {
        self.init(title, content: content) { EmptyView() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let title {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            }
            content
            footer.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ModelDownloadProgress {
    let fraction: Double
    var percentage: String { fraction.formatted(.percent.precision(.fractionLength(0))) }

    init(_ value: Double) {
        fraction = min(1, max(0, value))
    }
}

struct DownloadModelRow: View {
    let title: String
    let bytes: Int64?
    let installed: Bool
    let progress: Double?
    let download: () -> Void
    let cancel: (() -> Void)?

    var body: some View {
        let value = progress.map(ModelDownloadProgress.init)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.medium))
                    if let bytes { Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if let value {
                    Text(value.percentage).font(.caption.monospacedDigit())
                    if let cancel {
                        Button("취소", action: cancel)
                            .accessibilityLabel("\(title) 다운로드 취소")
                    }
                } else if installed {
                    Label("설치됨", systemImage: "checkmark.circle").font(.callout).foregroundStyle(.secondary)
                } else {
                    Button("다운로드", action: download)
                }
            }
            if let value {
                ProgressView(value: value.fraction)
                    .accessibilityLabel("\(title) 다운로드").accessibilityValue(value.percentage)
            }
        }
    }
}

struct CloudConsentView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    private var isTranscription: Bool { model.pendingCloudAction == .transcribe }
    private var document: RecordingDocument? { model.pendingCloudDocument }
    private var selectedModel: String { document.map { model.effectiveModel(for: $0) } ?? model.defaultModel }
    var body: some View {
        VStack(alignment: .leading, spacing: 21) {
            Label(isTranscription ? "고정밀 전사" : "요약 만들기", systemImage: "arrow.up.doc").font(.title2.weight(.semibold))
            Text(isTranscription ? "이 녹음의 오디오를 OpenAI에 전송합니다." : "이 녹음의 전사 텍스트를 OpenAI에 전송합니다.")
                .font(.body)
            if let document {
                VStack(alignment: .leading, spacing: 8) {
                    Text(document.title).font(.headline)
                    Label(durationLabel(document.duration), systemImage: "clock").font(.caption).foregroundStyle(.secondary)
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                if isTranscription {
                    Picker("전사 모델", selection: Binding(get: { model.effectiveModel(for: document) }, set: { value in
                        model.patch(id: document.id) { $0.modelID = value }
                        if value == "gpt-4o-transcribe-diarize" { model.useReferenceContext = false }
                    })) {
                        ForEach(transcriptionModels, id: \.id) { Text($0.title).tag($0.id) }
                    }
                    Text(transcriptionModels.first(where: { $0.id == selectedModel })?.description ?? selectedModel).font(.caption).foregroundStyle(.secondary)
                }
                if !document.attachments.isEmpty {
                    Toggle("첨부 자료의 추출 텍스트도 함께 전송", isOn: $model.useReferenceContext)
                        .disabled(isTranscription && selectedModel == "gpt-4o-transcribe-diarize")
                    Text("자료 \(document.attachments.count)개 · 최대 12,000자. 참고 용어에 사용되며 원본 파일은 전송하지 않습니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if isTranscription && selectedModel == "gpt-4o-transcribe-diarize" {
                Text("화자 분리 모델은 자료 기반 프롬프트를 지원하지 않습니다. 자료의 용어를 반영하려면 ‘고품질 · 문맥 반영’을 선택하세요. 긴 녹음의 화자 번호는 구간마다 달라질 수 있습니다.")
                    .font(.caption).foregroundStyle(.secondary).lineSpacing(3)
            }
            if isTranscription && selectedModel == "sift-dual-pass" {
                Text("정밀 검토는 같은 오디오를 화자 모델과 최신 전사 모델에 각각 전송해 비용이 두 번 발생합니다. 용어 참고 전사는 별도로 표시되며 원래 발언이나 화자에 자동으로 덮어쓰지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary).lineSpacing(3)
            }
            Text("API 사용 요금이 발생합니다. 원본 오디오와 메모는 Mac에 보관됩니다.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("취소") { model.dismissCloudConsent(); dismiss() }
                Spacer()
                Button("전송하고 실행") { model.launchCloudAction() }
                    .buttonStyle(.bordered).keyboardShortcut(.defaultAction)
            }
        }.padding(30).frame(width: 500)
    }
}
