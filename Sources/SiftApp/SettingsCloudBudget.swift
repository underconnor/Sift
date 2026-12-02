import SwiftUI
import SiftCore

struct SettingsCloudBudget: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @State private var budgetDraft = ""
    @State private var visibleCount = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsSection(title: language.text("이번 달 사용량", "Usage this month"),
                            detail: language.text("이 라이브러리에서 보낸 요청을 UTC 기준으로 집계한 예상액입니다. 실제 청구액은 제공업체에서 확인하세요.",
                                                  "Estimates cover this library’s requests for the UTC calendar month. Check your provider for the billed amount.")) {
                if let error = model.cloudUsageError {
                    Text(error).font(SiftTypography.secondary).textSelection(.enabled)
                } else if let usage = model.cloudUsage {
                    Text(money(usage.estimatedUSD)).font(.system(size: 24, weight: .semibold).monospacedDigit())
                    if usage.uncertainUSD > 0 {
                        Text(language.text("처리 중이거나 결과를 확인하지 못한 요청 \(money(usage.uncertainUSD))가 포함되어 있습니다.",
                                           "Includes \(money(usage.uncertainUSD)) in pending or unconfirmed requests."))
                            .font(SiftTypography.secondary).foregroundStyle(.secondary)
                    }
                } else {
                    Text(language.text("사용 내역 확인 중…", "Loading usage…")).font(SiftTypography.secondary)
                }
                Button(language.text("사용량 새로고침", "Refresh usage"), action: model.refreshCloudUsage)
            }
            Divider()
            SettingsSection(title: language.text("월 예산", "Monthly budget"),
                            detail: language.text("미국 달러(USD)로 입력하세요. 비워 두면 예산을 해제합니다.",
                                                  "Enter a budget in US dollars. Leave the field blank to remove the budget.")) {
                HStack(spacing: 8) {
                    Text("USD").font(SiftTypography.secondary).foregroundStyle(.secondary)
                    TextField(language.text("제한 없음", "No budget"), text: $budgetDraft)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 130)
                        .accessibilityLabel(language.text("월 예산, 미국 달러", "Monthly budget in US dollars"))
                        .onSubmit { saveBudget() }
                    Button(language.text("예산 저장", "Save budget"), action: saveBudget)
                        .disabled(!draftValid || parsedBudget == model.preferences.cloud.monthlyBudgetUSD)
                }
                if !draftValid {
                    Text(language.text("0부터 1,000,000 사이의 숫자를 입력하세요.", "Enter a number between 0 and 1,000,000."))
                        .font(SiftTypography.secondary)
                }
                SettingsSwitch(title: language.text("예산 초과 예상 시 경고", "Warn when a request would exceed the budget"),
                               isOn: $model.preferences.cloud.warningsEnabled)
                    .disabled(model.preferences.cloud.monthlyBudgetUSD == nil)
                SettingsSwitch(title: language.text("예산을 넘기는 요청 중지", "Block requests that would exceed the budget"),
                               isOn: $model.preferences.cloud.stopAtBudget)
                    .disabled(model.preferences.cloud.monthlyBudgetUSD == nil)
                Text(language.text("예산 변경은 다음 작업부터 적용됩니다. 진행 중인 작업은 녹음 문서에서 취소할 수 있습니다.", "Budget changes apply to new jobs. You can cancel a running job from its recording document."))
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
                                Text(money(entry.estimatedUSD)).font(SiftTypography.secondary.monospacedDigit())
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
        .onAppear { resetBudgetDraft(); model.refreshCloudUsage() }
        .onChange(of: model.preferences.cloud.monthlyBudgetUSD) { _, _ in resetBudgetDraft() }
    }

    private var trimmed: String { budgetDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsedBudget: Double? {
        guard !trimmed.isEmpty, trimmed.allSatisfy({ "0123456789.".contains($0) }),
              let value = Double(trimmed), value.isFinite, (0...1_000_000).contains(value) else { return nil }
        return value
    }
    private var draftValid: Bool { trimmed.isEmpty || parsedBudget != nil }

    private func saveBudget() {
        guard draftValid else { return }
        model.preferences.cloud.monthlyBudgetUSD = parsedBudget
        resetBudgetDraft()
    }

    private func resetBudgetDraft() {
        budgetDraft = model.preferences.cloud.monthlyBudgetUSD.map {
            $0.formatted(.number.grouping(.never).precision(.fractionLength(0...9)).locale(Locale(identifier: "en_US_POSIX")))
        } ?? ""
    }

    private func money(_ amount: Double) -> String {
        amount.formatted(.currency(code: "USD").precision(.fractionLength(2...6)).locale(language.locale))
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
        case .reserved: language.text("처리 중 · 예상액", "Pending estimate")
        case .reported: language.text("제공업체 사용량 기준", "Provider-reported usage")
        case .estimated: language.text("추정", "Estimated")
        case .uncertain: language.text("결과 미확인", "Unconfirmed")
        }
    }
}
