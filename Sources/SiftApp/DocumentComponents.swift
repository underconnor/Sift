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
    static let sidebar = Font.system(size: 13)
    static let body = Font.system(size: 14)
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
            configuration.icon.font(.system(size: 14, weight: .semibold)).frame(width: 17)
            configuration.title
        }
    }
}

struct DocumentNavigation: View {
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
                .accessibilityLabel(searching ? "전사 검색 닫기" : "이 녹음에서 찾기")
                .help("이 녹음에서 찾기 (⌥⌘F)")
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
                    Text(tab.rawValue)
                        .font(.body.weight(selection == tab ? .semibold : .regular))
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
        .accessibilityLabel("녹음 문서 탐색")
    }
}

struct TranscriptPassage: View {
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
                if let speaker = segment.visibleSpeaker {
                    Text(speaker).font(.callout.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                        .contextMenu { if segment.speakerID != nil { renameButton } }
                }
                Button(durationLabel(segment.start), action: play)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .buttonStyle(.plain).disabled(!canPlay)
                    .accessibilityLabel("\(durationLabel(segment.start))부터 재생")
                    .help("이 시점부터 재생")
                if !segment.isFinal { Text(isRecording ? "인식 중" : "실시간 자막 · 미확정").font(.caption).foregroundStyle(.secondary) }
                else if segment.origin == .edited { Text("수정됨").font(.caption).foregroundStyle(.secondary) }
                else if segment.origin == .live { Text("실시간 자막").font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                Menu {
                    editButton
                    if segment.speakerID != nil { renameButton }
                    if let inspect { Button("원래 발화 보기…", systemImage: "clock.arrow.circlepath", action: inspect) }
                } label: { Image(systemName: "ellipsis").fontWeight(.semibold).frame(width: 26, height: 22) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(.secondary).accessibilityLabel("\(durationLabel(segment.start)) 발화 작업")
                .help("발화 작업")
            }
            Text(highlightedText)
                .font(SiftTypography.body).lineSpacing(4)
                .textSelection(.enabled)
                .foregroundStyle(segment.isFinal ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
                .contextMenu { editButton }
                .help(segment.origin == .edited ? "수정한 전사" : (segment.origin == .live ? "실시간 자막" : "최종 전사"))
        }
        .overlay(alignment: .leading) {
            if isPlaying {
                Capsule().fill(.tint).frame(width: 2).offset(x: -11).accessibilityHidden(true)
            }
        }
        .accessibilityValue(isPlaying ? "현재 재생 중" : "")
    }

    private var editButton: some View {
        Button("전사 수정…", systemImage: "pencil", action: edit).disabled(!canEdit)
    }

    private var renameButton: some View {
        Button("화자 이름 바꾸기…", systemImage: "person", action: rename).disabled(!canEdit)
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
    var visibleSpeaker: String? {
        let trimmed = speakerName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let speakerID, speakerID.hasPrefix("local-"), let suffix = speakerID.split(separator: "-").last,
           trimmed == "화자 \(suffix)" { return "추정 화자 \(suffix)" }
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
