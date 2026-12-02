import SwiftUI
import SiftCore
import SiftTranscription

struct CloudConsentView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @Environment(\.openSettings) private var openSettings
    @State private var keyStored: Bool?
    private var transcribing: Bool { model.pendingCloudAction == .transcribe }
    private var preset: CloudPreset? { model.pendingCloudPreset }
    private var blocked: Bool {
        preset == nil || model.cloudUsageRefreshing || model.cloudUsage == nil || model.cloudUsageError != nil || (model.preferences.cloud.stopAtBudget && model.pendingCloudExceedsBudget)
    }
    private func money(_ value: Double) -> String { value.formatted(.currency(code: "USD").precision(.fractionLength(2...6)).locale(language.locale)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(language.text(transcribing ? "API로 다시 전사" : "API로 요약", transcribing ? "Transcribe with an API" : "Summarize with an API"))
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
                                transcribing ? "이 녹음의 오디오가 \(preset.provider.displayName)에 전송됩니다." : "이 녹음의 전사 텍스트가 \(preset.provider.displayName)에 전송됩니다.",
                                transcribing ? "This recording's audio will be sent to \(preset.provider.displayName)." : "This recording's transcript will be sent to \(preset.provider.displayName)."))
                            if !document.attachments.isEmpty {
                                Toggle(language.text("첨부 자료의 추출 텍스트 포함", "Include text extracted from attachments"), isOn: $model.useReferenceContext)
                                    .disabled(!preset.supportsReferences)
                                Text(language.text(preset.supportsReferences ? "최대 12,000자. 원본 첨부 파일은 전송하지 않습니다." : "이 모델은 참고 자료를 지원하지 않습니다.", preset.supportsReferences ? "Up to 12,000 characters. Original attachment files are not uploaded." : "This model does not support reference material."))
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                                if transcribing && model.useReferenceContext {
                                    Text(language.text("자료를 참고한 문장은 별도 용어 검토에 저장됩니다. 원래 전사를 덮어쓰지 않습니다.", "Reference-conditioned text is saved separately for terminology review. It does not replace the original transcript."))
                                        .font(.system(size: 13)).foregroundStyle(.secondary)
                                }
                            }
                            if let date = preset.deprecationDate {
                                Text(language.text("이 모델의 제공 종료 예정일: \(date)", "Scheduled retirement: \(date)"))
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            if preset.id == "sift-dual-pass" {
                                Text(language.text("오디오를 두 모델에 각각 전송합니다. 두 번의 처리 비용이 포함됩니다.", "Audio is sent to two models. The estimate includes both passes."))
                                    .font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                        }
                        budget
                        Text(language.text("추정액은 실제 청구액과 다를 수 있습니다. 재시도·사업자 요금제·추가 요금에 따라 달라집니다. 중단된 요청도 비용에 포함될 수 있습니다.", "Estimates can differ from your bill due to retries, provider plans, and surcharges. Interrupted requests may still incur charges."))
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button(language.text("취소", "Cancel")) { model.dismissCloudConsent() }.keyboardShortcut(.cancelAction)
                Button(language.text("API 설정", "API settings")) { keyStored = nil; UserDefaults.standard.set(SettingsPage.connections.rawValue, forKey: SettingsPage.defaultsKey); openSettings() }.buttonStyle(.borderless)
                Spacer()
                Button(language.text("전송하고 실행", "Send and run")) { model.launchCloudAction() }
                    .keyboardShortcut(.defaultAction).disabled(blocked)
            }
        }.font(.system(size: 15)).padding(28).frame(width: 570, height: 640)
            .task(id: preset?.provider) { keyStored = preset.flatMap { try? SecureKeyStore.contains(provider: $0.provider) } }
    }

    private var modelSelection: some View {
        DisclosureGroup {
            VStack(spacing: 3) {
                ForEach(CloudCatalog.presets(for: transcribing ? .transcription : .summary)) { item in
                    Button {
                        model.pendingCloudPresetID = item.id
                        if !item.supportsReferences { model.useReferenceContext = false }
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.displayName).fontWeight(.medium)
                                Text(item.provider.displayName).font(.system(size: 13)).foregroundStyle(.secondary)
                                Text(item.settingsDetail(in: language)).font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item.id == preset?.id { Image(systemName: "checkmark").fontWeight(.semibold) }
                        }.padding(10).contentShape(Rectangle())
                            .background(item.id == preset?.id ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain)
                }
            }.padding(.top, 10)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(preset?.displayName ?? language.text("모델 선택", "Choose a model")).fontWeight(.medium)
                Text(preset?.provider.displayName ?? "").font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }.padding(14).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }

    private var budget: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.cloudUsageRefreshing { HStack { ProgressView().controlSize(.small); Text(language.text("사용량 확인 중…", "Checking usage…")) } }
            HStack { Text(language.text("이번 작업 예상", "Estimated for this request")); Spacer(); Text(money(model.pendingCloudEstimate)).fontWeight(.semibold).monospacedDigit() }
            if let preset { Text(language.text("공개 요금 기준: \(preset.rateDate)", "Public rates checked: \(preset.rateDate)")).font(.system(size: 13)).foregroundStyle(.secondary) }
            HStack { Text(language.text("이번 달 사용 추정", "Estimated usage this month")); Spacer(); Text(model.cloudUsage.map { money($0.estimatedUSD) } ?? "—").monospacedDigit() }.foregroundStyle(.secondary)
            if let budget = model.preferences.cloud.monthlyBudgetUSD {
                HStack { Text(language.text("월 예산", "Monthly budget")); Spacer(); Text(money(budget)).monospacedDigit() }
            }
            if model.pendingCloudExceedsBudget && (model.preferences.cloud.warningsEnabled || model.preferences.cloud.stopAtBudget) {
                Label(language.text(model.preferences.cloud.stopAtBudget ? "예산을 초과하여 전송할 수 없습니다." : "이 작업은 설정한 월 예산을 초과할 수 있습니다.", model.preferences.cloud.stopAtBudget ? "Sending is blocked by your budget limit." : "This request may exceed your monthly budget."), systemImage: "exclamationmark.circle")
            }
            if let error = model.cloudUsageError { Text(error).foregroundStyle(.secondary) }
            if model.cloudUsageError != nil || (model.cloudUsage == nil && !model.cloudUsageRefreshing) {
                Button(language.text("사용량 다시 확인", "Retry usage check")) { model.refreshCloudUsage() }
                    .disabled(model.cloudUsageRefreshing)
            }
        }.font(.system(size: 14)).padding(14).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }
}
