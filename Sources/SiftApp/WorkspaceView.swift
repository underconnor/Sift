import SwiftUI
import SiftCore

struct WorkspaceView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var categoryName = ""
    @State private var deleteTarget: RecordingDocument?
    @State private var showTable = false

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
        } content: {
            library
                .navigationSplitViewColumnWidth(min: 260, ideal: 310, max: 450)
        } detail: {
            if let document = model.selectedDocument {
                RecordingDetailView(document: document).id(document.id)
            } else {
                welcome
            }
        }
        .searchable(text: $model.search, placement: .sidebar, prompt: "녹음, 전사, 메모 검색")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if model.recordingID != nil {
                    Button { Task { await model.stopRecording() } } label: { Label(model.recordingNeedsSave ? "저장 다시 시도" : "녹음 중지", systemImage: model.recordingNeedsSave ? "arrow.clockwise" : "stop.circle.fill") }
                        .tint(.red)
                        .disabled(model.startingRecording || model.stoppingRecording)
                } else {
                    Button { model.showRecordingSetup = true } label: { Label("새 녹음", systemImage: "plus") }
                }
            }
        }
        .sheet(isPresented: $model.showRecordingSetup) { RecordingSetupView().environmentObject(model) }
        .sheet(isPresented: Binding(get: { model.showCloudConsent }, set: { if !$0 { model.dismissCloudConsent() } })) { CloudConsentView().environmentObject(model) }
        .sheet(isPresented: $model.showCategorySetup) {
            VStack(alignment: .leading, spacing: 20) {
                Text("새 카테고리").font(.title2.bold())
                TextField("예: 강의, 인터뷰, 아이디어", text: $categoryName).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("취소") { model.showCategorySetup = false }
                    Button("만들기") { model.addCategory(name: categoryName); categoryName = ""; model.showCategorySetup = false }
                        .buttonStyle(.borderedProminent).disabled(categoryName.trimmingCharacters(in: .whitespaces).isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }.padding(28).frame(width: 380)
        }
        .alert("확인이 필요합니다", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("확인") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .confirmationDialog("녹음을 삭제할까요?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible) {
            Button("녹음과 자료 삭제", role: .destructive) { if let document = deleteTarget { model.deleteRecording(document.id) }; deleteTarget = nil }
            Button("취소", role: .cancel) { deleteTarget = nil }
        } message: { Text("원본 오디오, 전사, 첨부 자료가 함께 삭제됩니다.") }
        .onChange(of: model.selection) { _, _ in model.stopPlayback(); model.transcriptSearch = "" }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "waveform.path").font(.title2.weight(.semibold)).foregroundStyle(Color.siftAccent)
                Text("Sift").font(.system(size: 23, weight: .semibold, design: .rounded))
                Spacer()
            }.padding(.horizontal, 18).padding(.top, 28).padding(.bottom, 24)
            List(selection: $model.filter) {
                Section("라이브러리") {
                    Label("모든 녹음", systemImage: "square.stack.3d.up").tag(LibraryFilter.all)
                    Label("즐겨찾기", systemImage: "star").tag(LibraryFilter.favorites)
                    Label("최근 7일", systemImage: "clock").tag(LibraryFilter.recent)
                }
                Section {
                    ForEach(model.categories) { category in
                        Label(category.name, systemImage: "folder").tag(LibraryFilter.category(category.id))
                            .contextMenu { Button("카테고리 삭제", role: .destructive) { model.removeCategory(category) } }
                    }
                    Button { model.showCategorySetup = true } label: { Label("카테고리 추가", systemImage: "plus") }.buttonStyle(.plain).foregroundStyle(.secondary)
                } header: { Text("카테고리") }
            }.listStyle(.sidebar)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 14) {
                Button { model.importAudio() } label: { Label("오디오 가져오기", systemImage: "square.and.arrow.down") }.buttonStyle(.plain)
                SettingsLink { Label("설정", systemImage: "gearshape") }.buttonStyle(.plain)
                HStack(spacing: 5) {
                    Image(systemName: "internaldrive")
                    Text("이 Mac에 저장됨")
                }.font(.caption).foregroundStyle(.tertiary)
            }.font(.callout).foregroundStyle(.secondary).padding(20)
        }
    }

    private var library: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(model.filterTitle).font(.title3.weight(.semibold))
                Spacer()
                Text("\(model.visibleDocuments.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { showTable.toggle() } label: { Image(systemName: showTable ? "list.bullet" : "tablecells") }.buttonStyle(.plain).foregroundStyle(.secondary).help(showTable ? "목록으로 보기" : "표로 보기")
            }.padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 14)
            if model.visibleDocuments.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: model.search.isEmpty ? "waveform" : "magnifyingglass").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
                    Text(model.search.isEmpty ? "아직 녹음이 없습니다" : "검색 결과가 없습니다").font(.callout).foregroundStyle(.secondary)
                    if model.search.isEmpty { Button("첫 녹음 시작") { model.showRecordingSetup = true }.buttonStyle(.bordered) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if showTable {
                Table(model.visibleDocuments, selection: $model.selection) {
                    TableColumn("제목") { document in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(document.title).font(.callout).lineLimit(1)
                            Text(document.createdAt.formatted(date: .abbreviated, time: .omitted)).font(.caption2).foregroundStyle(.secondary)
                        }.padding(.vertical, 5)
                    }
                    TableColumn("길이") { document in Text(durationLabel(document.duration)).font(.caption.monospacedDigit()) }.width(55)
                }.tableStyle(.inset)
            } else {
                List(selection: $model.selection) {
                    ForEach(model.visibleDocuments) { document in
                        RecordingRow(document: document, isRecording: model.recordingID == document.id && !model.recordingNeedsSave, isBusy: model.busyRecordings.contains(document.id), isSelected: model.selection == document.id)
                            .tag(document.id)
                            .contextMenu {
                                Button(document.isFavorite ? "즐겨찾기 해제" : "즐겨찾기") { model.patch(id: document.id) { $0.isFavorite.toggle() } }
                                Button("Finder에서 보기") { model.revealRecording(document) }
                                Button("전사 내보내기…") { model.exportTranscript(document) }
                                Divider()
                                Button("삭제…", role: .destructive) { deleteTarget = document }
                                    .disabled(model.recordingID == document.id || model.busyRecordings.contains(document.id))
                            }
                    }
                }.listStyle(.inset).scrollContentBackground(.hidden)
            }
            if let id = model.recordingID, let recording = model.documents.first(where: { $0.id == id }) {
                Button { model.selection = id } label: {
                    HStack(spacing: 10) {
                        Circle().fill(model.recordingNeedsSave ? .orange : .red).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.recordingStatus).font(.caption.weight(.medium))
                            Text(recording.title).font(.caption2).lineLimit(1)
                        }
                        Spacer()
                        Text(durationLabel(model.capture.elapsed)).font(.caption.monospacedDigit())
                    }.padding(14).background(Color.red.opacity(0.06))
                }.buttonStyle(.plain)
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 25).fill(Color.siftAccent.opacity(0.08)).frame(width: 100, height: 100)
                Image(systemName: "waveform.and.magnifyingglass").font(.system(size: 42, weight: .light)).foregroundStyle(Color.siftAccent)
            }
            VStack(spacing: 10) {
                Text("대화가, 정리가 되다.").font(.system(size: 30, weight: .semibold))
                Text("지금 듣는 이야기를 기록하고,\n필요한 순간을 다시 찾아보세요.")
                    .font(.system(size: 15)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(4)
            }
            HStack(spacing: 12) {
                Button { model.showRecordingSetup = true } label: { Label("새 녹음", systemImage: "mic") }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("오디오 가져오기") { model.importAudio() }.buttonStyle(.bordered).controlSize(.large)
            }.padding(.top, 8)
            HStack(spacing: 24) {
                Label("실시간 자막", systemImage: "captions.bubble")
                Label("화자별 타임라인", systemImage: "person.2")
                Label("자료와 함께", systemImage: "doc.on.doc")
            }.font(.caption).foregroundStyle(.tertiary).padding(.top, 24)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
    }
}

struct RecordingRow: View {
    let document: RecordingDocument
    let isRecording: Bool
    let isBusy: Bool
    let isSelected: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "waveform").foregroundColor(isRecording ? Color.red : (isSelected ? nil : .siftAccent)).font(.callout)
                Text(document.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                Spacer(minLength: 0)
                if document.isFavorite { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange) }
            }
            if let first = document.displaySegments.first { Text(first.text).font(.caption).foregroundColor(isSelected ? nil : .secondary).opacity(isSelected ? 0.88 : 1).lineLimit(2) }
            HStack(spacing: 6) {
                Text(document.createdAt.formatted(date: .abbreviated, time: .omitted))
                Text("·")
                Text(durationLabel(document.duration)).monospacedDigit()
                Spacer()
                if isBusy { ProgressView().controlSize(.mini) }
                else if isRecording { Text("REC").foregroundStyle(.red).fontWeight(.medium) }
                else if document.status == .failed { Image(systemName: "exclamationmark.circle").foregroundStyle(.orange) }
                else if !document.attachments.isEmpty { Image(systemName: "paperclip") }
            }.font(.system(size: 10)).foregroundColor(isSelected ? nil : .secondary).opacity(isSelected ? 0.8 : 1)
        }.padding(.vertical, 10).padding(.horizontal, 2)
    }
}
