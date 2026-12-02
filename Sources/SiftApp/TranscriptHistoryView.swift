import SwiftUI
import SiftCore

struct TranscriptHistoryView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    let document: RecordingDocument
    @State private var selected: String?
    @State private var pending: Revision?
    @State private var restoreError: String?

    private struct Revision: Identifiable {
        let id: String
        let name: String
        let active: Bool
        let segments: [TranscriptSegment]
        let choice: TranscriptHistoryChoice

        var isReference: Bool {
            if case .reference = choice { return true }
            return false
        }
    }

    private var revisions: [Revision] {
        var items = [Revision]()
        let current = document.activeFinalSegments.first
        let live = document.segments.filter { $0.origin == .live }
        if !live.isEmpty {
            items.append(.init(id: "live", name: language.text("녹음 중 자막", "Live captions"), active: current == nil, segments: live, choice: .live))
        }
        let finals = document.segments.filter { $0.origin == .final }
        let groups = Dictionary(grouping: finals, by: \.revisionID)
        var seen = Set<UUID?>()
        for segment in finals where seen.insert(segment.revisionID).inserted {
            let revision = segment.revisionID
            items.append(.init(id: revision?.uuidString ?? "legacy", name: language.text("전사 \(seen.count)", "Transcript \(seen.count)"),
                active: current != nil && current?.revisionID == revision, segments: groups[revision] ?? [], choice: .final(revision)))
        }
        for (index, rows) in document.contextualHistory.enumerated() where rows != document.contextualSegments {
            items.append(.init(id: "context-\(index)", name: language.text("용어 검토 이력 \(index + 1)", "Reference history \(index + 1)"), active: false, segments: rows, choice: .reference(rows)))
        }
        if !document.contextualSegments.isEmpty {
            items.append(.init(id: "context-current", name: language.text("현재 용어 검토", "Current reference pass"), active: true,
                               segments: document.contextualSegments, choice: .reference(document.contextualSegments)))
        }
        return items.reversed()
    }

    var body: some View {
        let items = revisions
        let chosen = items.first { $0.id == selected } ?? items.first
        VStack(alignment: .leading, spacing: 16) {
            Text(language.text("전사 이력", "Transcript history")).font(.title2.weight(.semibold))
            Text(language.text("각 전사 작업이 만든 원문입니다. 현재 전사의 사용자 수정은 녹음 문서에서 볼 수 있습니다.", "Original text from each transcription pass. Your edits to the current transcript remain in the recording document."))
                .font(.system(size: 13)).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 20) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(items) { revision in
                            Button { selected = revision.id; restoreError = nil } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(revision.name).fontWeight(.medium)
                                    if revision.active { Text(language.text("현재 사용 중", "Current")).font(.system(size: 12)).foregroundStyle(.secondary) }
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                    .background(chosen?.id == revision.id ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 150)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(chosen?.segments ?? []) { segment in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(durationLabel(segment.start)).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary)
                                Text(segment.text).font(.system(size: 15)).textSelection(.enabled)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let restoreError { Text(restoreError).foregroundStyle(.secondary).font(.callout) }
            HStack {
                if let chosen, !chosen.active {
                    Button(actionTitle(for: chosen)) { pending = chosen }
                        .disabled(!model.canChangeTranscriptHistory(id: document.id))
                }
                Spacer()
                Button(language.text("완료", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(26).frame(width: 760, height: 520)
            .confirmationDialog(language.text("이 버전을 사용하시겠습니까?", "Use this version?"),
                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible, presenting: pending) { revision in
                Button(actionTitle(for: revision)) {
                    if model.restoreTranscriptHistory(id: document.id, choice: revision.choice) { dismiss() }
                    else { restoreError = language.text("버전을 변경하지 못했습니다. 현재 작업과 저장 위치를 확인해 주세요.", "The version could not be changed. Check the ongoing work and the save location.") }
                }
                Button(language.text("취소", "Cancel"), role: .cancel) {}
            } message: { revision in
                Text(revision.isReference
                    ? language.text("현재 및 이전 용어 검토 내용이 이력에 보관됩니다. 녹음 문서에는 현재 전사가 계속 표시됩니다.", "Both reference versions stay in history. The recording continues to show its current transcript.")
                    : language.text("녹음 문서와 내보내기에 선택한 전사가 표시됩니다. 기존 전사와 수정 이력은 보관되며, 연결된 수정 사항은 해당 발화에 표시됩니다.", "The recording and exports will use the selected transcript. All versions and edits are kept. Linked corrections appear with their segments."))
            }
    }

    private func actionTitle(for revision: Revision) -> String {
        revision.isReference ? language.text("현재 용어 검토로 사용", "Use as current reference") : language.text("현재 전사로 사용", "Make current transcript")
    }
}
