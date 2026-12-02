import SwiftUI
import SiftCore

struct WorkspaceView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var categoryName = ""
    @State private var deleteTarget: RecordingDocument?
    @State private var showTable = false
    @State private var lastTabs: [UUID: DocumentTab] = [:]
    @State private var collapsedCategories: Set<UUID?> = []
    @FocusState private var searching: Bool

    private var recordingSelection: Binding<UUID?> {
        Binding(get: { showTable ? nil : model.selection }, set: { value in
            if let value { select(value) }
        })
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 207, ideal: 248, max: 330)
        } detail: {
            VStack(spacing: 0) {
                if let message = model.captureInterruption {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Label("녹음 중단", systemImage: "exclamationmark.circle").fontWeight(.semibold)
                        Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                        Spacer(minLength: 8)
                        if let id = model.lastRecordedID, showTable || model.selection != id {
                            Button("녹음 보기") {
                                select(id)
                                model.dismissCaptureInterruption()
                            }.buttonStyle(.borderless)
                        }
                        Button { model.dismissCaptureInterruption() } label: {
                            Image(systemName: "xmark").fontWeight(.medium)
                        }.buttonStyle(.plain).accessibilityLabel("녹음 중단 안내 닫기").help("닫기")
                    }
                    .font(.callout).padding(.horizontal, 20).padding(.vertical, 9)
                    Divider()
                }
                if showTable {
                    libraryTable
                } else if let document = model.selectedDocument {
                    RecordingDetailView(document: document).id(document.id)
                } else {
                    welcome
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.showCloudConsent }, set: { if !$0 { model.dismissCloudConsent() } })) {
            CloudConsentView().environmentObject(model)
        }
        .sheet(isPresented: $model.showCategorySetup) {
            VStack(alignment: .leading, spacing: 14) {
                Text("새 카테고리").font(.headline)
                TextField("카테고리 이름", text: $categoryName).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("취소") { model.showCategorySetup = false }.keyboardShortcut(.cancelAction)
                    Button("만들기") {
                        model.addCategory(name: categoryName); categoryName = ""; model.showCategorySetup = false
                    }.disabled(categoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                     .keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 330)
        }
        .alert("확인이 필요합니다", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("확인") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .confirmationDialog("녹음을 삭제할까요?", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible) {
            Button("녹음과 자료 삭제", role: .destructive) { if let document = deleteTarget { model.deleteRecording(document.id) }; deleteTarget = nil }
            Button("취소", role: .cancel) { deleteTarget = nil }
        } message: { Text("원본 오디오, 전사, 첨부 자료가 함께 삭제됩니다.") }
        .onChange(of: model.recordingID) { _, id in
            if id != nil { showTable = false; model.search = "" }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Button(action: recordingAction) {
                    Label(recordButtonTitle, systemImage: model.recordingID == nil ? "record.circle" : (model.recordingNeedsSave ? "arrow.clockwise" : "stop.circle.fill"))
                        .labelStyle(SidebarLabelStyle()).font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9).frame(height: 31).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .disabled(model.startingRecording || model.stoppingRecording)
                    .foregroundStyle(model.recordingID == nil ? Color.primary : .red)
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").fontWeight(.medium).foregroundStyle(.secondary)
                    TextField("녹음 검색", text: $model.search).textFieldStyle(.plain)
                        .focused($searching).accessibilityLabel("녹음, 전사, 메모 검색")
                    if !model.search.isEmpty {
                        Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("검색 지우기")
                    }
                }.font(SiftTypography.sidebar).padding(.horizontal, 9).frame(height: 28)
                    .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
            }.padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 14)
            HStack {
                Text("녹음").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("카테고리 추가…", systemImage: "folder.badge.plus") { model.showCategorySetup = true }
                    Button("오디오 가져오기…", systemImage: "square.and.arrow.down") { model.importAudio() }
                    Button("목록을 표로 보기", systemImage: "tablecells") { showTable = true }
                } label: { Label("라이브러리 작업", systemImage: "ellipsis").labelStyle(.iconOnly) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("라이브러리 작업")
            }.padding(.horizontal, 16).padding(.bottom, 4)
            groupedRecordings
            if let id = model.recordingID, id != model.selection || showTable {
                Button {
                    select(id)
                } label: {
                    Label("진행 중인 녹음 보기", systemImage: "waveform").font(.callout)
                }.buttonStyle(.borderless).padding(.horizontal, 16).padding(.vertical, 6)
            }
            if let selected = model.selectedLocalModel, !model.localModelInstalled || model.localDownloadProgress != nil {
                SidebarModelDownload(model: selected, progress: model.localDownloadProgress,
                                     download: model.downloadLocalModel, cancel: model.cancelLocalDownload)
                    .padding(.horizontal, 16).padding(.vertical, 6)
            }
            SettingsLink {
                Label("설정", systemImage: "gearshape").labelStyle(SidebarLabelStyle()).font(SiftTypography.sidebar)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).frame(height: 38).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }

    private var groupedRecordings: some View {
        let documents = model.visibleDocuments
        let validIDs = Set(model.categories.map(\.id))
        let groups = Dictionary(grouping: documents) { doc in doc.categoryID.flatMap { validIDs.contains($0) ? $0 : nil } }
        return List(selection: recordingSelection) {
            if !model.search.isEmpty && documents.isEmpty {
                Text("검색 결과가 없습니다").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.categories) { category in
                if model.search.isEmpty || groups[category.id] != nil {
                    Section(isExpanded: expansion(for: category.id)) {
                        ForEach(groups[category.id] ?? []) { row($0) }
                    } header: {
                        Text(category.name).font(.caption.weight(.semibold)).lineLimit(1)
                            .contextMenu {
                                Button("카테고리 삭제", role: .destructive) { model.removeCategory(category) }
                            }
                    }
                }
            }
            if let unfiled = groups[nil] {
                if model.categories.isEmpty {
                    ForEach(unfiled) { row($0) }
                } else {
                    Section("미분류", isExpanded: expansion(for: nil)) { ForEach(unfiled) { row($0) } }
                }
            }
        }.listStyle(.sidebar).environment(\.defaultMinListRowHeight, 28)
    }

    private func expansion(for category: UUID?) -> Binding<Bool> {
        Binding(get: { !model.search.isEmpty || !collapsedCategories.contains(category) }, set: { expanded in
            if expanded { collapsedCategories.remove(category) } else { collapsedCategories.insert(category) }
        })
    }

    private func row(_ document: RecordingDocument) -> some View {
        HStack(spacing: 6) {
            Text(document.title.isEmpty ? "제목 없는 녹음" : document.title)
                .font(SiftTypography.sidebar).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if document.pendingLocalFinalizationFrom != nil {
                Image(systemName: "clock").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .accessibilityLabel("전사 마무리 대기").help("전사 마무리 대기")
            }
            if model.recordingID == document.id {
                Image(systemName: model.recordingNeedsSave ? "exclamationmark.circle" : "record.circle")
                    .accessibilityLabel(model.recordingStatus)
            } else if model.busyRecordings.contains(document.id) {
                ProgressView().controlSize(.mini)
            } else if document.status == .failed {
                Image(systemName: "exclamationmark.circle").accessibilityLabel("확인 필요")
            }
        }.tag(document.id).help(document.title).contextMenu {
            Button("Finder에서 보기") { model.revealRecording(document) }
            Button("전사 내보내기…") { model.exportTranscript(document) }
            Divider()
            Button("삭제…", role: .destructive) { deleteTarget = document }
                .disabled(model.recordingID == document.id || model.busyRecordings.contains(document.id))
        }
    }

    private var libraryTable: some View {
        Table(model.visibleDocuments, selection: recordingSelection) {
            TableColumn("제목") { Text($0.title).lineLimit(1) }
            TableColumn("녹음 날짜") { Text($0.createdAt.formatted(date: .abbreviated, time: .shortened)) }
            TableColumn("길이") { Text(durationLabel($0.duration)).monospacedDigit() }.width(65)
        }.tableStyle(.inset).navigationTitle("녹음 목록")
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button { showTable = false } label: { Label("녹음으로 돌아가기", systemImage: "chevron.backward") }
                        .help("녹음으로 돌아가기")
                }
            }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform").font(.system(size: 26, weight: .medium)).foregroundStyle(.secondary)
            Text(model.documents.isEmpty ? "녹음이 없습니다" : "녹음을 선택하세요").font(.title3.weight(.medium))
            if model.documents.isEmpty {
                Button("녹음 시작", action: recordingAction).buttonStyle(.bordered)
                    .disabled(model.startingRecording || model.stoppingRecording)
                Button("오디오 가져오기…") { model.importAudio() }.buttonStyle(.link)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
    }

    private var recordButtonTitle: String {
        if model.recordingNeedsSave { return "저장 다시 시도" }
        if model.startingRecording { return "녹음 준비 중…" }
        if model.stoppingRecording { return "녹음 저장 중…" }
        return model.recordingID == nil ? "새 녹음" : "녹음 중지"
    }

    private func select(_ id: UUID) {
        showTable = false
        guard id != model.selection else { return }
        if let current = model.selection { lastTabs[current] = model.tab }
        model.selection = id
        model.tab = lastTabs[id] ?? .transcript
    }

    private func recordingAction() {
        showTable = false
        if model.recordingID == nil {
            if let current = model.selection { lastTabs[current] = model.tab }
            Task { await model.startRecording(title: "") }
        } else {
            Task { await model.stopRecording() }
        }
    }
}

private struct SidebarModelDownload: View {
    let model: LocalModelDescriptor
    let progress: Double?
    let download: () -> Void
    let cancel: () -> Void

    private var description: String {
        guard let bytes = model.downloadSizeBytes else { return model.displayName }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(model.displayName) · \(size)"
    }

    var body: some View {
        if let progress {
            let value = ModelDownloadProgress(progress)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.displayName).font(.callout.weight(.medium)).lineLimit(2)
                HStack {
                    Text(value.percentage).monospacedDigit()
                    Spacer()
                    Button("취소", action: cancel).buttonStyle(.borderless)
                        .accessibilityLabel("\(model.displayName) 다운로드 취소")
                }.font(.caption)
                ProgressView(value: value.fraction)
                    .accessibilityLabel("\(model.displayName) 다운로드")
                    .accessibilityValue(value.percentage)
            }
        } else {
            Button(action: download) {
                VStack(alignment: .leading, spacing: 3) {
                    Label("실시간 전사 모델 받기", systemImage: "arrow.down.circle").font(.callout)
                    Text(description).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("실시간 전사 모델 받기")
            .accessibilityValue(description)
        }
    }
}
