import SwiftUI
import SiftCore

struct PendingCloudResultsView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @State private var discardID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(language.text("저장 대기 중인 API 결과", "API results awaiting save")).font(.title2.weight(.semibold))
            Text(language.text("받은 응답은 앱에 남아 있습니다. 저장 위치를 복구한 뒤 다시 저장하세요. 재전송이나 추가 API 요청은 하지 않습니다.", "The received responses are still in the app. Restore the save location and retry. No new upload or API request is made."))
                .font(.system(size: 14)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(model.pendingCloudSaves.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                        VStack(alignment: .leading, spacing: 9) {
                            Text(model.pendingCloudTitles[id] ?? model.documents.first { $0.id == id }?.title ?? language.text("저장 대기 녹음", "Recording awaiting save"))
                                .font(.system(size: 16, weight: .medium)).lineLimit(2)
                            HStack {
                                Button(language.text("결과 저장 다시 시도", "Retry saving results")) { model.retryCloudSave(id: id) }
                                Spacer()
                                Button(language.text("이 응답 버리기…", "Discard this response…")) { discardID = id }.buttonStyle(.borderless)
                            }
                        }.padding(14).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            if let error = model.errorMessage { Text(error).font(.system(size: 13)).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack { Spacer(); Button(language.text("닫기", "Close")) { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(26).frame(width: 560, height: 400)
            .onChange(of: model.pendingCloudSaves.count) { _, count in if count == 0 { dismiss() } }
            .confirmationDialog(language.text("저장하지 못한 응답을 버릴까요?", "Discard the unsaved response?"), isPresented: Binding(get: { discardID != nil }, set: { if !$0 { discardID = nil } }), titleVisibility: .visible) {
                Button(language.text("응답 버리기", "Discard response"), role: .destructive) {
                    if let id = discardID { model.discardCloudResult(id: id) }
                    discardID = nil
                }
                Button(language.text("취소", "Cancel"), role: .cancel) { discardID = nil }
            } message: {
                Text(language.text("이 응답은 복구할 수 없습니다. 기존 원본 오디오와 저장된 전사·메모는 유지됩니다. 이미 처리된 API 비용은 취소되지 않습니다.", "This response cannot be recovered. Existing audio, saved transcripts and notes are kept. API charges already incurred are not refunded."))
            }
    }
}
