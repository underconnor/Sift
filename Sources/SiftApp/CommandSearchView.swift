import SwiftUI
import SiftCore

struct CommandSearchView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [LibrarySearchItem] = []
    @State private var selection: UUID?
    @State private var loading = true
    @State private var resultsQuery: String?
    @State private var pendingSubmissionQuery: String?
    let open: (LibrarySearchItem, String) -> Void

    private var refreshKey: String { "\(query)\u{0}\(model.searchContentRevision)" }
    // Keep same-query rows usable while live text refreshes in the background.
    private var resultsAreCurrent: Bool { resultsQuery == query }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary)
                CommandSearchField(text: $query, placeholder: language.text("제목, 전사, 메모 검색", "Search titles, transcripts and notes"),
                                   move: move, submit: openSelection, cancel: { dismiss() }).frame(height: 26)
                if loading { ProgressView().controlSize(.small) }
                Button { dismiss() } label: {
                    Text("esc").font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 4).background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                    .accessibilityLabel(language.text("검색 닫기", "Close search"))
            }.padding(20)
            Divider()
            if results.isEmpty {
                VStack(spacing: 10) {
                    if loading { ProgressView().controlSize(.small) }
                    Text(loading ? language.text("검색 중…", "Searching…") : (query.isEmpty ? language.text("아직 녹음이 없습니다", "No recordings yet") : language.text("검색 결과가 없습니다", "No matches")))
                        .font(.system(size: 15, weight: .medium))
                    Text(language.text("녹음의 제목, 전사, 요약과 메모에서 찾습니다.", "Searches recording titles, transcripts, summaries and notes."))
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                List(results, selection: $selection) { item in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: symbol(item.field)).font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary).frame(width: 20).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.title.isEmpty ? language.text("제목 없는 녹음", "Untitled recording") : item.title)
                                .font(.system(size: 15, weight: .medium)).lineLimit(1)
                            if !item.snippet.isEmpty {
                                Text(item.snippet).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 8)
                        if let time = item.time { Text(durationLabel(time)).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary) }
                    }.padding(.vertical, 7).tag(item.id).id(item.id).contentShape(Rectangle())
                        .onTapGesture(count: 2) { choose(item) }
                        .accessibilityAction(named: Text(language.text("녹음 열기", "Open recording"))) { choose(item) }
                }.listStyle(.plain)
                    .onSubmit { openSelection() }
                    .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
            Divider()
            HStack(spacing: 9) {
                Text(language.text("↑↓ 이동 · Return 열기", "↑↓ navigate · Return open"))
                Spacer()
                if model.searchIndexProgress != nil {
                    ProgressView().controlSize(.mini)
                    Text(language.text("색인 생성 중", "Indexing"))
                } else if model.searchIndexStatistics?.isReady != true {
                    Button(language.text("검색 색인 만들기", "Build search index")) { model.rebuildSearchIndex() }.buttonStyle(.plain)
                } else {
                    Label(language.text("이 Mac에서 검색", "Searches this Mac"), systemImage: "internaldrive")
                }
                Button(language.text("열기", "Open"), action: openSelection)
                    .keyboardShortcut(.defaultAction).disabled(!resultsAreCurrent || selection == nil)
            }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.vertical, 12)
        }.frame(width: 680, height: 470)
            .task(id: refreshKey) {
                let requestedKey = refreshKey
                let requestedQuery = query
                loading = true
                if pendingSubmissionQuery != requestedQuery { pendingSubmissionQuery = nil }
                if !requestedQuery.isEmpty && requestedQuery != resultsQuery { try? await Task.sleep(for: .milliseconds(120)) }
                guard !Task.isCancelled else { return }
                let found = await model.findRecordings(requestedQuery)
                guard !Task.isCancelled, requestedKey == refreshKey else { return }
                results = found
                if !results.contains(where: { $0.id == selection }) { selection = results.first?.id }
                resultsQuery = requestedQuery
                loading = false
                if pendingSubmissionQuery == requestedQuery {
                    pendingSubmissionQuery = nil
                    openSelection()
                }
            }
    }

    private func move(_ direction: MoveCommandDirection) {
        guard resultsAreCurrent, !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == selection } ?? 0
        switch direction {
        case .up: selection = results[max(0, current - 1)].id
        case .down: selection = results[min(results.count - 1, current + 1)].id
        default: break
        }
    }
    private func openSelection() {
        guard resultsAreCurrent else { pendingSubmissionQuery = query; return }
        if let item = results.first(where: { $0.id == selection }) { choose(item) }
    }
    private func choose(_ item: LibrarySearchItem) {
        guard resultsAreCurrent else { return }
        open(item, query)
        dismiss()
    }
    private func symbol(_ field: String) -> String {
        switch field { case "notes": "note.text"; case "summary": "text.alignleft"; case "tags": "tag"; case "transcript": "waveform"; default: "doc.text" }
    }
}

private struct CommandSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let move: (MoveCommandDirection) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> SearchField {
        let field = SearchField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 17)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        return field
    }
    func updateNSView(_ field: SearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
    }
    final class SearchField: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                window.makeFirstResponder(self)
            } }
        }
    }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommandSearchField
        init(_ parent: CommandSearchField) { self.parent = parent }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.text = field.stringValue }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            // Let the input method handle navigation/confirmation of an unfinished Hangul composition.
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.move(.up)
            case #selector(NSResponder.moveDown(_:)): parent.move(.down)
            case #selector(NSResponder.insertNewline(_:)): parent.submit()
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel()
            default: return false
            }
            return true
        }
    }
}
