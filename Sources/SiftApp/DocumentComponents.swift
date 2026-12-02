import SwiftUI
import SiftCore

/// Retain failed drafts for this app session, including when the reader switches documents.
@MainActor
final class DocumentTextWriter {
    struct Draft {
        var title: String?
        var notes: String?
        var tags: String?
    }

    static let shared = DocumentTextWriter()
    private(set) var pending: [UUID: Draft] = [:]
    private var saves: [UUID: Task<Void, Never>] = [:]

    func update(_ field: WritableKeyPath<Draft, String?>, to text: String, id: UUID, model: WorkspaceModel) {
        pending[id, default: Draft()][keyPath: field] = text
        saves[id]?.cancel()
        saves[id] = Task {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            flush(id, model: model)
        }
    }

    func flush(_ id: UUID, model: WorkspaceModel) {
        saves.removeValue(forKey: id)?.cancel()
        guard let draft = pending[id] else { return }
        guard model.restoreDocumentForRetry(id: id) else { return }
        let saved = model.patch(id: id) { doc in
            if let title = draft.title {
                doc.title = title
                doc.titleEditedByUser = true
            }
            if let notes = draft.notes { doc.notes = notes }
            if let tags = draft.tags {
                doc.tags = tags.components(separatedBy: ",").map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }.filter { !$0.isEmpty }
            }
        }
        if saved { pending[id] = nil }
    }

    @discardableResult
    func flushAll(model: WorkspaceModel) -> Bool {
        for id in Array(pending.keys) { flush(id, model: model) }
        return pending.isEmpty
    }

    func discard(_ id: UUID) {
        saves.removeValue(forKey: id)?.cancel()
        pending[id] = nil
    }
}

enum SiftTypography {
    static let sidebar = Font.system(size: 14)
    static let body = Font.system(size: 15)
    static let secondary = Font.system(size: 13)
    static let title = Font.system(size: 23, weight: .semibold)
}

extension View {
    func documentColumn() -> some View {
        frame(maxWidth: 740, alignment: .leading)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity)
    }
}

struct SidebarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.font(.system(size: 15, weight: .medium)).frame(width: 17)
            configuration.title
        }
    }
}

extension DocumentTab {
    func title(in language: InterfaceLanguage) -> String {
        switch self {
        case .transcript: language.text(rawValue, "Transcript")
        case .summary: language.text(rawValue, "Summary")
        case .notes: language.text(rawValue, "Notes")
        case .references: language.text(rawValue, "References")
        case .context: language.text(rawValue, "Term review")
        }
    }
}

struct DocumentNavigation: View {
    @Environment(\.interfaceLanguage) private var language
    @Binding var selection: DocumentTab
    let searching: Bool
    let showsContext: Bool
    let toggleSearch: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                tabs.fixedSize()
                ScrollView(.horizontal) { tabs }.scrollIndicators(.hidden)
            }
            Spacer(minLength: 0)
            if selection == .transcript {
                Button(action: toggleSearch) {
                    Image(systemName: "magnifyingglass").fontWeight(.semibold)
                        .frame(width: 28, height: 28)
                        .background(searching ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(searching ? .primary : .secondary)
                .accessibilityLabel(searching ? language.text("전사 검색 닫기", "Close transcript search") : language.text("이 녹음에서 찾기", "Find in recording"))
                .help(language.text("이 녹음에서 찾기 (⌥⌘F)", "Find in recording (⌥⌘F)"))
                .keyboardShortcut("f", modifiers: [.command, .option])
            }
        }
        .documentColumn()
        .overlay(alignment: .bottom) { Divider() }
    }

    private var tabs: some View {
        HStack(spacing: 16) {
            ForEach(DocumentTab.allCases.filter { $0 != .context || showsContext || selection == .context }, id: \.self) { tab in
                Button { selection = tab } label: {
                    Text(tab.title(in: language))
                        .font(SiftTypography.sidebar.weight(selection == tab ? .semibold : .regular))
                        .foregroundStyle(selection == tab ? .primary : .secondary)
                        .fixedSize()
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if selection == tab { Capsule().fill(.primary).frame(height: 2) }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.text("녹음 문서 탐색", "Recording sections"))
    }
}

struct TranscriptPassage: View {
    @Environment(\.interfaceLanguage) private var language
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let segment: TranscriptSegment
    let query: String
    let isRecording: Bool
    let isPlaying: Bool
    let canPlay: Bool
    let canEdit: Bool
    let play: () -> Void
    let edit: () -> Void
    let rename: () -> Void
    let inspect: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                if let speaker = segment.visibleSpeaker(in: language) {
                    Text(speaker).font(SiftTypography.secondary.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                        .contextMenu { if segment.speakerID != nil { renameButton } }
                }
                Button(durationLabel(segment.start), action: play)
                    .font(SiftTypography.secondary.monospacedDigit()).foregroundStyle(.secondary)
                    .buttonStyle(.plain).disabled(!canPlay)
                    .accessibilityLabel(language.text("\(durationLabel(segment.start))부터 재생", "Play from \(durationLabel(segment.start))"))
                    .help(language.text("이 시점부터 재생", "Play from here"))
                if !segment.isFinal { Text(isRecording ? language.text("인식 중", "Listening") : language.text("실시간 자막 · 미확정", "Live caption · provisional")).font(SiftTypography.secondary).foregroundStyle(.secondary) }
                else if segment.origin == .edited { Text(language.text("수정됨", "Edited")).font(SiftTypography.secondary).foregroundStyle(.secondary) }
                else if segment.origin == .live { Text(language.text("실시간 자막", "Live caption")).font(SiftTypography.secondary).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                Menu {
                    editButton
                    if segment.speakerID != nil { renameButton }
                    if let inspect { Button(language.text("원래 발화 보기…", "View original passage…"), systemImage: "clock.arrow.circlepath", action: inspect) }
                } label: { Image(systemName: "ellipsis").fontWeight(.semibold).frame(width: 26, height: 22) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(.secondary).accessibilityLabel(language.text("\(durationLabel(segment.start)) 발화 작업", "Passage actions at \(durationLabel(segment.start))"))
                .help(language.text("발화 작업", "Passage actions"))
            }
            Text(highlightedText)
                .font(SiftTypography.body).lineSpacing(4)
                .textSelection(.enabled)
                .foregroundStyle(segment.isFinal ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
                .contextMenu { editButton }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: segment.isFinal)
                .help(segment.origin == .edited ? language.text("수정한 전사", "Edited transcript") : (segment.origin == .live ? language.text("실시간 자막", "Live caption") : language.text("최종 전사", "Final transcript")))
        }
        .overlay(alignment: .leading) {
            if isPlaying {
                Capsule().fill(.tint).frame(width: 2).offset(x: -11).accessibilityHidden(true)
            }
        }
        .accessibilityValue(isPlaying ? language.text("현재 재생 중", "Now playing") : "")
    }

    private var editButton: some View {
        Button(language.text("전사 수정…", "Edit passage…"), systemImage: "pencil", action: edit).disabled(!canEdit)
    }

    private var renameButton: some View {
        Button(language.text("화자 이름 바꾸기…", "Rename speaker…"), systemImage: "person", action: rename).disabled(!canEdit)
    }

    private var highlightedText: AttributedString {
        var text = AttributedString(segment.text)
        guard !query.isEmpty else { return text }
        var start = text.startIndex
        while start < text.endIndex,
              let range = text[start...].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[range].backgroundColor = Color(nsColor: .findHighlightColor)
            text[range].foregroundColor = .black
            start = range.upperBound
        }
        return text
    }
}

extension TranscriptSegment {
    var visibleSpeaker: String? { visibleSpeaker(in: .ko) }

    func visibleSpeaker(in language: InterfaceLanguage) -> String? {
        let trimmed = speakerName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let speakerID, speakerID.hasPrefix("local-"), let suffix = speakerID.split(separator: "-").last,
           trimmed == "화자 \(suffix)" { return language.text("추정 화자 \(suffix)", "Estimated speaker \(suffix)") }
        if let speakerID, speakerID.hasPrefix("part-"),
           let separator = speakerID.firstIndex(of: ":") {
            let part = String(speakerID[speakerID.index(speakerID.startIndex, offsetBy: 5)..<separator])
            let speaker = String(speakerID[speakerID.index(after: separator)...])
            if trimmed == "구간 \(part) · 화자 \(speaker)" {
                return language.text("구간 \(part) · 화자 \(speaker)", "Part \(part) · Speaker \(speaker)")
            }
        }
        return (trimmed?.isEmpty == false ? trimmed : speakerID)
    }
}

struct PlaybackSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        if reduceTransparency {
            content.background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay { shape.strokeBorder(.quaternary) }
        } else {
            modernSurface(content, shape: shape)
        }
    }

    @ViewBuilder
    private func modernSurface(_ content: Content, shape: RoundedRectangle) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(.quaternary) }
        }
        #else
        content.background(.regularMaterial, in: shape)
            .overlay { shape.strokeBorder(.quaternary) }
        #endif
    }
}
