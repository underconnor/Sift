import SwiftUI
import SiftCore

extension SummaryStyle {
    func title(_ language: InterfaceLanguage) -> String {
        switch self {
        case .standard: language.text("기본 요약", "Summary")
        case .concise: language.text("간결한 요약", "Brief summary")
        case .detailed: language.text("상세 요약", "Detailed summary")
        }
    }
}

/// Keep the previous text readable while a new version is being generated.
struct SummaryReader: View {
    @Environment(\.interfaceLanguage) private var language
    @State private var reviewing: UUID?
    @State private var showsHistory = false
    @State private var copied = false
    let document: RecordingDocument
    let provider: String?
    let running: SummaryStyle?
    let disabled: Bool
    @Binding var includeReferences: Bool
    let generate: (SummaryStyle) -> Void

    private var version: SummaryRevision? {
        document.summaryRevisions.first { $0.id == reviewing } ?? document.summaryRevisions.last
    }

    private var bodyText: String { version?.content ?? document.summary }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Text((version?.style ?? .standard).title(language))
                    .font(.system(size: 18, weight: .semibold))
                if let date = version?.createdAt {
                    Text(date.formatted(.dateTime.month().day().hour().minute().locale(language.locale)))
                        .font(SiftTypography.secondary).foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                if document.summaryRevisions.count > 1 {
                    Button { showsHistory = true } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }.buttonStyle(ReaderButtonStyle())
                        .accessibilityLabel(language.text("요약 이력", "Summary history"))
                        .help(language.text("요약 이력", "Summary history"))
                        .popover(isPresented: $showsHistory, arrowEdge: .bottom) { history }
                }
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(bodyText, forType: .string)
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }.buttonStyle(ReaderButtonStyle())
                    .accessibilityLabel(language.text("요약 복사", "Copy summary"))
                    .help(language.text("요약 복사", "Copy summary"))
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(1.6))
                        copied = false
                    }
            }
            if reviewing != nil {
                Button(language.text("최신 요약으로 돌아가기", "Back to latest summary")) { reviewing = nil }
                    .buttonStyle(.link)
            }
            Text(verbatim: bodyText).textSelection(.enabled)
                .font(.system(size: 16)).lineSpacing(7).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider().padding(.top, 5)
            VStack(alignment: .leading, spacing: 11) {
                if let provider {
                    Text(language.text("원본 전사를 \(provider)에 보내 다시 요약합니다.", "Send the original transcript to \(provider) for a new summary."))
                        .font(SiftTypography.secondary).foregroundStyle(.secondary)
                    if !document.attachments.isEmpty {
                        Toggle(language.text("첨부 자료의 용어 포함", "Include reference terms"), isOn: $includeReferences)
                            .font(SiftTypography.secondary).disabled(running != nil)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { controls }.fixedSize()
                    VStack(alignment: .leading, spacing: 8) { controls }
                }.disabled(disabled || running != nil)
            }
        }
        .onChange(of: document.summaryRevisions.last?.id) { _, _ in reviewing = nil }
    }

    @ViewBuilder private var controls: some View {
        let style = version?.style ?? .standard
        if style != .concise {
            action(.concise, "text.alignleft", language.text("더 간결하게", "More concise"))
        }
        if style != .standard {
            action(.standard, "text.aligncenter", language.text("기본 길이로", "Standard length"))
        }
        if style != .detailed {
            action(.detailed, "text.justify.left", language.text("더 구체적으로", "More detail"))
        }
        action(style, "arrow.clockwise", language.text("다시 요약", "Regenerate"))
    }

    private func action(_ style: SummaryStyle, _ symbol: String, _ title: String) -> some View {
        Button { generate(style) } label: {
            HStack(spacing: 6) {
                if running == style { ProgressView().controlSize(.small) }
                else { Image(systemName: symbol) }
                Text(title)
            }
        }.buttonStyle(ReaderButtonStyle())
    }

    private var history: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                Text(language.text("요약 이력", "Summary history")).font(.headline).padding(9)
                ForEach(document.summaryRevisions.reversed()) { item in
                    Button {
                        reviewing = item.id == document.summaryRevisions.last?.id ? nil : item.id
                        showsHistory = false
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(item.style.title(language)).fontWeight(.medium)
                                Spacer()
                                Text(item.createdAt.formatted(.dateTime.month().day().hour().minute().locale(language.locale)))
                                    .foregroundStyle(.secondary)
                                if version?.id == item.id { Image(systemName: "checkmark") }
                            }
                            Text(verbatim: item.content).font(SiftTypography.secondary).foregroundStyle(.secondary).lineLimit(2)
                        }.padding(10).contentShape(Rectangle())
                            .background(version?.id == item.id ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain)
                }
            }.padding(10)
        }.frame(width: 334, height: min(370, 78 + CGFloat(document.summaryRevisions.count) * 90))
    }
}
