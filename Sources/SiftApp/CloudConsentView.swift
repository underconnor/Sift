import SwiftUI
import SiftCore
import SiftTranscription

struct CloudConsentView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @Environment(\.openSettings) private var openSettings
    @State private var keyStored: Bool?
    private var preset: CloudPreset? { model.pendingCloudPreset }
    private var blocked: Bool {
        preset == nil || model.cloudUsageRefreshing || model.cloudUsage == nil || model.cloudUsageError != nil || model.cloudCallLimitReached || keyStored == false
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(language.text("API로 다시 전사", "Transcribe with an API"))
                .font(.system(size: 22, weight: .semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let document = model.pendingCloudDocument {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(document.title).font(.system(size: 16, weight: .medium)).lineLimit(2)
                            Text(durationLabel(document.duration)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        modelSelection
                        if let preset {
                            if keyStored == false {
                                Label(language.text("\(preset.provider.displayName) 키가 없습니다. API 설정에서 추가하세요.", "No \(preset.provider.displayName) key is saved. Add one in API settings."), systemImage: "key")
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            Text(language.text(
                                "이 녹음의 오디오가 \(preset.provider.displayName)에 전송됩니다.",
                                "This recording's audio will be sent to \(preset.provider.displayName)."))
                            if !document.attachments.isEmpty {
                                Toggle(language.text("첨부 자료의 추출 텍스트 포함", "Include text extracted from attachments"), isOn: $model.useReferenceContext)
                                    .disabled(!preset.supportsReferences)
                                Text(language.text(preset.supportsReferences ? "자료의 일부 텍스트만 사용합니다. 원본 파일은 전송하지 않습니다." : "이 모델은 참고 자료를 지원하지 않습니다.", preset.supportsReferences ? "Only a short text excerpt is sent. Original files stay on this Mac." : "This model does not support reference material."))
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                                if model.useReferenceContext {
                                    Text(language.text("자료를 참고한 문장은 별도 용어 검토에 저장됩니다. 원래 전사를 덮어쓰지 않습니다.", "Reference-conditioned text is saved separately for terminology review. It does not replace the original transcript."))
                                        .font(.system(size: 13)).foregroundStyle(.secondary)
                                }
                            }
                            if let date = preset.deprecationDate {
                                Text(language.text("이 모델의 제공 종료 예정일: \(date)", "Scheduled retirement: \(date)"))
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            if preset.id == "sift-dual-pass" {
                                Text(language.text("오디오를 두 모델에 각각 전송합니다. 각 전송이 호출 횟수에 포함됩니다.", "Audio is sent to two models. Each pass counts toward the call limit."))
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                        }
                        if let limit = model.preferences.cloud.monthlyCallLimit,
                           let usage = model.cloudUsage, !model.cloudUsageRefreshing, model.cloudUsageError == nil, limit > 0 {
                            let remaining = max(0, limit - usage.entries.count)
                            let calls = model.pendingCloudCalls
                            Text(language.text("이번 달 남은 호출 \(remaining)회 · 이번 작업 약 \(calls)회",
                                               "Remaining this month: \(remaining) · Estimated calls: \(calls)"))
                                .font(SiftTypography.secondary).foregroundStyle(.secondary)
                            if remaining > 0 && remaining < calls {
                                Label(language.text("남은 횟수가 부족해 일부만 전사될 수 있습니다.", "Only part of the recording may be transcribed before the limit is reached."), systemImage: "exclamationmark.circle")
                            }
                        }
                        if model.cloudCallLimitReached {
                            Label(language.text("월 호출 한도에 도달했습니다. API 설정에서 한도를 변경하세요.", "Monthly call limit reached. Update it in API settings."), systemImage: "exclamationmark.circle")
                        }
                        if let error = model.cloudUsageError {
                            Text(error).font(SiftTypography.secondary)
                            Button(language.text("다시 확인", "Retry")) { model.refreshCloudUsage() }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button(language.text("취소", "Cancel")) { model.dismissCloudConsent() }.keyboardShortcut(.cancelAction)
                Button(language.text("API 설정", "API settings")) { model.dismissCloudConsent(); UserDefaults.standard.set(SettingsPage.connections.rawValue, forKey: SettingsPage.defaultsKey); openSettings() }.buttonStyle(.borderless)
                Spacer()
                Button(language.text("전송하고 실행", "Send and run")) { model.launchCloudAction() }
                    .buttonStyle(ReaderButtonStyle(prominent: true)).keyboardShortcut(.defaultAction).disabled(blocked)
            }
        }.font(.system(size: 15)).padding(28).frame(width: 530, height: 460)
            .task(id: preset?.provider) { keyStored = preset.flatMap { try? SecureKeyStore.contains(provider: $0.provider) } }
    }

    private var modelSelection: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform").font(.system(size: 17, weight: .medium))
            VStack(alignment: .leading, spacing: 3) {
                Text(preset?.displayName ?? language.text("모델 설정 필요", "Set up a model")).fontWeight(.medium)
                Text(preset?.provider.displayName ?? "").font(SiftTypography.secondary).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(14).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
    }
}
