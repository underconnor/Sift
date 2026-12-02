import SwiftUI
import SiftCore

enum SettingsPage: String, CaseIterable {
    static let defaultsKey = "sift.settings.page"
    case general = "일반", recording = "녹음", models = "전사 모델", speakers = "화자 구분"
    case summary = "요약", connections = "외부 연결", mcp = "MCP", search = "검색", storage = "저장 공간"

    func title(in language: InterfaceLanguage) -> String {
        switch self {
        case .general: language.text("일반", "General")
        case .recording: language.text("녹음", "Recording")
        case .models: language.text("전사 모델", "Transcription models")
        case .speakers: language.text("화자 구분", "Speakers")
        case .summary: language.text("요약", "Summaries")
        case .connections: language.text("API 연결 및 요금", "API & usage")
        case .mcp: "MCP"
        case .search: language.text("검색 인덱스", "Search index")
        case .storage: language.text("저장 공간", "Storage")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .recording: "mic"
        case .models: "waveform"
        case .speakers: "person.2"
        case .summary: "text.alignleft"
        case .connections: "key.horizontal"
        case .mcp: "puzzlepiece.extension"
        case .search: "magnifyingglass"
        case .storage: "internaldrive"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @AppStorage(SettingsPage.defaultsKey) private var page: SettingsPage = .general
    @State private var confirmSettingsRecovery = false

    var body: some View {
        HStack(spacing: 0) {
            SettingsNavigation(page: $page)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(page.title(in: language)).font(SiftTypography.title)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 28).padding(.top, 24)
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if let message = model.settingsIntegrityMessage {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(message, systemImage: "exclamationmark.triangle")
                                    .font(SiftTypography.secondary)
                                HStack {
                                    if model.preferenceLoadStatus == .malformed {
                                        Button(language.text("백업하고 복구…", "Back Up and Reset…")) { confirmSettingsRecovery = true }
                                    }
                                    Button(language.text("설정 다시 확인", "Recheck Settings")) { model.recheckProtectedSettings() }
                                }
                            }
                        }
                        if let error = model.errorMessage {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .font(SiftTypography.secondary).textSelection(.enabled)
                                Spacer(minLength: 6)
                                Button(language.text("닫기", "Dismiss")) { model.errorMessage = nil }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(language.text("오류 안내 닫기", "Dismiss error"))
                            }
                        }
                        switch page {
                        case .general: general
                        case .recording: recording
                        case .models: SettingsTranscriptionModels()
                        case .speakers: SettingsSpeakers()
                        case .summary: SettingsSummary()
                        case .connections: SettingsCloud()
                        case .mcp: SettingsMCP()
                        case .search: SettingsSearchIndex()
                        case .storage: storage
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 28)
                }
                .id(page)
            }
        }
        .tint(.primary)
        .navigationTitle(language.text("Sift 설정", "Sift Settings"))
        .alert(language.text("설정을 백업하고 복구할까요?", "Back up and reset settings?"), isPresented: $confirmSettingsRecovery) {
            Button(language.text("취소", "Cancel"), role: .cancel) {}
            Button(language.text("백업하고 복구", "Back Up and Reset"), role: .destructive) { model.recoverMalformedSettings() }
        } message: {
            Text(language.text("라이브러리에 손상된 설정 파일의 사본을 보관합니다. 설정을 초기화하고 월 예산을 0달러로 제한하며, MCP와 원본 오디오 접근을 끕니다. 녹음과 문서는 유지됩니다.",
                               "Sift will keep a copy of the damaged file in your library and reset preferences. The monthly spending limit will be $0. MCP and original audio access will be off. Your recordings and documents will be kept."))
        }
        .onAppear { model.activateLocalModels() }
    }

    private var general: some View {
        SettingsSection(title: language.text("앱 언어", "App language"),
                        detail: language.text("Sift의 메뉴와 버튼에 표시할 언어입니다. 전사 언어는 녹음 설정에서 선택하세요.",
                                              "Choose the language for Sift’s controls. To change the transcription language, open Recording.")) {
            VStack(spacing: 2) {
                ForEach(InterfaceLanguage.allCases, id: \.self) { item in
                    let title = item == .system ? language.text("시스템 설정 따르기", "Use system language") : item == .ko ? "한국어" : "English"
                    SettingsChoice(title: title, selected: model.preferences.interfaceLanguage == item) {
                        model.preferences.interfaceLanguage = item
                    }
                }
            }
        }
    }

    private var recording: some View {
        Group {
            SettingsSection(title: language.text("오디오 입력", "Audio input"),
                            detail: language.text("다음 녹음부터 이 입력을 사용합니다.", "New recordings use this input.")) {
                VStack(spacing: 2) {
                    source(.microphone, language.text("마이크", "Microphone"), "mic")
                    source(.system, language.text("시스템 오디오", "System audio"), "speaker.wave.2")
                    source(.mixed, language.text("마이크와 시스템 오디오", "Microphone and system audio"), "waveform")
                }
                if model.preferences.captureSource == .mixed {
                    Text(language.text("스피커 소리가 마이크에도 들어오면 같은 말이 두 번 전사될 수 있습니다. 두 입력을 함께 녹음할 때는 헤드폰을 사용하세요.", "Audio heard by both the microphone and system input can appear twice. Use headphones when recording both sources."))
                        .font(SiftTypography.secondary).foregroundStyle(.secondary)
                }
            }
            Divider()
            SettingsSection(title: language.text("전사 언어", "Transcription language"),
                            detail: language.text("녹음에서 인식할 언어를 선택하세요.", "Choose the language spoken in your recordings.")) {
                VStack(spacing: 2) {
                    SettingsChoice(title: "한국어", selected: model.preferences.language == .ko) { model.preferences.language = .ko }
                    SettingsChoice(title: "English", selected: model.preferences.language == .en) { model.preferences.language = .en }
                    SettingsChoice(title: language.text("자동 감지", "Detect automatically"),
                                   detail: language.text("한국어와 영어를 섞어 쓰는 녹음에도 사용할 수 있습니다.", "Use this for recordings that mix Korean and English."),
                                   selected: [.auto, .mixed].contains(model.preferences.language)) { model.preferences.language = .auto }
                }
            }
        }
    }

    private func source(_ value: AudioSource, _ title: String, _ icon: String) -> some View {
        SettingsChoice(title: title, symbol: icon, selected: model.preferences.captureSource == value) {
            model.preferences.captureSource = value
        }
    }

    private var storage: some View {
        SettingsSection(title: language.text("로컬 라이브러리", "Local library")) {
            SettingsValue(title: language.text("녹음", "Recordings"), value: String(model.documents.count))
            if let root = model.store?.rootURL {
                Text(root.path(percentEncoded: false)).font(SiftTypography.secondary).foregroundStyle(.secondary).textSelection(.enabled)
                Button(language.text("Finder에서 열기", "Open in Finder")) { NSWorkspace.shared.open(root) }
            }
        }
    }
}


private struct SettingsNavigation: View {
    @Environment(\.interfaceLanguage) private var language
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var page: SettingsPage
    @FocusState private var focused: SettingsPage?
    @State private var hovered: SettingsPage?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsPage.allCases, id: \.self) { item in
                    let selected = item == page
                    Button {
                        page = item
                        focused = item
                    } label: {
                        Label(item.title(in: language), systemImage: item.symbol)
                            .labelStyle(SidebarLabelStyle())
                            .font(SiftTypography.sidebar.weight(selected ? .semibold : .regular))
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 9).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                            .background(Color.primary.opacity(selected ? 0.09 : hovered == item ? 0.045 : 0), in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focusable().focused($focused, equals: item).focusEffectDisabled()
                    .onKeyPress(.downArrow) { movePage(by: 1); return .handled }
                    .onKeyPress(.upArrow) { movePage(by: -1); return .handled }
                    .overlay { if focused == item { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.5), lineWidth: 1.5) } }
                    .onHover { inside in
                        if inside { hovered = item } else if hovered == item { hovered = nil }
                    }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 15)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: page)
        }
        .frame(width: 194).background(.primary.opacity(0.035))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.text("설정 항목", "Settings sections"))
        .onMoveCommand { direction in
            switch direction {
            case .up: movePage(by: -1)
            case .down: movePage(by: 1)
            default: break
            }
        }
    }

    private func movePage(by delta: Int) {
        guard let position = SettingsPage.allCases.firstIndex(of: page) else { return }
        let index = position + delta
        guard SettingsPage.allCases.indices.contains(index) else { return }
        page = SettingsPage.allCases[index]
        let target = page
        DispatchQueue.main.async { if page == target { focused = target } }
    }
}
