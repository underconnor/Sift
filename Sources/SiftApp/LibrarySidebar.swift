import SwiftUI
import SiftCore

struct LibrarySidebar: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @Binding var showTable: Bool
    let select: (UUID) -> Void
    let rename: (UUID) -> Void
    let delete: (RecordingDocument) -> Void

    @State private var collapsed: Set<UUID> = []
    @State private var hover: SidebarItem?
    @State private var editor: FolderEdit?
    @State private var removal: RecordingCategory?
    @State private var drag: SidebarDrag?
    @State private var highlight: SidebarDropTarget?
    @State private var revealFolder: UUID?
    @FocusState private var focused: SidebarItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var searching: Bool { !model.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var favorites: Bool { model.filter == .favorites }
    private var currentCategory: UUID? { model.selectedDocument?.categoryID }

    var body: some View {
        let rows = model.sidebarRows(collapsed: collapsed)
        VStack(spacing: 0) {
            header
            outline(rows)
        }
    }

    private func outline(_ rows: [SidebarRow]) -> some View {
        let guide = highlight?.guideRow(in: rows)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if rows.isEmpty && (searching || favorites) {
                        Text(searching ? language.text("검색 결과가 없습니다", "No matches")
                             : language.text("녹음 옆의 별표를 눌러 추가하세요.", "Click the star beside a recording to add it here."))
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).padding(10)
                    }
                    ForEach(rows) { row in
                        Group {
                            if let document = row.document { recordingRow(row, document) }
                            else if let folder = row.folder { folderRow(row, folder) }
                        }
                        .overlay {
                            if guide == row.id { insertionGuide(row) }
                        }
                        .modifier(KeyboardFocusRing(focused: focused == row.id, suppressNativeEffect: false))
                        .padding(.top, row.startsLooseRecordings ? 5 : 0)
                        .onKeyPress(.upArrow) { moveFocus(.up, rows: rows, proxy: proxy, from: row.id); return .handled }
                        .onKeyPress(.downArrow) { moveFocus(.down, rows: rows, proxy: proxy, from: row.id); return .handled }
                        .id(row.id)
                        .onHover { inside in
                            if inside { hover = row.id } else if hover == row.id { hover = nil }
                        }
                    }
                }.padding(.horizontal, 10).padding(.bottom, 10)
            }
            .onMoveCommand { direction in moveFocus(direction, rows: rows, proxy: proxy) }
            .onChange(of: model.selection, initial: true) { _, id in
                guard let id else { return }
                if let parent = currentCategory { expand(parent) }
                DispatchQueue.main.async { proxy.scrollTo(SidebarItem.recording(id)) }
            }
            .onChange(of: currentCategory) { _, id in
                if let id { expand(id) }
                guard let selected = model.selection else { return }
                DispatchQueue.main.async { proxy.scrollTo(SidebarItem.recording(selected)) }
            }
            .onChange(of: revealFolder) { _, id in
                guard let id else { return }
                DispatchQueue.main.async {
                    proxy.scrollTo(SidebarItem.folder(id))
                    revealFolder = nil
                }
            }
        }
        .task(id: highlight) {
            guard let active = highlight, active.position == .inside, case .folder(let id) = active.item,
                  collapsed.contains(id) else { return }
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            if active == highlight { collapsed.remove(id) }
        }
        .sheet(item: $editor) { edit in
            FolderEditor(edit: edit) { id in
                model.filter = .all
                model.search = ""
                expand(id)
                revealFolder = id
            }.environmentObject(model).siftInterfaceLanguage(model.preferences.interfaceLanguage)
        }
        .confirmationDialog(language.text("폴더를 삭제할까요?", "Delete folder?"),
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            titleVisibility: .visible, presenting: removal) { item in
                Button(language.text("폴더만 삭제", "Delete folder only"), role: .destructive) {
                    model.removeCategory(item)
                }
                Button(language.text("취소", "Cancel"), role: .cancel) {}
        } message: { item in
            Text(language.text("‘\(item.name)’의 하위 폴더와 녹음은 한 단계 위로 이동합니다. 녹음 파일은 유지됩니다.",
                               "Subfolders and recordings in “\(item.name)” move up one level. All recordings are kept."))
        }
    }

    private var header: some View {
        HStack(spacing: 3) {
            Text(highlight?.item == .root ? language.text("폴더 밖으로 이동", "Move to top level") :
                    favorites ? language.text("즐겨찾기", "Favorites") : language.text("녹음", "Recordings"))
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 30)
                .contentShape(Rectangle()).background(dropFill(.root), in: RoundedRectangle(cornerRadius: 7))
                .onDrop(of: [SidebarDrag.type], delegate: drop(.root))
                .help(favorites ? language.text("즐겨찾기", "Favorites") :
                    language.text("녹음이나 폴더를 여기로 끌어 최상위로 이동", "Drop a recording or folder here to move it to the top level"))
            Button {
                model.filter = favorites ? .all : .favorites
            } label: {
                headerIcon(favorites ? "star.fill" : "star")
                    .foregroundStyle(favorites ? Color.primary : .secondary)
                    .background(dropFill(.favorites), in: RoundedRectangle(cornerRadius: 6))
            }
            .onDrop(of: [SidebarDrag.type], delegate: drop(.favorites))
            .accessibilityLabel(favorites ? language.text("모든 녹음 보기", "Show all recordings") : language.text("즐겨찾기 보기", "Show favorites"))
            .help(favorites ? language.text("모든 녹음 보기", "Show all recordings") :
                language.text("즐겨찾기 보기 · 녹음을 여기로 끌어 추가", "Show favorites · Drop a recording here to add it"))
            Button { editor = FolderEdit() } label: { headerIcon("plus") }
                .help(language.text("새 폴더", "New folder")).accessibilityLabel(language.text("새 폴더", "New folder"))
            Menu {
                Button(language.text("오디오 가져오기…", "Import audio…"), systemImage: "square.and.arrow.down") { model.importAudio() }
                    .disabled(model.importingAudio || model.transcriptEditorID != nil)
                Button(language.text("목록을 표로 보기", "View library as table"), systemImage: "tablecells") { showTable = true }
            } label: { headerIcon("ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(language.text("라이브러리 작업", "Library actions"))
                .accessibilityLabel(language.text("라이브러리 작업", "Library actions"))
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .padding(.leading, 18).padding(.trailing, 13).padding(.bottom, 3)
    }

    private func headerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .medium))
            .frame(width: 24, height: 26).contentShape(Rectangle())
    }

    private func folderRow(_ row: SidebarRow, _ folder: RecordingCategory) -> some View {
        let expanded = searching || !collapsed.contains(folder.id)
        let hasChildren = row.count > 0 || !model.categoryTree.children(of: folder.id).isEmpty
        let isHover = hover == row.id
        let detail = language.text("녹음 \(row.count)개", "\(row.count) recordings")
        return HStack(spacing: 2) {
            Button {
                focused = row.id
                if hasChildren { toggle(folder.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder").font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary).frame(width: 16)
                    Text(folder.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, SidebarLayout.folderInset(row.depth))
                .frame(height: SidebarDropPosition.rowHeight).contentShape(Rectangle())
                .onDrag { startDrag(row.id) } preview: { dragPreview(folder.name, symbol: "folder") }
            }
            .buttonStyle(.plain)
            .focusable().focused($focused, equals: row.id).focusEffectDisabled()
            .accessibilityLabel(folder.name)
            .accessibilityValue(!hasChildren ? language.text("비어 있음", "Empty") :
                (expanded ? language.text("펼침", "Expanded") : language.text("접힘", "Collapsed")) + ", " + detail)
            .help(model.folderPath(folder.id) + " · " + detail)
            if isHover {
                Button { editor = FolderEdit(parentID: folder.id) } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                        .frame(width: 22, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel(language.text("하위 폴더 추가", "Add subfolder")).help(language.text("하위 폴더 추가", "Add subfolder"))
            } else {
                Text(row.count == 0 ? "" : String(row.count)).font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary).frame(minWidth: 22).accessibilityHidden(true)
            }
            if hasChildren && !searching {
                Button { toggle(folder.id) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 20, height: 28)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.trailing, 5)
        .background(isHover ? Color.primary.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .background(dropFill(row.id), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onDrop(of: [SidebarDrag.type], delegate: drop(row.id))
        .contextMenu { folderMenu(folder) }
    }

    @ViewBuilder private func folderMenu(_ folder: RecordingCategory) -> some View {
        let siblings = model.categoryTree.children(of: folder.parentID)
        Button(language.text("새 하위 폴더…", "New subfolder…"), systemImage: "folder.badge.plus") {
            editor = FolderEdit(parentID: folder.id)
        }
        Button(language.text("이름 변경…", "Rename…"), systemImage: "pencil") { editor = FolderEdit(folder: folder) }
        Divider()
        Button(language.text("위로 이동", "Move up"), systemImage: "arrow.up") { model.reorderCategory(folder.id, offset: -1) }
            .disabled(siblings.first?.id == folder.id)
        Button(language.text("아래로 이동", "Move down"), systemImage: "arrow.down") { model.reorderCategory(folder.id, offset: 1) }
            .disabled(siblings.last?.id == folder.id)
        Menu(language.text("폴더 이동", "Move folder")) {
            Button(language.text("최상위로 이동", "Move to top level")) { model.moveCategory(folder.id, to: nil) }
                .disabled(folder.parentID == nil)
            ForEach(model.categoryTree.ordered.filter { model.categoryTree.canMove(folder.id, to: $0.id) }) { destination in
                Button(model.folderPath(destination.id)) {
                    if model.moveCategory(folder.id, to: destination.id) { expand(destination.id) }
                }.disabled(destination.id == folder.parentID)
            }
        }
        Divider()
        Button(language.text("폴더 삭제…", "Delete folder…"), role: .destructive) { removal = folder }
    }

    private func recordingRow(_ row: SidebarRow, _ document: RecordingDocument) -> some View {
        let selected = !showTable && model.selection == document.id
        let title = document.title.isEmpty ? language.text("제목 없는 녹음", "Untitled recording") : document.title
        let favoriteLabel = document.isFavorite ? language.text("즐겨찾기 해제", "Remove from favorites") : language.text("즐겨찾기 추가", "Add to favorites")
        let showStar = document.isFavorite || hover == row.id
        return HStack(spacing: 2) {
            Button {
                select(document.id)
                focused = row.id
            } label: {
                HStack(spacing: 5) {
                    recordingIcon(document)
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    Text(title).font(SiftTypography.sidebar).lineLimit(2)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, SidebarLayout.recordingInset(row.depth))
                .padding(.vertical, 6)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
                .onDrag { startDrag(row.id) } preview: { dragPreview(title, symbol: "waveform") }
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded { rename(document.id) })
            .focusable().focused($focused, equals: row.id).focusEffectDisabled()
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(title)
            // Keep the line breaks stable when the pointer crosses a long title.
            ZStack {
                if showStar {
                    Button { model.setFavorite(document.id, !document.isFavorite) } label: {
                        Image(systemName: document.isFavorite ? "star.fill" : "star")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                            .frame(width: 22, height: 26).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(favoriteLabel).help(favoriteLabel)
                }
            }.frame(width: 22)
        }
        .padding(.trailing, 5)
        .background(Color.primary.opacity(selected ? 0.105 : (hover == row.id ? 0.05 : 0)), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .contextMenu {
            Button(favoriteLabel, systemImage: document.isFavorite ? "star.slash" : "star") { model.setFavorite(document.id, !document.isFavorite) }
            Button(language.text("이름 변경…", "Rename…"), systemImage: "pencil") { rename(document.id) }
            if !model.categories.isEmpty || document.categoryID != nil {
                RecordingFolderMenu(document: document, moved: expand)
            }
            Divider()
            Button(language.text("Finder에서 보기", "Show in Finder")) { model.revealRecording(document) }
            Button(language.text("전사 내보내기…", "Export transcript…")) { model.exportTranscript(document) }
            Divider()
            Button(language.text("삭제…", "Delete…"), role: .destructive) { delete(document) }
                .disabled(model.recordingID == document.id || model.busyRecordings.contains(document.id))
        }
        .onDrop(of: [SidebarDrag.type], delegate: drop(row.memberDropTarget ?? row.id, member: true))
    }

    @ViewBuilder private func recordingIcon(_ document: RecordingDocument) -> some View {
        if model.recordingID == document.id {
            Image(systemName: model.recordingNeedsSave ? "exclamationmark.circle" : (model.startingRecording && !model.capture.isRecording ? "hourglass" : "record.circle"))
                .foregroundStyle(.red).accessibilityLabel(model.recordingStatus)
        } else if model.busyRecordings.contains(document.id) {
            ProgressView().controlSize(.mini)
        } else if document.pendingLocalFinalizationFrom != nil {
            Image(systemName: "clock").accessibilityLabel(language.text("전사 마무리 대기", "Transcription pending"))
        } else if document.status == .failed {
            Image(systemName: "exclamationmark.circle").accessibilityLabel(language.text("확인 필요", "Needs attention"))
        }
    }

    private func toggle(_ id: UUID) {
        guard !searching else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
            if !collapsed.insert(id).inserted { collapsed.remove(id) }
        }
    }

    private func expand(_ id: UUID) {
        for node in model.categoryTree.path(to: id) { collapsed.remove(node.id) }
    }

    private func moveFocus(_ direction: MoveCommandDirection, rows: [SidebarRow], proxy: ScrollViewProxy, from origin: SidebarItem? = nil) {
        guard !rows.isEmpty else { return }
        let current = origin ?? focused ?? model.selection.map(SidebarItem.recording)
        let index = rows.firstIndex { $0.id == current }
        if case .folder(let id) = current {
            if direction == .left { collapsed.insert(id); return }
            if direction == .right { collapsed.remove(id); return }
        }
        guard direction == .up || direction == .down else { return }
        let next = direction == .up ? max(0, (index ?? 1) - 1) : min(rows.count - 1, (index ?? -1) + 1)
        let row = rows[next]
        if let document = row.document { select(document.id) }
        proxy.scrollTo(row.id)
        DispatchQueue.main.async { focused = row.id }
    }

    private func startDrag(_ item: SidebarItem) -> NSItemProvider {
        let local = SidebarDrag(item: item)
        drag = local
        highlight = nil
        return local.provider()
    }

    private func dragPreview(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol).font(SiftTypography.sidebar).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: 240)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
    }

    private func drop(_ item: SidebarItem, member: Bool = false) -> SidebarDrop {
        SidebarDrop(model: model, target: item, member: member, session: $drag, highlight: $highlight) { source, target in
            guard model.applyDrop(source, on: target.item, position: target.position) else { return }
            if case .folder(let parent) = target.item, target.position == .inside {
                expand(parent)
            }
        }
    }

    private func dropFill(_ item: SidebarItem) -> Color {
        guard let highlight, highlight.item == item else { return .clear }
        // The insertion rule may be below the viewport for a large expanded folder.
        return Color.primary.opacity(highlight.position == .inside ? 0.14 : 0.065)
    }

    private func guideDepth(_ item: SidebarItem) -> Int? {
        guard case .folder(let id) = item else { return nil }
        return max(0, model.categoryTree.path(to: id).count - 1)
    }

    @ViewBuilder private func insertionGuide(_ row: SidebarRow) -> some View {
        if let highlight, highlight.position != .inside {
            Capsule().fill(Color.primary.opacity(0.75)).frame(height: 2)
                .padding(.leading, SidebarLayout.folderInset(guideDepth(highlight.item) ?? row.depth))
                .frame(maxHeight: .infinity, alignment: highlight.position == .before ? .top : .bottom)
                .allowsHitTesting(false)
        }
    }
}

/// The same destinations are available from the row and the open document.
struct RecordingFolderMenu: View {
    @Environment(\.interfaceLanguage) private var language
    let document: RecordingDocument
    var moved: (UUID) -> Void = { _ in }

    var body: some View {
        Menu(language.text("폴더로 이동", "Move to folder")) {
            RecordingFolderDestinations(document: document, moved: moved)
        }
    }
}

struct RecordingFolderDestinations: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    let document: RecordingDocument
    var moved: (UUID) -> Void = { _ in }

    var body: some View {
        if document.categoryID != nil {
            Button(language.text("폴더 밖으로 이동", "Move to top level")) {
                model.moveRecording(document.id, to: nil)
            }
            Divider()
        }
        ForEach(model.categoryTree.ordered) { folder in
            Button(model.folderPath(folder.id)) {
                if model.moveRecording(document.id, to: folder.id) { moved(folder.id) }
            }.disabled(folder.id == document.categoryID)
        }
    }
}

private struct FolderEdit: Identifiable {
    let id = UUID()
    var folder: RecordingCategory?
    var parentID: UUID?
}

private struct FolderEditor: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saveError: String?
    @FocusState private var focused: Bool
    let edit: FolderEdit
    let saved: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(edit.folder == nil ? language.text("새 폴더", "New folder") : language.text("폴더 이름 변경", "Rename folder"),
                  systemImage: edit.folder == nil ? "folder.badge.plus" : "folder").font(.headline)
            if let parent = edit.parentID ?? edit.folder?.parentID {
                Text(model.folderPath(parent)).lineLimit(2).truncationMode(.middle).foregroundStyle(.secondary)
            }
            TextField(language.text("폴더 이름", "Folder name"), text: $name)
                .textFieldStyle(.roundedBorder).focused($focused)
            if let error = saveError {
                Text(error).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(language.text("취소", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(edit.folder == nil ? language.text("만들기", "Create") : language.text("저장", "Save")) {
                    if let folder = edit.folder {
                        guard model.renameCategory(id: folder.id, name: name) else { saveError = model.errorMessage; return }
                        saved(folder.id)
                    } else if let id = model.addCategory(name: name, parentID: edit.parentID) { saved(id) }
                    else { saveError = model.errorMessage; return }
                    dismiss()
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 348)
        .onAppear { name = edit.folder?.name ?? ""; focused = true }
    }
}
