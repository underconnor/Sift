import SwiftUI
import SiftCore
import SiftSpeakers
import SiftSummary

struct SettingsTranscriptionModels: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language

    private var automatic: Bool { model.preferences.modelSelection == .automatic }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsSection(title: language.text("이 Mac에서 사용할 모델", "Model on this Mac")) {
                if let selected = model.selectedLocalModel {
                    DownloadModelRow(title: selected.displayName, bytes: selected.downloadSizeBytes, installed: model.localModelInstalled,
                                     progress: model.localDownloadProgress, download: model.downloadLocalModel, cancel: model.cancelLocalDownload)
                    if !model.localModelStatus.isEmpty {
                        Text(model.localModelStatus).font(SiftTypography.secondary).foregroundStyle(.secondary)
                    }
                } else {
                    Text(language.text("이전에 선택한 모델을 사용할 수 없습니다. 아래 목록에서 다시 선택하세요.",
                                       "The previously selected model is unavailable. Choose a model below."))
                        .font(SiftTypography.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                SettingsSwitch(title: language.text("이 Mac에 맞게 추천", "Recommend for this Mac"),
                               detail: language.text("기기 메모리 \(model.hardwareProfile.memoryGiB) GiB와 전사 우선순위를 기준으로 선택합니다.",
                                                     "Selects a model for your \(model.hardwareProfile.memoryGiB) GiB of memory and transcription preference."),
                               isOn: Binding(get: { automatic }, set: setAutomatic))
                if automatic { recommendedChoices } else { manualChoices }
            }
            .disabled(model.localDownloadProgress != nil)
        }
    }

    private func setAutomatic(_ enabled: Bool) {
        if enabled {
            model.preferences.modelSelection = .automatic
        } else if let id = model.selectedLocalModel?.id ?? model.recommendedLocalModel?.id ?? LocalModelDescriptor.catalog.first?.id {
            model.preferences.modelSelection = .manual(id: id)
        }
    }

    private var recommendedChoices: some View {
        SettingsSection(title: language.text("전사 우선순위", "Transcription preference")) {
            VStack(spacing: 2) {
                ForEach(LocalModelDescriptor.catalog) { candidate in
                    let qualities = LocalQuality.allCases.filter { quality in
                        var preferences = model.preferences
                        preferences.quality = quality
                        return preferences.recommendedModel(hardware: model.hardwareProfile)?.id == candidate.id
                    }
                    if let first = qualities.first {
                        SettingsChoice(title: qualities.map(qualityName).joined(separator: " · "), detail: candidate.displayName,
                                       symbol: first == .fast ? "hare" : first == .balanced ? "slider.horizontal.3" : "text.magnifyingglass",
                                       selected: candidate.id == model.recommendedLocalModel?.id) {
                            if !qualities.contains(model.preferences.quality) { model.preferences.quality = first }
                        }
                    }
                }
            }
        }
    }

    private func qualityName(_ value: LocalQuality) -> String {
        switch value {
        case .fast: language.text("속도 우선", "Speed")
        case .balanced: language.text("균형", "Balanced")
        case .quality: language.text("정확도 우선", "Accuracy")
        }
    }

    private var manualChoices: some View {
        SettingsSection(title: language.text("직접 선택", "Choose a model")) {
            VStack(spacing: 2) {
                ForEach(LocalModelDescriptor.catalog) { item in
                    let size = item.downloadSizeBytes?.formatted(.byteCount(style: .file).locale(language.locale))
                    let summary = modelDescription(item.family)
                    SettingsChoice(title: item.displayName,
                                   detail: [summary, size, item.id == model.recommendedLocalModel?.id ? language.text("이 Mac에 권장", "Recommended for this Mac") : nil].compactMap { $0 }.joined(separator: " · "),
                                   selected: model.preferences.modelSelection == .manual(id: item.id)) {
                        model.preferences.modelSelection = .manual(id: item.id)
                    }
                }
            }
        }
    }

    private func modelDescription(_ family: LocalModelFamily) -> String {
        switch family {
        case .tiny: language.text("가장 작은 모델", "Smallest model")
        case .base: language.text("가벼운 기본 모델", "Lightweight model")
        case .small: language.text("중간 크기의 다국어 모델", "Mid-sized multilingual model")
        case .largeV3Turbo: language.text("대형 모델의 경량 버전", "Streamlined large model")
        case .medium, .largeV3: language.text("대용량 다국어 모델", "Large multilingual model")
        }
    }

}

struct SettingsSpeakers: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language

    var body: some View {
        SettingsSwitch(title: language.text("녹음 후 화자 구분", "Separate speakers after recording"),
                       detail: language.text("목소리가 비슷한 구간을 모아 전사에 화자 번호를 붙입니다. 이름은 전사에서 직접 바꿀 수 있습니다.",
                                             "Group similar voices and label them in the transcript. You can rename speakers there."),
                       isOn: $model.preferences.diarizationEnabled)
            .disabled(!LocalSpeakerService.isSupported)
        Divider()
        SettingsSection(title: language.text("로컬 화자 모델", "Local speaker model"),
                        detail: LocalSpeakerService.isSupported
                        ? language.text("모델을 설치하면 이 Mac에서 화자를 분석합니다.", "Install the model to identify speaker changes on this Mac.")
                        : language.text("Apple Silicon과 macOS 15 이상이 필요합니다.", "Requires Apple silicon and macOS 15 or later.")) {
            DownloadModelRow(title: "SpeakerKit", bytes: LocalSpeakerService.downloadBytes, installed: model.speakerModelInstalled,
                             progress: model.speakerDownloadProgress, download: model.downloadSpeakerModel, cancel: model.cancelSpeakerDownload)
                .disabled(!LocalSpeakerService.isSupported)
        }
    }
}

struct SettingsSummary: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language

    var body: some View {
        SettingsSection(title: language.text("요약 실행 위치", "Summary processing"),
                        detail: language.text("실시간 전사는 선택한 Whisper 모델로 이 Mac에서 계속 실행됩니다.", "Live transcription continues on this Mac with your selected Whisper model.")) {
            SettingsChoice(title: language.text("이 Mac에서 요약", "Summarize on this Mac"),
                           detail: model.summaryModel.displayName, symbol: "laptopcomputer", selected: model.preferences.summaryExecution == .onDevice) {
                model.preferences.summaryExecution = .onDevice
            }
            SettingsChoice(title: language.text("API로 요약", "Summarize with an API"),
                           detail: CloudCatalog.preset(id: model.preferences.cloud.summaryPresetID)?.displayName,
                           symbol: "network", selected: model.preferences.summaryExecution == .api) {
                model.preferences.summaryExecution = .api
            }
        }
        Divider()
        if model.preferences.summaryExecution == .api { SettingsProviderModels(kind: .summary) }
        else { localModels }
        Divider()
        SettingsSection(title: language.text("요약과 제목", "Summary and title")) {
            SettingsSwitch(title: language.text("자동 요약 사용", "Enable automatic summaries"), isOn: $model.preferences.autoSummary)
            SettingsSwitch(title: language.text("녹음 저장 직후 요약", "Summarize when a recording is saved"), isOn: $model.preferences.summaryAfterStop)
                .disabled(!model.preferences.autoSummary)
            SettingsSwitch(title: language.text("요약할 때 제목도 적용", "Use the generated title"),
                           detail: language.text("직접 편집한 제목은 유지합니다.", "Titles you edited are preserved."), isOn: $model.preferences.autoTitle)
            if model.preferences.shouldSummarizeAfterStop && model.preferences.summaryExecution == .api {
                Text(language.text("녹음이 끝나면 전사 전송 승인을 요청합니다.", "After recording, Sift asks for approval to send the transcript."))
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
            } else if !model.preferences.shouldSummarizeAfterStop {
                Text(language.text("녹음 문서에서 ‘요약 생성’을 눌러 직접 실행할 수 있습니다.", "Choose Create summary in a recording to run it manually."))
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
            }
        }
    }

    private var localModels: some View {
        SettingsSection(title: language.text("로컬 요약 모델", "Local summary model")) {
            VStack(spacing: 2) {
                SettingsChoice(title: language.text("이 Mac에 맞게 추천", "Recommend for this Mac"),
                               detail: LocalSummaryModel.recommended.displayName, selected: model.preferences.summaryModelID == "automatic") {
                    model.preferences.summaryModelID = "automatic"
                }
                ForEach(LocalSummaryModel.allCases, id: \.self) { item in
                    let kind = item == .compact ? language.text("전사에서 핵심 발췌", "Selects key excerpts") : language.text("전사 내용을 요약", "Writes a summary")
                    let size = item.downloadBytes.formatted(.byteCount(style: .file).locale(language.locale))
                    SettingsChoice(title: item.displayName, detail: "\(kind) · \(size)", selected: model.preferences.summaryModelID == item.rawValue) {
                        model.preferences.summaryModelID = item.rawValue
                    }
                }
            }.disabled(model.summaryDownloadProgress != nil)
            DownloadModelRow(title: model.summaryModel.displayName, bytes: model.summaryModel.downloadBytes, installed: model.summaryModelInstalled,
                             progress: model.summaryDownloadProgress, download: model.downloadSummaryModel, cancel: model.cancelSummaryDownload)
                .padding(.top, 4)
        }
    }
}
