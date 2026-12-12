import SwiftUI
import SiftCore

struct WorkspaceView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @State private var categoryName = ""
    @State private var deleteTarget: RecordingDocument?
    @State private var showTable = false
    @State private var renamedCategory: RecordingCategory?
    @State private var renamedRecording: RecordingTitleRename?
    @State private var tableCategory: UUID?
    @State private var tableSort = LibrarySort.updated
    @State private var showingPendingResults = false
    @State private var lastTabs: [UUID: DocumentTab] = [:]
    @State private var collapsedCategories: Set<UUID?> = []
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @FocusState private var searching: Bool
    @FocusState private var focusedRecording: UUID?

    private var recordingSelection: Binding<UUID?> {
        Binding(get: { showTable ? nil : model.selection }, set: { value in
            if let value { select(value) }
        })
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 207, ideal: 248, max: 330)
        } detail: {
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
        .frame(minWidth: columnVisibility == .detailOnly ? 620 : 960, minHeight: 642)
        .sheet(isPresented: Binding(get: { model.showCloudConsent }, set: { if !$0 { model.dismissCloudConsent() } }), onDismiss: { model.presentNextSummaryConsent() }) {
            CloudConsentView().environmentObject(model).siftInterfaceLanguage(model.preferences.interfaceLanguage)
        }
        .sheet(isPresented: $model.showCommandSearch) {
            CommandSearchView { item, query in
                select(item.id)
                model.tab = item.field == "notes" ? .notes : (item.field == "summary" ? .summary : .transcript)
                model.transcriptSearch = item.field == "transcript" ? query : ""
                if let time = item.time { model.seek(time) }
            }.environmentObject(model).siftInterfaceLanguage(model.preferences.interfaceLanguage)
        }
        .sheet(isPresented: $showingPendingResults) {
            PendingCloudResultsView().environmentObject(model).siftInterfaceLanguage(model.preferences.interfaceLanguage)
        }
        .sheet(isPresented: $model.showCategorySetup) {
            VStack(alignment: .leading, spacing: 14) {
                Text(language.text("새 카테고리", "New category")).font(.headline)
                TextField(language.text("카테고리 이름", "Category name"), text: $categoryName).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button(language.text("취소", "Cancel")) { model.showCategorySetup = false }.keyboardShortcut(.cancelAction)
                    Button(language.text("만들기", "Create")) {
                        model.addCategory(name: categoryName); categoryName = ""; model.showCategorySetup = false
                    }.disabled(categoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                     .keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 330)
        }
        .sheet(item: $renamedCategory) { category in
            VStack(alignment: .leading, spacing: 16) {
                Text(language.text("카테고리 이름 변경", "Rename category")).font(.headline)
                TextField(language.text("카테고리 이름", "Category name"), text: $categoryName).textFieldStyle(.roundedBorder)
                HStack {
                    Button(language.text("취소", "Cancel")) { renamedCategory = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(language.text("저장", "Save")) {
                        if model.renameCategory(id: category.id, name: categoryName) { renamedCategory = nil; categoryName = "" }
                    }.keyboardShortcut(.defaultAction).disabled(categoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.padding(24).frame(width: 360)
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

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                SidebarRecorderWidget(action: recordingAction, showRecording: { if let id = model.recordingID { select(id) } })
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").fontWeight(.medium).foregroundStyle(.secondary)
                    TextField(language.text("녹음 검색", "Search recordings"), text: $model.search).textFieldStyle(.plain)
                        .focused($searching).accessibilityLabel(language.text("녹음, 전사, 메모 검색", "Search recordings, transcripts and notes"))
                    if !model.search.isEmpty {
                        Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(language.text("검색 지우기", "Clear search"))
                    } else {
                        Button { model.showCommandSearch = true } label: {
                            Text("⌘K").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel(language.text("전체 녹음 검색 열기", "Open library search"))
                    }
                }.font(SiftTypography.sidebar).padding(.horizontal, 9).frame(height: 28)
                    .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
            }.padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 14)
            HStack {
                Text(language.text("녹음", "Recordings")).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button(language.text("카테고리 추가…", "Add category…"), systemImage: "folder.badge.plus") { categoryName = ""; model.showCategorySetup = true }
                    Button(language.text("오디오 가져오기…", "Import audio…"), systemImage: "square.and.arrow.down") { model.importAudio() }
                    Button(language.text("목록을 표로 보기", "View library as table"), systemImage: "tablecells") { showTable = true }
                } label: { Label(language.text("라이브러리 작업", "Library actions"), systemImage: "ellipsis").labelStyle(.iconOnly) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(language.text("라이브러리 작업", "Library actions"))
            }.padding(.horizontal, 16).padding(.bottom, 4)
            groupedRecordings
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
    }

    private var groupedRecordings: some View {
        let documents = model.visibleDocuments
        let validIDs = Set(model.categories.map(\.id))
        let groups = Dictionary(grouping: documents) { doc in doc.categoryID.flatMap { validIDs.contains($0) ? $0 : nil } }
        return ScrollViewReader { proxy in
        List {
            if !model.search.isEmpty && documents.isEmpty {
                Text(language.text("검색 결과가 없습니다", "No matches")).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.categories) { category in
                if model.search.isEmpty || groups[category.id] != nil {
                    Section(isExpanded: expansion(for: category.id)) {
                        ForEach(groups[category.id] ?? []) { row($0) }
                    } header: {
                        Text(category.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            .contextMenu {
                                Button(language.text("이름 변경…", "Rename…")) { categoryName = category.name; renamedCategory = category }
                                Button(language.text("카테고리 삭제", "Delete category"), role: .destructive) { model.removeCategory(category) }
                            }
                    }
                }
            }
            if let unfiled = groups[nil] {
                if model.categories.isEmpty {
                    ForEach(unfiled) { row($0) }
                } else {
                    Section(language.text("미분류", "Uncategorized"), isExpanded: expansion(for: nil)) { ForEach(unfiled) { row($0) } }
                }
            }
        }.listStyle(.sidebar).environment(\.defaultMinListRowHeight, 30)
            .onMoveCommand(perform: moveRecording)
            .onChange(of: model.selection) { _, id in
                if let id {
                    proxy.scrollTo(id)
                    DispatchQueue.main.async { if model.selection == id { focusedRecording = id } }
                }
            }
            .onAppear { if let id = model.selection { proxy.scrollTo(id) } }
        }
    }

    private func moveRecording(_ direction: MoveCommandDirection) {
        let validIDs = Set(model.categories.map(\.id))
        let groups = Dictionary(grouping: model.visibleDocuments) { doc in doc.categoryID.flatMap { validIDs.contains($0) ? $0 : nil } }
        let ordered = model.categories.filter { !collapsedCategories.contains($0.id) || !model.search.isEmpty }.flatMap { groups[$0.id] ?? [] }
            + ((!collapsedCategories.contains(nil) || model.categories.isEmpty || !model.search.isEmpty) ? (groups[nil] ?? []) : [])
        guard !ordered.isEmpty else { return }
        let current = ordered.firstIndex { $0.id == (focusedRecording ?? model.selection) }
        let target: UUID?
        if direction == .up { target = ordered[max(0, (current ?? 1) - 1)].id }
        else if direction == .down { target = ordered[min(ordered.count - 1, (current ?? -1) + 1)].id }
        else { target = nil }
        if let target { select(target); focusedRecording = target }
    }

    private func expansion(for category: UUID?) -> Binding<Bool> {
        Binding(get: { !model.search.isEmpty || !collapsedCategories.contains(category) }, set: { expanded in
            if expanded { collapsedCategories.remove(category) } else { collapsedCategories.insert(category) }
        })
    }

    private func row(_ document: RecordingDocument) -> some View {
        Button { select(document.id); focusedRecording = document.id } label: { HStack(spacing: 6) {
            Text(document.title.isEmpty ? language.text("제목 없는 녹음", "Untitled recording") : document.title)
                .font(SiftTypography.sidebar).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            if document.pendingLocalFinalizationFrom != nil {
                Image(systemName: "clock").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .accessibilityLabel(language.text("전사 마무리 대기", "Transcription pending")).help(language.text("전사 마무리 대기", "Transcription pending"))
            }
            if model.recordingID == document.id {
                Image(systemName: model.recordingNeedsSave ? "exclamationmark.circle" : (model.startingRecording && !model.capture.isRecording ? "hourglass" : "record.circle"))
                    .accessibilityLabel(model.recordingStatus)
            } else if model.busyRecordings.contains(document.id) {
                ProgressView().controlSize(.mini)
            } else if document.status == .failed {
                Image(systemName: "exclamationmark.circle").accessibilityLabel(language.text("확인 필요", "Needs attention"))
            }
        }.frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.primary)
            .simultaneousGesture(TapGesture(count: 2).onEnded { beginRename(document.id) })
            .id(document.id)
            .focusable().focused($focusedRecording, equals: document.id)
            .modifier(KeyboardFocusRing(focused: focusedRecording == document.id))
            .onKeyPress(.downArrow) { moveRecording(.down); return .handled }
            .onKeyPress(.upArrow) { moveRecording(.up); return .handled }
            .listRowBackground(!showTable && model.selection == document.id ? Color.primary.opacity(0.08) : .clear)
            .accessibilityAddTraits(!showTable && model.selection == document.id ? .isSelected : [])
            .help(document.title).contextMenu {
            Button(language.text("이름 변경…", "Rename…")) { beginRename(document.id) }
            Menu(language.text("카테고리로 이동", "Move to category")) {
                Button(language.text("미분류", "Uncategorized")) { model.patch(id: document.id) { $0.categoryID = nil } }
                ForEach(model.categories) { category in
                    Button(category.name) { model.patch(id: document.id) { $0.categoryID = category.id } }
                }
            }
            Button(language.text("Finder에서 보기", "Show in Finder")) { model.revealRecording(document) }
            Button(language.text("전사 내보내기…", "Export transcript…")) { model.exportTranscript(document) }
            Divider()
            Button(language.text("삭제…", "Delete…"), role: .destructive) { deleteTarget = document }
                .disabled(model.recordingID == document.id || model.busyRecordings.contains(document.id))
        }
    }

    private var libraryTable: some View {
        Table(tableDocuments, selection: recordingSelection) {
            TableColumn(language.text("제목", "Title")) { Text($0.title).lineLimit(1) }
            TableColumn(language.text("카테고리", "Category")) { document in
                Text(model.categories.first { $0.id == document.categoryID }?.name ?? language.text("미분류", "Uncategorized"))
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
                        ForEach(model.categories) { category in Button(category.name) { tableCategory = category.id } }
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
        let items = model.visibleDocuments.filter { tableCategory == nil || !model.categories.contains(where: { $0.id == tableCategory }) || $0.categoryID == tableCategory }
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
                Button(model.startingRecording ? model.recordingActionTitle : language.text("녹음 시작", "Start recording"), action: recordingAction).buttonStyle(.bordered)
                    .disabled(model.stoppingRecording)
                Button(language.text("오디오 가져오기…", "Import audio…")) { model.importAudio() }.buttonStyle(.link)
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
