import SwiftUI
import SiftCore
import SiftTranscription

let transcriptionModels: [(id: String, title: String, description: String)] = [
    ("sift-dual-pass", "정밀 검토 · 화자 + 용어", "화자 전사 + GPT Transcribe 재검토 · 오디오를 두 번 전송"),
    ("gpt-transcribe", "최신 전사 · 용어 참고", "GPT Transcribe · 문맥 지원, 구간 단위 시간, 화자 분리 없음"),
    ("gpt-4o-transcribe-diarize", "고품질 · 화자 분리", "GPT-4o Transcribe Diarize · 화자와 타임스탬프"),
    ("gpt-4o-transcribe", "고품질 · 문맥 반영", "GPT-4o Transcribe · 자료의 전문 용어 참고"),
    ("gpt-4o-mini-transcribe", "빠르고 경제적으로", "GPT-4o Mini Transcribe · 문맥 반영"),
    ("whisper-1", "Whisper", "Whisper · 구간별 타임스탬프")
]

struct SettingsView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var key = ""
    @State private var message: String?
    var body: some View {
        Form {
            Section {
                HStack {
                    Label("OpenAI API", systemImage: "key")
                    Spacer()
                    Label(model.keyConfigured ? "키 저장됨" : "키 미등록", systemImage: model.keyConfigured ? "checkmark.circle.fill" : "circle")
                        .font(.caption).foregroundStyle(model.keyConfigured ? Color.siftAccent : .secondary)
                }
                SecureField("새 API 키", text: $key)
                HStack {
                    Text("키는 macOS 키체인에 저장됩니다.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if model.keyConfigured {
                        Button("삭제") {
                            do { try SecureKeyStore.delete(); model.keyConfigured = false; message = "키를 삭제했습니다." }
                            catch { message = error.localizedDescription }
                        }
                    }
                    Button("저장") {
                        do { try SecureKeyStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines)); key = ""; model.keyConfigured = true; message = "키체인에 저장했습니다." }
                        catch { message = error.localizedDescription }
                    }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            } header: { Text("전사 연결") } footer: { Text("녹음은 자동 전송되지 않습니다. 각 녹음에서 전사·요약을 실행할 때 전송 내용을 확인합니다.") }

            Section("기본값") {
                Picker("전사 모델", selection: $model.defaultModel) {
                    ForEach(transcriptionModels, id: \.id) { Text($0.title).tag($0.id) }
                }
                .onChange(of: model.defaultModel) { _, value in UserDefaults.standard.set(value, forKey: "transcriptionModel") }
                Picker("녹음 언어", selection: $model.language) { Text("한국어").tag("ko"); Text("English").tag("en"); Text("한국어 + English").tag("en,ko") }
                    .onChange(of: model.language) { _, value in UserDefaults.standard.set(value, forKey: "recordingLanguage") }
            }

            Section("Sift") {
                LabeledContent("저장 위치", value: "이 Mac · Application Support/Sift")
                Text("실시간 자막은 Apple의 기기 내 음성 인식을 사용합니다. 고정밀 전사는 선택한 OpenAI 모델을 사용하며 별도 API 요금이 발생합니다.")
                    .font(.caption).foregroundStyle(.secondary)
                Link("공개 소스와 MCP 설정", destination: URL(string: "https://github.com/underconnor/Sift")!)
            }
        }.formStyle(.grouped).padding(8)
            .onAppear { model.keyConfigured = (try? SecureKeyStore.load())?.isEmpty == false }
    }
}

struct RecordingSetupView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var starting = false
    var body: some View {
        VStack(alignment: .leading, spacing: 23) {
            HStack(spacing: 13) {
                Image(systemName: "mic.fill").font(.title2).foregroundStyle(Color.siftAccent).frame(width: 48, height: 48).background(Color.siftAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 4) {
                    Text("새 녹음").font(.title2.weight(.semibold))
                    Text("대화에 집중하세요. Sift가 기록합니다.").font(.callout).foregroundStyle(.secondary)
                }
            }
            TextField("녹음 제목 (선택)", text: $title).textFieldStyle(.roundedBorder).controlSize(.large)
            Form {
                Picker("오디오 입력", selection: $model.source) {
                    Text("마이크").tag(AudioSource.microphone)
                    Text("시스템 오디오").tag(AudioSource.system)
                    Text("마이크 + 시스템 오디오").tag(AudioSource.mixed)
                }
                Picker("언어", selection: $model.language) { Text("한국어").tag("ko"); Text("English").tag("en"); Text("한국어 + English").tag("en,ko") }
                Toggle("실시간 자막", isOn: $model.liveCaptions)
                Picker("녹음 후 전사 모델", selection: $model.defaultModel) { ForEach(transcriptionModels, id: \.id) { Text($0.title).tag($0.id) } }
            }.formStyle(.grouped).frame(height: 205)
            VStack(alignment: .leading, spacing: 7) {
                Label("원본은 이 Mac에 저장됩니다.", systemImage: "internaldrive")
                Text("실시간 자막은 기기 내 인식이 가능한 경우 제공됩니다. 고정밀 전사와 화자 분리는 녹음 후 별도로 실행합니다. 자막을 끄면 전력 사용을 줄일 수 있습니다.")
            }.font(.caption).foregroundStyle(.secondary).lineSpacing(3)
            if model.source == .system || model.source == .mixed {
                Text("시스템 오디오에는 macOS의 화면 및 시스템 오디오 녹음 권한이 필요합니다. 화면 영상은 저장하지 않습니다.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    starting = true
                    Task { await model.startRecording(title: title); starting = false }
                } label: {
                    HStack(spacing: 8) { if starting { ProgressView().controlSize(.small) }; Text(starting ? "준비 중…" : "녹음 시작") }
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(starting).keyboardShortcut(.defaultAction)
            }
        }.padding(30).frame(width: 510)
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
            Label(isTranscription ? "고정밀 전사" : "요약 만들기", systemImage: "sparkles").font(.title2.weight(.semibold))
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
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(30).frame(width: 500)
    }
}
