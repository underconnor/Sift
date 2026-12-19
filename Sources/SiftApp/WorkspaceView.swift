import SwiftUI
import SiftCore

struct WorkspaceView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @State private var deleteTarget: RecordingDocument?
    @State private var showTable = false
    @State private var renamedRecording: RecordingTitleRename?
    @State private var tableCategory: UUID?
    @State private var tableSort = LibrarySort.updated
    @State private var showingPendingResults = false
    @State private var lastTabs: [UUID: DocumentTab] = [:]
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @FocusState private var searching: Bool

    private var recordingSelection: Binding<UUID?> {
        Binding(get: { showTable ? nil : model.selection }, set: { value in
            if let value { select(value) }
        })
    }

    var body: some View {
        // With a hidden title bar, the split host can extend below the visible
        // content rect. Constrain both columns to the actual workspace height.
        GeometryReader { bounds in
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
                    .frame(maxHeight: bounds.size.height)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.84).ignoresSafeArea())
                    .navigationSplitViewColumnWidth(min: 215, ideal: 258, max: 330)
            } detail: {
                detail
                    .frame(maxHeight: bounds.size.height)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(Color(nsColor: .textBackgroundColor).ignoresSafeArea())
            }
        }
        .frame(minWidth: columnVisibility == .detailOnly ? 600 : 830, minHeight: 552)
        .sheet(isPresented: Binding(get: { model.showCloudConsent }, set: { if !$0 { model.dismissCloudConsent() } })) {
            CloudConsentView().environmentObject(model).siftInterfaceLanguage(model.preferences.interfaceLanguage)
        }
        .sheet(isPresented: $model.showCommandSearch) {
            CommandSearchView { item, query in
                model.search = ""; model.filter = .all
                select(item.id)
                model.tab = item.field == "notes" ? .notes : (item.field == "summary" ? .summary : .transcript)
                model.transcriptSearch = item.field == "transcript" ? query : ""
                if let time = item.time { model.seek(time) }
            }.environmentObject(model).siftInterfaceLanguage(model.preferences.interfaceLanguage)
        }
        .sheet(isPresented: $showingPendingResults) {
            PendingCloudResultsView().environmentObject(model).siftInterfaceLanguage(model.preferences.interfaceLanguage)
        }
        .sheet(item: $renamedRecording) { target in
            RecordingTitleEditor(target: target)
                .environmentObject(model).siftInterfaceLanguage(model.preferences.interfaceLanguage)
        }
        .confirmationDialog(language.text("녹음을 삭제할까요?", "Delete this recording?"), isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }), titleVisibility: .visible) {
            Button(language.text("녹음과 자료 삭제", "Delete recording and attachments"), role: .destructive) { if let document = deleteTarget { model.deleteRecording(document.id) }; deleteTarget = nil }
            Button(language.text("취소", "Cancel"), role: .cancel) { deleteTarget = nil }
        } message: { Text(language.text("원본 오디오, 전사, 첨부 자료가 함께 삭제됩니다.", "The original audio, transcript and attachments will be deleted.")) }
        .onChange(of: model.recordingID) { _, id in
            if id != nil { showTable = false; model.search = "" }
        }
        .modifier(KeyboardFocusScope())
    }

    private var detail: some View {
        VStack(spacing: 0) {
            if let message = model.errorMessage {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label(message, systemImage: "exclamationmark.circle").textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button(language.text("닫기", "Dismiss")) { model.errorMessage = nil }.buttonStyle(.borderless)
                }.font(.system(size: 14)).padding(.horizontal, 20).padding(.vertical, 10)
                Divider()
            }
            if !model.pendingCloudSaves.isEmpty {
                HStack(spacing: 12) {
                    Label(language.text("API 결과 저장 대기 \(model.pendingCloudSaves.count)개", "\(model.pendingCloudSaves.count) API results awaiting save"), systemImage: "externaldrive.badge.exclamationmark")
                    Spacer()
                    Button(language.text("결과 확인", "Review results")) { showingPendingResults = true }
                }.font(.system(size: 14)).padding(.horizontal, 20).padding(.vertical, 10)
                Divider()
            }
            if let message = model.captureInterruption {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Label(language.text("녹음 중단", "Recording interrupted"), systemImage: "exclamationmark.circle").fontWeight(.semibold)
                    Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer(minLength: 8)
                    if let id = model.lastRecordedID, showTable || model.selection != id {
                        Button(language.text("녹음 보기", "View recording")) {
                            select(id)
                            model.dismissCaptureInterruption()
                        }.buttonStyle(.borderless)
                    }
                    Button { model.dismissCaptureInterruption() } label: {
                        Image(systemName: "xmark").fontWeight(.medium)
                    }.buttonStyle(.plain).accessibilityLabel(language.text("녹음 중단 안내 닫기", "Dismiss recording interruption")).help(language.text("닫기", "Close"))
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

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                SidebarRecorderWidget(action: recordingAction, showRecording: { if let id = model.recordingID { select(id) } })
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").fontWeight(.medium).foregroundStyle(.secondary)
                    TextField("", text: $model.search).textFieldStyle(.plain)
                        .overlay(alignment: .leading) {
                            if model.search.isEmpty && !searching {
                                Text(language.text("녹음 검색", "Search recordings"))
                                    .foregroundStyle(Color.primary.opacity(0.65))
                                    .lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .focused($searching).accessibilityLabel(language.text("녹음, 전사, 메모 검색", "Search recordings, transcripts and notes"))
                    if !model.search.isEmpty {
                        Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(language.text("검색 지우기", "Clear search"))
                    } else {
                        Button { model.showCommandSearch = true } label: {
                            Text("⌘K").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel(language.text("전체 녹음 검색 열기", "Open library search"))
                    }
                }.font(SiftTypography.sidebar).padding(.horizontal, 9).frame(height: 30)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }.padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 10)
            LibrarySidebar(showTable: $showTable, select: select, rename: beginRename, delete: { deleteTarget = $0 })
                .frame(maxHeight: .infinity, alignment: .top)
            if model.importingAudio {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(language.text("오디오 가져오는 중…", "Importing audio…"))
                }.font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 18).padding(.vertical, 6)
            }
            if let id = model.recordingID, id != model.selection || showTable {
                Button {
                    select(id)
                } label: {
                    Label(language.text("진행 중인 녹음 보기", "View current recording"), systemImage: "waveform").font(.callout)
                }.buttonStyle(.borderless).padding(.horizontal, 16).padding(.vertical, 6)
            }
            if let selected = model.selectedLocalModel, !model.localModelInstalled || model.localDownloadProgress != nil {
                SidebarModelDownload(model: selected, progress: model.localDownloadProgress,
                                     download: model.downloadLocalModel, cancel: model.cancelLocalDownload)
                    .padding(.horizontal, 16).padding(.vertical, 6)
            }
            SettingsLink {
                Label(language.text("설정", "Settings"), systemImage: "gearshape").labelStyle(SidebarLabelStyle()).font(SiftTypography.sidebar)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).frame(height: 38).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(.bottom, 8)
    }

    private var libraryTable: some View {
        Table(tableDocuments, selection: recordingSelection) {
            TableColumn(language.text("제목", "Title")) { Text($0.title).lineLimit(1) }
            TableColumn(language.text("카테고리", "Category")) { document in
                Text(document.categoryID.map(model.folderPath) ?? "")
                    .foregroundStyle(.secondary).lineLimit(1)
            }.width(min: 100, ideal: 140, max: 180)
            TableColumn(language.text("태그", "Tags")) { Text($0.tags.map { "#" + $0 }.joined(separator: " ")).lineLimit(1).foregroundStyle(.secondary) }
            TableColumn(language.text("녹음 날짜", "Recorded")) { Text($0.createdAt.formatted(date: .abbreviated, time: .shortened)) }
            TableColumn(language.text("길이", "Duration")) { Text(durationLabel($0.duration)).monospacedDigit() }.width(65)
        }.tableStyle(.inset).navigationTitle(language.text("녹음 목록", "Recording library"))
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button { showTable = false } label: { Label(language.text("녹음으로 돌아가기", "Back to recording"), systemImage: "chevron.backward") }
                        .help(language.text("녹음으로 돌아가기", "Back to recording"))
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button(language.text("모든 카테고리", "All categories")) { tableCategory = nil }
                        ForEach(model.categoryTree.ordered) { category in Button(model.folderPath(category.id)) { tableCategory = category.id } }
                    } label: { Label(model.categories.first { $0.id == tableCategory }?.name ?? language.text("모든 카테고리", "All categories"), systemImage: "line.3.horizontal.decrease") }
                    Menu {
                        ForEach(LibrarySort.allCases, id: \.self) { sort in
                            Button { tableSort = sort } label: {
                                if sort == tableSort { Label(sort.title(in: language), systemImage: "checkmark") }
                                else { Text(sort.title(in: language)) }
                            }
                        }
                    } label: { Label(tableSort.title(in: language), systemImage: "arrow.up.arrow.down") }
                }
            }
    }

    private var tableDocuments: [RecordingDocument] {
        let included = tableCategory.flatMap { id in
            model.categories.contains { $0.id == id } ? model.categoryTree.subtree(id) : nil
        }
        let items = model.visibleDocuments.filter { doc in
            guard let included else { return true }
            return doc.categoryID.map(included.contains) == true
        }
        return items.sorted { first, second in
            switch tableSort {
            case .updated: first.updatedAt > second.updatedAt
            case .recorded: first.createdAt > second.createdAt
            case .title: first.title.localizedStandardCompare(second.title) == .orderedAscending
            case .duration: first.duration > second.duration
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform").font(.system(size: 26, weight: .medium)).foregroundStyle(.secondary)
            Text(model.documents.isEmpty ? language.text("녹음이 없습니다", "No recordings yet") : language.text("녹음을 선택하세요", "Choose a recording")).font(.title3.weight(.medium))
            if model.documents.isEmpty {
                Button(model.startingRecording ? model.recordingActionTitle : model.startRecordingLabel, action: recordingAction).buttonStyle(.bordered)
                    .disabled(model.stoppingRecording)
                Button(language.text("오디오 가져오기…", "Import audio…")) { model.importAudio() }.buttonStyle(.link)
                    .disabled(model.importingAudio)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
    }

    private func select(_ id: UUID) {
        showTable = false
        guard id != model.selection else { return }
        if let current = model.selection { lastTabs[current] = model.tab }
        model.selection = id
        model.tab = lastTabs[id] ?? .transcript
    }

    private func beginRename(_ id: UUID) {
        select(id)
        renamedRecording = DocumentTextWriter.shared.beginRename(id: id, model: model)
    }

    private func recordingAction() {
        showTable = false
        if model.recordingID == nil && !model.startingRecording {
            if let current = model.selection { lastTabs[current] = model.tab }
            Task { await model.startRecording(title: "") }
        } else {
            Task { await model.stopRecording() }
        }
    }
}

private struct RecordingTitleEditor: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool
    let target: RecordingTitleRename
    @State private var title: String
    @State private var error: String?

    init(target: RecordingTitleRename) {
        self.target = target
        _title = State(initialValue: target.originalTitle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(language.text("녹음 이름 변경", "Rename recording")).font(.headline)
            TextField(language.text("녹음 제목", "Recording title"), text: $title)
                .textFieldStyle(.roundedBorder).focused($editing)
            if let error { Text(error).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button(language.text("취소", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(language.text("저장", "Save")) {
                    if DocumentTextWriter.shared.rename(target, to: title, model: model) { dismiss() }
                    else { error = model.errorMessage ?? language.text("제목을 저장하지 못했습니다.", "Could not save the title.") }
                }.keyboardShortcut(.defaultAction).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 360).onAppear { editing = true }
    }
}

private struct SidebarModelDownload: View {
    @Environment(\.interfaceLanguage) private var language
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
                    Button(language.text("취소", "Cancel"), action: cancel).buttonStyle(.borderless)
                        .accessibilityLabel(language.text("\(model.displayName) 다운로드 취소", "Cancel \(model.displayName) download"))
                }.font(SiftTypography.secondary)
                ProgressView(value: value.fraction)
                    .accessibilityLabel(language.text("\(model.displayName) 다운로드", "Download \(model.displayName)"))
                    .accessibilityValue(value.percentage)
            }
        } else {
            Button(action: download) {
                VStack(alignment: .leading, spacing: 3) {
                    Label(language.text("실시간 전사 모델 받기", "Download live transcription model"), systemImage: "arrow.down.circle").font(.callout)
                    Text(description).font(SiftTypography.secondary).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(language.text("실시간 전사 모델 받기", "Download live transcription model"))
            .accessibilityValue(description)
        }
    }
}

private enum LibrarySort: CaseIterable {
    case updated, recorded, title, duration
    func title(in language: InterfaceLanguage) -> String {
        switch self {
        case .updated: language.text("최근 수정순", "Recently updated")
        case .recorded: language.text("최근 녹음순", "Recently recorded")
        case .title: language.text("제목순", "Title")
        case .duration: language.text("긴 녹음순", "Longest first")
        }
    }
}
