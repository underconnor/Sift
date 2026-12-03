import SwiftUI
import SiftCore

struct SettingsRecognitionLanguage: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @State private var choosing = false
    @State private var query = ""
    @State private var checkedModelID: String?
    @State private var installed = false

    private var options: [LocalLanguage] {
        ([.auto, .ko, .en] + LocalLanguage.allCases.filter { ![.auto, .mixed, .ko, .en].contains($0) }).filter { item in
            let native = Locale(identifier: item.rawValue).localizedString(forLanguageCode: item.rawValue) ?? ""
            return query.isEmpty || item.displayName(in: language).localizedStandardContains(query)
                || native.localizedStandardContains(query) || item.rawValue.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        SettingsSection(title: language.text("전사 언어", "Transcription language")) {
            HStack {
                Text(model.preferences.language.displayName(in: language)).fontWeight(.medium)
                Spacer()
                Button(language.text("언어 선택…", "Choose language…")) { query = ""; choosing = true }.buttonStyle(ReaderButtonStyle())
            }
            if let selected = model.selectedLocalModel {
                let checked = checkedModelID == selected.id
                Label(checked ? (installed ? language.text("\(selected.displayName) 설치됨", "\(selected.displayName) installed")
                                           : language.text("\(selected.displayName) 필요", "\(selected.displayName) required"))
                              : language.text("\(selected.displayName) 확인 중…", "Checking \(selected.displayName)…"),
                      systemImage: checked && installed ? "checkmark.circle" : "internaldrive")
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
                Text(language.text("지원 언어는 같은 다국어 모델을 사용합니다. 언어별 다운로드는 필요하지 않습니다.", "All supported languages share this multilingual model. One download covers them all."))
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
                if checked && !installed {
                    Button(language.text("전사 모델 관리", "Manage transcription models")) {
                        UserDefaults.standard.set(SettingsPage.models.rawValue, forKey: SettingsPage.defaultsKey)
                    }
                }
            }
        }
        .task(id: [model.selectedLocalModel?.id ?? "", String(model.localModelInstalled), String(model.localDownloadProgress == nil)]) {
            guard let id = model.selectedLocalModel?.id else { checkedModelID = nil; return }
            let available = await model.localAI.engine.isInstalled(modelID: id)
            guard !Task.isCancelled else { return }
            checkedModelID = id
            installed = available
        }
        .sheet(isPresented: $choosing) {
            VStack(alignment: .leading, spacing: 14) {
                Text(language.text("전사 언어 선택", "Choose transcription language")).font(.title2.weight(.semibold))
                TextField(language.text("언어 검색", "Search languages"), text: $query).textFieldStyle(.roundedBorder)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(options, id: \.self) { item in
                            SettingsChoice(title: item.displayName(in: language),
                                detail: item == .auto ? language.text("여러 언어가 섞인 녹음에도 사용합니다.", "Use for recordings containing multiple languages.") : nil,
                                selected: model.preferences.language.inferenceCode == item.inferenceCode) {
                                model.preferences.language = item
                                choosing = false
                            }
                        }
                        if options.isEmpty { Text(language.text("일치하는 언어가 없습니다.", "No matching languages.")).foregroundStyle(.secondary) }
                    }
                }
                HStack { Spacer(); Button(language.text("닫기", "Close")) { choosing = false }.keyboardShortcut(.cancelAction) }
            }.padding(24).frame(width: 440, height: 480)
        }
    }
}
