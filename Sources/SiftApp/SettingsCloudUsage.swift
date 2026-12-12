import SwiftUI
import SiftCore

struct SettingsCloudUsage: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @State private var limitDraft = ""
    @State private var visibleCount = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsSection(title: language.text("이번 달 API 호출", "API calls this month"),
                            detail: language.text("이 보관함의 전사·요약 요청을 UTC 기준으로 집계합니다. 재시도와 분할 전송은 각각 한 번씩 셉니다.",
                                                  "Counts transcription and summary attempts in this library by UTC month. Retries and individual audio parts count separately.")) {
                if let error = model.cloudUsageError {
                    Text(error).font(SiftTypography.secondary).textSelection(.enabled)
                } else if let usage = model.cloudUsage {
                    let count = usage.entries.count
                    HStack(alignment: .firstTextBaseline) {
                        Text(language.text("\(count)회", "\(count) calls")).font(.system(size: 24, weight: .semibold).monospacedDigit())
                        if let limit = model.preferences.cloud.monthlyCallLimit {
                            Text(language.text("최대 \(limit)회", "of \(limit)")).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { model.refreshCloudUsage() } label: {
                            Image(systemName: "arrow.clockwise")
                        }.buttonStyle(ReaderButtonStyle()).accessibilityLabel(language.text("새로고침", "Refresh usage"))
                    }
                    if let limit = model.preferences.cloud.monthlyCallLimit, limit > 0 {
                        ProgressView(value: Double(min(count, limit)), total: Double(limit)).tint(.primary)
                    }
                } else { ProgressView().controlSize(.small) }
                if model.cloudUsageError != nil {
                    Button(language.text("사용량 다시 확인", "Retry usage check"), action: model.refreshCloudUsage)
                }
            }
            Divider()
            SettingsSection(title: language.text("월 호출 한도", "Monthly call limit"),
                            detail: language.text("0회로 설정하면 API 전송을 차단합니다. 비워 두면 횟수를 제한하지 않습니다.",
                                                  "Set zero to block API calls. Leave blank for unlimited calls.")) {
                HStack(spacing: 10) {
                    TextField(language.text("제한 없음", "Unlimited"), text: $limitDraft)
                        .textFieldStyle(.plain).font(.system(size: 15).monospacedDigit())
                        .padding(.horizontal, 12).frame(width: 144, height: 34)
                        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityLabel(language.text("월 API 호출 한도", "Monthly API call limit"))
                        .onSubmit { saveLimit() }
                    Button(language.text("저장", "Save"), action: saveLimit)
                        .buttonStyle(ReaderButtonStyle(prominent: true))
                        .disabled(!draftValid || parsedLimit == model.preferences.cloud.monthlyCallLimit)
                }
                if model.preferences.cloud.monthlyCallLimit == 0 {
                    Text(language.text("API 전송이 꺼져 있습니다. 이전 버전에서 금액 한도 초과 시 중지를 켰다면 처음에는 0회로 설정됩니다.",
                                       "API requests are disabled. An enforced spending cap from an earlier version starts at zero calls."))
                        .font(SiftTypography.secondary).foregroundStyle(.secondary)
                }
                if !draftValid {
                    Text(language.text("0부터 1,000,000 사이의 정수를 입력하세요.", "Enter a whole number from 0 to 1,000,000."))
                        .font(SiftTypography.secondary)
                }
                Text(language.text("변경한 한도는 다음 작업부터 적용됩니다. 결제와 금액 제한은 각 제공업체에서 관리하세요.",
                                   "Changes apply to new jobs. Manage billing and spending limits with your provider."))
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
            }
            if let usage = model.cloudUsage, model.cloudUsageError == nil {
                Divider()
                SettingsSection(title: language.text("최근 요청", "Recent requests")) {
                    if usage.entries.isEmpty {
                        Text(language.text("이번 달에 보낸 API 요청이 없습니다.", "No API requests this month."))
                            .font(SiftTypography.secondary).foregroundStyle(.secondary)
                    }
                    ForEach(usage.entries.prefix(visibleCount)) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(entry.provider.displayName) · \(entry.modelID)").font(SiftTypography.body)
                                Spacer(minLength: 6)
                            }
                            let date = entry.createdAt.formatted(.dateTime.month().day().hour().minute().locale(language.locale))
                            Text([date, status(entry.status), units(entry)].compactMap { $0 }.joined(separator: " · "))
                                .font(SiftTypography.secondary).foregroundStyle(.secondary)
                        }.accessibilityElement(children: .combine)
                    }
                    if visibleCount < usage.entries.count {
                        Button(language.text("더 보기", "Show more")) { visibleCount += 20 }
                    }
                }
            }
        }
        .onAppear { resetDraft(); model.refreshCloudUsage() }
        .onChange(of: model.preferences.cloud.monthlyCallLimit) { _, _ in resetDraft() }
    }

    private var trimmed: String { limitDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsedLimit: Int? {
        guard trimmed.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(trimmed), (0...1_000_000).contains(value) else { return nil }
        return value
    }
    private var draftValid: Bool { trimmed.isEmpty || parsedLimit != nil }

    private func saveLimit() {
        guard draftValid else { return }
        model.preferences.cloud.monthlyCallLimit = parsedLimit
        resetDraft()
    }
    private func resetDraft() {
        limitDraft = model.preferences.cloud.monthlyCallLimit.map(String.init) ?? ""
    }

    private func units(_ entry: CloudUsageEntry) -> String? {
        if let seconds = entry.audioSeconds {
            return language.text("오디오 \(durationLabel(seconds))", "\(durationLabel(seconds)) audio")
        }
        if let input = entry.inputTokens, let output = entry.outputTokens {
            return language.text("입력 \(input) · 출력 \(output) 토큰", "\(input) input · \(output) output tokens")
        }
        return nil
    }

    private func status(_ status: CloudUsageStatus) -> String {
        switch status {
        case .reserved: language.text("처리 중", "Pending")
        case .reported: language.text("제공업체 사용량 기준", "Provider-reported usage")
        case .estimated: language.text("완료", "Completed")
        case .uncertain: language.text("결과 미확인", "Unconfirmed")
        }
    }
}
