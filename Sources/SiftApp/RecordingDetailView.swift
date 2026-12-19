import SwiftUI
import SiftCore
import SiftCapture

struct RecordingDetailView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    let document: RecordingDocument
    @AppStorage("showTranscriptTimeline") private var showsTimeline = false
    @State private var focusedReaderParagraphID: UUID?
    @State private var editedParagraph: TranscriptParagraph?
    @State private var paragraphDrafts: [UUID: String] = [:]
    @State private var renameSpeakerID: String?
    @State private var renamedSpeakerSegment: TranscriptSegment?
    @State private var speakerName = ""
    @State private var speakerOriginalName = ""
    @State private var editedSegmentID: UUID?
    @State private var editedText = ""
    @State private var tagDraft = ""
    @State private var sheetError: String?
    @State private var titleDraft = ""
    @State private var notesDraft = ""
    @State private var editingTags = false
    @State private var tagsBeforeEditing: [String] = []
    @State private var showingSearch = false
    @State private var inspectedEdit: TranscriptSegment?
    @State private var playingSegment: TranscriptSegment?
    @State private var followsLiveTail = true
    @State private var showingTranscriptHistory = false
    @State private var includeSummaryReferences = false
    private enum TextFocus { case title, notes }
    @FocusState private var textFocus: TextFocus?
    @FocusState private var searchFocused: Bool
    @FocusState private var tagFieldFocused: Bool

    private var canPlayAudio: Bool { model.playbackAllowed && !document.audioFiles.isEmpty }
    private var recording: Bool { model.recordingID == document.id }
    private var busy: Bool { model.busyRecordings.contains(document.id) }
    private var localActionUnavailable: Bool { model.recordingID != nil || busy || model.localBusy || model.pendingCloudSaves[document.id] != nil }
    private var summaryActionUnavailable: Bool {
        model.preferences.summaryExecution == .api
            ? recording || busy || model.pendingCloudSaves[document.id] != nil
            : localActionUnavailable
    }
    private var speakerLabels: TranscriptSpeakerLabels { TranscriptSpeakerLabels(segments: document.displaySegments + document.unmatchedEdits) }
    private var playerClearance: CGFloat { !document.audioFiles.isEmpty && !recording ? (showsTimeline ? 100 : 86) : 0 }

    var body: some View {
        VStack(spacing: 0) {
            documentActions
            header
            if recording { ObservedCaptureView(capture: model.capture) { _ in recordingBar } }
            if let error = document.lastError,
               model.lastRecordedID != document.id || model.captureInterruption != error {
                Label(LocalWorkspaceController.displayMessage(error, language: language), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.primary)
                    .documentColumn().padding(.vertical, 8)
                    .background(.orange.opacity(0.10))
            }
            if model.pendingCloudSaves[document.id] != nil {
                HStack(spacing: 12) {
                    Label(language.text("받은 결과가 저장을 기다리고 있습니다.", "Results are waiting to be saved."), systemImage: "externaldrive.badge.exclamationmark")
                    Spacer()
                    Button(language.text("결과 저장 다시 시도", "Retry saving results")) { model.retryCloudSave(id: document.id) }
                }.font(.system(size: 14)).documentColumn().padding(.vertical, 10)
            }
            if busy && !recording {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    if model.referenceWork.contains(document.id) {
                        Text(language.text("자료 읽는 중…", "Reading attachments…"))
                    } else if model.isCloudProcessing(document.id) {
                        Text(language.text("API에서 처리 중…", "Processing with API…"))
                        Spacer()
                        Button(language.text("취소", "Cancel")) { model.cancelCloudAction(id: document.id) }
                            .buttonStyle(.borderless)
                    } else if model.isLocalProcessing(document.id) {
                        Text(language.text("이 Mac에서 처리 중…", "Processing on this Mac…"))
                        Spacer()
                        Button(language.text("취소", "Cancel")) { model.cancelLocalWork(document.id) }
                            .buttonStyle(.borderless)
                    }
                }.font(.callout).documentColumn().padding(.vertical, 7)
            } else if document.pendingLocalFinalizationFrom != nil && model.recordingID == nil {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 12) {
                        Label(language.text("전사 마무리 대기", "Transcription pending"), systemImage: "clock")
                        Spacer()
                        if document.canAcceptSavedLiveCaptions {
                            Button(language.text("현재 자막 사용", "Use saved captions")) { model.acceptSavedLiveCaptions(id: document.id) }
                                .help(language.text("추가 전사 없이 현재 자막과 수정 내용을 사용합니다. 원본 오디오는 보관됩니다.", "Use the saved captions and edits. Original audio is kept."))
                        }
                        Button(language.text("계속", "Continue")) { model.resumeLocalFinalization(id: document.id) }
                            .disabled(model.localBusy)
                            .accessibilityLabel(language.text("전사 마무리 계속", "Continue transcription"))
                            .help(language.text("저장한 오디오에서 남은 구간을 전사합니다.", "Transcribe the remaining audio from the saved recording."))
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.startingRecording || model.stoppingRecording)
                    if let issue = document.localFinalizationIssue {
                        Text(LocalWorkspaceController.displayMessage(issue.message, language: language)).font(SiftTypography.secondary).foregroundStyle(.secondary)
                    }
                }.font(.callout).documentColumn().padding(.vertical, 7)
            }
            ForEach(Array(document.transcriptionWarnings.enumerated()), id: \.offset) { _, warning in
                Label(LocalWorkspaceController.displayMessage(warning, language: language), systemImage: "info.circle")
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
                    .documentColumn().padding(.vertical, 4)
            }
            DocumentNavigation(selection: $model.tab, searching: showingSearch || !model.transcriptSearch.isEmpty,
                               showsContext: !document.contextualSegments.isEmpty || !document.attachments.isEmpty) {
                showingSearch = !(showingSearch || !model.transcriptSearch.isEmpty)
                if !showingSearch { model.transcriptSearch = "" }
            }
            if model.tab == .transcript && (showingSearch || !model.transcriptSearch.isEmpty) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(language.text("이 녹음에서 찾기", "Find in this recording"), text: $model.transcriptSearch)
                        .textFieldStyle(.plain).focused($searchFocused)
                    Button(language.text("닫기", "Close")) {
                        model.transcriptSearch = ""
                        showingSearch = false
                    }.buttonStyle(.borderless)
                }
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                .documentColumn().padding(.top, 10)
                .onAppear { searchFocused = true }
            }
            Group {
                switch model.tab {
                case .transcript: transcript
                case .summary: summary
                case .notes: notes
                case .references: references
                case .context: contextualTranscript
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if !document.audioFiles.isEmpty, !recording {
                    let segments = document.displaySegments
                    ObservedPlaybackView(playback: model.playback) { player in
                        playback(player, segments: segments)
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .tint(.primary)
        .onAppear {
            let unsaved = DocumentTextWriter.shared.pending[document.id]
            tagDraft = unsaved?.tags ?? document.tags.joined(separator: ", ")
            titleDraft = unsaved?.title ?? document.title
            notesDraft = unsaved?.notes ?? document.notes
        }
        .onChange(of: document.id) { _, _ in includeSummaryReferences = false }
        .onChange(of: document.title) { previous, title in
            if DocumentTextWriter.shared.pending[document.id]?.title == nil,
               textFocus != .title || titleDraft == previous { titleDraft = title }
        }
        .onChange(of: document.notes) { previous, notes in
            if DocumentTextWriter.shared.pending[document.id]?.notes == nil,
               textFocus != .notes || notesDraft == previous { notesDraft = notes }
        }
        .onChange(of: editingTags) { _, presented in if !presented { saveTags() } }
        .onChange(of: textFocus) { old, _ in if old != nil { flushText() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in flushText() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in flushText() }
        .onDisappear {
            flushText(); saveTags()
            if model.transcriptEditorID == document.id { model.transcriptEditorID = nil }
        }
        .onChange(of: editedParagraph?.id) { _, _ in updateEditorState() }
        .onChange(of: editedSegmentID) { _, _ in updateEditorState() }
        .onChange(of: renameSpeakerID) { _, _ in updateEditorState() }
        .sheet(isPresented: $showingTranscriptHistory) {
            TranscriptHistoryView(document: document).siftInterfaceLanguage(model.preferences.interfaceLanguage)
        }
        .sheet(item: $editedParagraph, onDismiss: { updateEditorState(); model.runQueuedSummaries() }) { paragraph in paragraphEditor(paragraph) }
        .sheet(item: $inspectedEdit) { edit in
            if let parent = document.segments.first(where: { $0.id == edit.parentSegmentID }) {
                VStack(alignment: .leading, spacing: 18) {
                    Text(language.text("발화 수정 이력", "Transcript edit history")).font(.title2.bold())
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(language.text("원래 전사", "Original transcript")).font(.headline)
                            Text(parent.text).textSelection(.enabled)
                            Divider().padding(.vertical, 4)
                            Text(language.text("내 수정본", "My edit")).font(.headline)
                            Text(edit.text).textSelection(.enabled)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack { Spacer(); Button(language.text("완료", "Done")) { inspectedEdit = nil }.keyboardShortcut(.defaultAction) }
                }.padding(24).frame(width: 450, height: 340)
            }
        }
        .sheet(isPresented: Binding(get: { editedSegmentID != nil }, set: { if !$0 { editedSegmentID = nil } }), onDismiss: { updateEditorState(); model.runQueuedSummaries() }) {
            VStack(alignment: .leading, spacing: 16) {
                Text(language.text("전사 수정", "Edit transcript")).font(.title2.weight(.semibold))
                Text(language.text("원래 전사는 이력에 보존됩니다.", "The original transcript is preserved in history.")).font(SiftTypography.secondary).foregroundStyle(.secondary)
                TextEditor(text: $editedText).font(.body).frame(height: 180).padding(8).overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                if let sheetError { Label(sheetError, systemImage: "exclamationmark.triangle").font(.callout) }
                HStack {
                    Button(language.text("취소", "Cancel")) { editedSegmentID = nil }
                    Spacer()
                    Button(language.text("수정 저장", "Save changes")) {
                        guard let id = editedSegmentID else { return }
                        var editError: Error?
                        let saved = model.patch(id: document.id) { doc in
                            do { try doc.editSegment(id: id, text: editedText) }
                            catch { editError = error }
                        }
                        if let editError { sheetError = editError.localizedDescription }
                        else if saved { editedSegmentID = nil }
                        else { sheetError = model.errorMessage ?? language.text("수정본을 저장하지 못했습니다.", "Could not save your changes.") }
                    }.buttonStyle(.bordered)
                }
            }.padding(28).frame(width: 500)
        }
        .sheet(isPresented: Binding(get: { renameSpeakerID != nil }, set: { if !$0 { renameSpeakerID = nil } }), onDismiss: { updateEditorState(); model.runQueuedSummaries() }) {
            VStack(alignment: .leading, spacing: 20) {
                Text(language.text("화자 이름", "Speaker name")).font(.title2.bold())
                TextField(language.text("이름", "Name"), text: $speakerName).textFieldStyle(.roundedBorder)
                if let sheetError { Label(sheetError, systemImage: "exclamationmark.triangle").font(.callout) }
                HStack {
                    Spacer()
                    Button(language.text("취소", "Cancel")) { renameSpeakerID = nil }
                    Button(language.text("저장", "Save"), action: saveSpeakerName).buttonStyle(.bordered)
                }
            }.padding(28).frame(width: 360)
        }
    }

    private var documentActions: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if model.tab == .transcript || model.tab == .context {
                Button { showsTimeline.toggle() } label: {
                    Label(language.text("타임라인", "Timeline"), systemImage: showsTimeline ? "clock.fill" : "clock")
                }.buttonStyle(ReaderButtonStyle())
                    .accessibilityValue(showsTimeline ? language.text("켜짐", "On") : language.text("꺼짐", "Off"))
                    .help(language.text("전사 시간과 화자 타임라인 표시 전환", "Show or hide transcript times and the speaker timeline"))
            }
            if model.tab == .transcript, !recording, let paragraph = readerActionParagraph {
                Menu {
                    if canPlayAudio {
                        Button(language.text("선택한 문단으로 이동", "Seek to selected paragraph"), systemImage: "clock") {
                            model.seek(paragraph.start)
                        }
                        Button(language.text("여기부터 재생", "Play from here"), systemImage: "play.fill") {
                            model.play(document: document, at: paragraph.start)
                        }
                        Divider()
                    }
                    Button(language.text("선택한 문단 수정…", "Edit selected paragraph…"), systemImage: "pencil") { beginEditing(paragraph) }
                    if paragraph.representative.speakerID != nil {
                        Button(language.text("화자 이름 바꾸기…", "Rename speaker…"), systemImage: "person") { beginRenaming(paragraph) }
                    }
                } label: {
                    Label(language.text("전사 편집", "Edit transcript"), systemImage: "pencil")
                        .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 12).frame(height: 34)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(busy)
            }
            if model.tab != .summary {
                Button {
                    if document.summary.isEmpty { generateSummary(.standard) }
                    else { model.tab = .summary }
                } label: {
                    Label(document.summary.isEmpty ? summaryActionLabel : language.text("요약 보기", "View summary"),
                          systemImage: "text.alignleft").labelStyle(.titleAndIcon)
                }.buttonStyle(ReaderButtonStyle(prominent: true))
                    .disabled(document.summary.isEmpty && (summaryActionUnavailable || document.displaySegments.isEmpty))
            }
                Menu {
                    if !recording {
                        Button(language.text("로컬 모델로 다시 전사", "Transcribe again locally"), systemImage: "waveform") {
                            if model.localModelInstalled { model.transcribeLocally() }
                            else { showSettings(.models) }
                        }
                        .disabled(localActionUnavailable || document.audioFiles.isEmpty)
                        Button(language.text("작은 목소리까지 다시 전사", "Include quiet speech"), systemImage: "ear") {
                            if model.localModelInstalled { model.transcribeLocally(includeQuietSpeech: true) }
                            else { showSettings(.models) }
                        }
                        .disabled(localActionUnavailable || document.audioFiles.isEmpty)
                        .help(language.text("말소리 검출을 건너뜁니다. 잡음이 글자로 나타날 수 있습니다.", "Skips speech detection. Noise may appear as text."))
                        if !document.attachments.isEmpty {
                            Button(language.text("자료 용어를 참고해 다시 전사", "Transcribe with reference terms"), systemImage: "text.magnifyingglass") {
                                if model.localModelInstalled { model.transcribeLocally(useReferences: true) }
                                else { showSettings(.models) }
                            }
                            .disabled(localActionUnavailable || document.audioFiles.isEmpty)
                        }
                    }
                    Button(language.text("전사 전체 복사", "Copy transcript"), systemImage: "doc.on.doc", action: copyReadableTranscript)
                        .disabled((recording ? model.liveSegments : document.displaySegments).isEmpty)
                    Button(language.text("전사 내보내기…", "Export transcript…"), systemImage: "square.and.arrow.up") { model.exportTranscript(document) }
                    Button(language.text("전사 이력…", "Transcript history…"), systemImage: "clock.arrow.circlepath") { showingTranscriptHistory = true }
                        .disabled(document.segments.isEmpty && document.contextualSegments.isEmpty && document.contextualHistory.isEmpty)
                    if !model.categories.isEmpty || document.categoryID != nil {
                        RecordingFolderMenu(document: document)
                    }
                    Button(language.text("원본 폴더 열기", "Open original folder"), systemImage: "folder") { model.revealRecording(document) }
                    Button(language.text("자료 첨부…", "Attach files…"), systemImage: "paperclip") { model.attachReferences() }.disabled(busy)
                    Divider()
                    Button(language.text("오디오를 API로 전사…", "Transcribe audio with an API…"), systemImage: "waveform") {
                        model.requestCloudTranscription()
                    }.disabled(recording || busy || document.audioFiles.isEmpty || model.pendingCloudSaves[document.id] != nil)
                } label: { Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).frame(width: 34, height: 34) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(language.text("녹음 작업", "Recording actions"))
        }.documentColumn().padding(.top, 8).padding(.bottom, 4)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(language.text("녹음 제목", "Recording title"), text: Binding(get: { titleDraft }, set: { text in
                titleDraft = text
                DocumentTextWriter.shared.update(\.title, to: text, id: document.id, model: model)
            }), axis: .vertical)
            .textFieldStyle(.plain).lineLimit(1...2).focused($textFocus, equals: .title)
            .font(SiftTypography.title).accessibilityLabel(language.text("녹음 제목", "Recording title"))
            HStack(spacing: 7) {
                Text(document.createdAt.formatted(.dateTime.year().month().day().hour().minute().locale(language.locale)))
                if !recording {
                    Text("·").accessibilityHidden(true)
                    Text(durationLabel(document.duration)).monospacedDigit()
                }
                Text("·").accessibilityHidden(true)
                Text(LocalLanguage(rawValue: document.language)?.displayName(in: language) ?? document.language)
                if folder == nil && visibleTags.isEmpty {
                    Text("·").accessibilityHidden(true)
                    tagEditor
                }
            }.font(.callout).foregroundStyle(.secondary)
            if folder != nil || !visibleTags.isEmpty {
                HStack(spacing: 12) {
                    if let folder {
                        Menu {
                            RecordingFolderDestinations(document: document)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "folder")
                                Text(folder.name).lineLimit(1)
                                Image(systemName: "chevron.down").font(SiftTypography.secondary)
                            }.padding(.vertical, 4)
                        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(.secondary)
                            .frame(maxWidth: 168, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                            .help(model.folderPath(folder.id))
                    }
                    tagEditor
                    Spacer(minLength: 0)
                }.font(.callout)
            }
        }.documentColumn().padding(.top, 10).padding(.bottom, 6)
    }

    private var folder: RecordingCategory? {
        model.categories.first { $0.id == document.categoryID }
    }

    // Autosaving the first or last tag must not move the popover's anchor mid-edit.
    private var visibleTags: [String] { editingTags ? tagsBeforeEditing : document.tags }

    private var tagEditor: some View {
        Button {
            tagsBeforeEditing = document.tags
            tagDraft = DocumentTextWriter.shared.pending[document.id]?.tags ?? document.tags.joined(separator: ", ")
            editingTags = true
        } label: {
            HStack(spacing: 5) {
                if visibleTags.isEmpty {
                    Label(language.text("태그 추가", "Add tags"), systemImage: "tag")
                } else {
                    ForEach(Array(visibleTags.prefix(2).enumerated()), id: \.offset) { _, tag in
                        Text("#\(tag)").lineLimit(1).truncationMode(.tail)
                            .padding(.vertical, 3)
                    }
                    if visibleTags.count > 2 { Text("+\(visibleTags.count - 2)").monospacedDigit() }
                }
            }.padding(.vertical, 5)
        }.buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel(language.text("태그 편집", "Edit tags")).accessibilityValue(document.tags.joined(separator: ", "))
            .help(language.text("태그 편집", "Edit tags"))
            .popover(isPresented: $editingTags) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(language.text("태그", "Tags")).font(.headline)
                    TextField(language.text("쉼표로 구분", "Separate with commas"), text: Binding(get: { tagDraft }, set: {
                        tagDraft = $0
                        DocumentTextWriter.shared.update(\.tags, to: $0, id: document.id, model: model)
                    }))
                        .textFieldStyle(.roundedBorder).focused($tagFieldFocused)
                        .onAppear { tagFieldFocused = true }.onSubmit { editingTags = false }
                    HStack { Spacer(); Button(language.text("완료", "Done")) { editingTags = false }.keyboardShortcut(.defaultAction) }
                }.padding(16).frame(width: 245)
            }
    }

    private var recordingBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(model.recordingNeedsSave || model.capture.isPaused ? Color.orange : (model.capture.isRecording ? .red : .secondary)).frame(width: 7, height: 7)
                Text(model.recordingStatus).font(.system(size: 14, weight: .semibold))
                Text(durationLabel(model.capture.elapsed)).monospacedDigit().font(.system(size: 14))
                Spacer()
                LevelMeter(level: model.capture.level).frame(minWidth: 16, idealWidth: 64, maxWidth: 72, minHeight: 22, maxHeight: 22).accessibilityLabel(language.text("입력 음량", "Input level"))
                Button { openWindow(id: "live-captions") } label: { Image(systemName: "captions.bubble").fontWeight(.semibold) }.buttonStyle(ReaderButtonStyle()).help(language.text("작은 실시간 자막 창", "Floating live captions")).accessibilityLabel(language.text("실시간 자막 창 열기", "Open live captions"))
                if model.capture.isRecording && !model.startingRecording && !model.stoppingRecording {
                    let paused = model.capture.isPaused
                    Button {
                        if model.capture.isPaused { model.capture.resume() }
                        else { model.capture.pause() }
                    } label: {
                        Label(paused ? language.text("이어서 녹음", "Resume") : language.text("일시정지", "Pause"),
                              systemImage: paused ? "play.fill" : "pause.fill")
                            .fixedSize()
                    }.buttonStyle(ReaderButtonStyle(prominent: paused))
                }
                Button { Task { await model.stopRecording() } } label: {
                    Label(model.recordingActionTitle, systemImage: model.recordingNeedsSave ? "arrow.clockwise" : "stop.fill")
                }.buttonStyle(ReaderButtonStyle(destructive: true)).disabled(model.stoppingRecording)
            }
            Text(model.recordingNeedsSave ? language.text("녹음은 멈췄습니다. 저장 공간과 접근 권한을 확인한 뒤 다시 저장해 주세요.", "Recording stopped. Check storage space and permissions, then try saving again.") : (model.capture.errorMessage ?? model.localCaptionStatus))
                .font(SiftTypography.secondary).foregroundStyle(model.capture.errorMessage == nil ? Color.secondary : .orange)
        }.padding(16)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .documentColumn().padding(.top, 8).padding(.bottom, 12)
    }

    private var transcript: some View {
        let query = model.transcriptSearch
        let labels = speakerLabels
        let speakerParts = Set(document.displaySegments.compactMap { segment -> String? in
            guard let id = segment.speakerID, id.hasPrefix("part-") else { return nil }
            return id.split(separator: ":").first.map(String.init)
        })
        let contains = LibrarySearchIndex.matcher(for: query)
        let matches: (TranscriptSegment) -> Bool = { segment in
            query.isEmpty || contains(segment.text) || contains(labels.name(for: segment, language: language) ?? "")
        }
        let allParagraphs = TranscriptParagraph.group(recording ? model.liveSegments : document.displaySegments)
        let current = allParagraphs.filter { paragraph in
            query.isEmpty || contains(paragraph.text) || paragraph.segments.contains(where: matches)
        }
        let preserved = document.unmatchedEdits.filter(matches)
        return Group {
            if current.isEmpty && preserved.isEmpty {
                if !model.transcriptSearch.isEmpty {
                    emptyState(icon: "magnifyingglass", title: language.text("검색 결과가 없습니다", "No matches"), message: language.text("다른 단어나 화자 이름을 입력해 보세요.", "Try another word or speaker name."))
                } else if document.pendingLocalFinalizationFrom != nil && !recording {
                    emptyState(icon: "waveform", title: language.text("녹음이 저장되었습니다", "Recording saved"),
                               message: busy ? language.text("전사가 끝나면 여기에 표시됩니다.", "The transcript will appear here when ready.") : language.text("전사 마무리를 계속하면 여기에 표시됩니다.", "Continue transcription to show the text here."))
                } else {
                    emptyState(icon: recording ? "waveform" : "text.alignleft",
                               title: recording ? language.text("자막을 기다리는 중", "Waiting for captions") : language.text("아직 전사가 없습니다", "No transcript yet"),
                               message: recording ? language.text("인식된 음성이 여기에 표시됩니다.", "Recognized speech appears here.") : language.text("도구 막대의 녹음 작업에서 로컬 모델로 전사할 수 있습니다.", "Use Recording actions in the toolbar to transcribe locally."))
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 26) {
                            if speakerParts.count > 1 {
                                Label(language.text("긴 녹음은 같은 화자에게 여러 번호가 붙을 수 있습니다.", "Speakers are numbered independently across audio parts."), systemImage: "info.circle")
                                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
                            }
                            if !current.isEmpty && !preserved.isEmpty {
                                Button {
                                    proxy.scrollTo("preserved-edits", anchor: .top)
                                } label: {
                                    Label(language.text("보관한 수정본 \(preserved.count)개", "\(preserved.count) preserved edits"), systemImage: "text.badge.checkmark")
                                }.buttonStyle(.borderless).font(.callout)
                            }
                            if recording {
                                ForEach(Array(current.enumerated()), id: \.element.id) { index, paragraph in
                                    let previous = index > 0 ? current[index - 1].representative : nil
                                    let continuesSpeaker = previous.map {
                                        $0.speakerID == paragraph.representative.speakerID && labels.name(for: $0, language: language) == labels.name(for: paragraph.representative, language: language)
                                    } ?? false
                                    paragraphPassage(paragraph, labels: labels, showsSpeaker: !continuesSpeaker).transition(.opacity)
                                }
                            } else if !current.isEmpty {
                                TranscriptDocumentText(paragraphs: current,
                                    speakerNames: Dictionary(uniqueKeysWithValues: current.compactMap { paragraph in
                                        labels.name(for: paragraph.representative, language: language).map { (paragraph.id, $0) }
                                    }), query: query, showsTimeline: showsTimeline, playingSegmentID: playingSegment?.id,
                                    seek: !canPlayAudio ? nil : { model.seek($0) },
                                    play: !canPlayAudio ? nil : { model.play(document: document, at: $0.start) },
                                    edit: busy ? nil : beginEditing, rename: busy ? nil : beginRenaming,
                                    inspect: { inspectedEdit = $0 },
                                    focusParagraph: { if focusedReaderParagraphID != $0 { focusedReaderParagraphID = $0 } })
                                    .id(document.id)
                            }
                            if !preserved.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Divider().padding(.bottom, 6)
                                    Text(language.text("보관한 수정본", "Preserved edits")).font(.headline).accessibilityAddTraits(.isHeader)
                                    Text(language.text("새 전사의 구간과 연결되지 않은 이전 수정 내용입니다.", "Earlier edits that could not be matched to the new transcript."))
                                        .font(.callout).foregroundStyle(.secondary)
                                }.id("preserved-edits")
                                ForEach(preserved) { segment in passage(segment, labels: labels) }
                            }
                            if recording {
                                Label(language.text("듣는 중…", "Listening…"), systemImage: "waveform")
                                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
                            }
                        }.documentColumn().padding(.top, 18).padding(.bottom, recording ? 80 : playerClearance + 28)
                        .background { ReaderScrollStyle().allowsHitTesting(false).accessibilityHidden(true) }
                        .animation(recording && !reduceMotion ? .easeOut(duration: 0.18) : nil, value: current.map(\.id))
                        .background {
                            if recording {
                                LiveScrollObserver(following: followsLiveTail && !showingSearch && model.transcriptSearch.isEmpty) {
                                    followsLiveTail = $0
                                }
                                .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if recording && !followsLiveTail && !showingSearch && model.transcriptSearch.isEmpty {
                            Button(language.text("최신 자막으로", "Latest captions"), systemImage: "arrow.down") {
                                followsLiveTail = true
                            }.buttonStyle(ReaderButtonStyle())
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
                                .padding(.bottom, 20)
                                .padding(.horizontal, 24)
                        }
                    }
                }
            }
        }
    }

    private func paragraphPassage(_ paragraph: TranscriptParagraph, labels: TranscriptSpeakerLabels, showsSpeaker: Bool) -> some View {
        TranscriptParagraphView(paragraph: paragraph, query: model.transcriptSearch, speakerName: showsSpeaker ? labels.name(for: paragraph.representative, language: language) : nil, showsTimeline: showsTimeline,
                                isPlaying: playingSegment.map { paragraph.memberIDs.contains($0.id) } ?? false,
                                canPlay: canPlayAudio, canEdit: !busy && !recording,
                                seek: { model.seek($0) },
                                play: { model.play(document: document, at: paragraph.start) },
                                edit: { beginEditing(paragraph) }, rename: { beginRenaming(paragraph) })
    }

    private func beginEditing(_ paragraph: TranscriptParagraph) {
        sheetError = nil
        paragraphDrafts = Dictionary(uniqueKeysWithValues: paragraph.segments.map { ($0.id, $0.text) })
        model.transcriptEditorID = document.id
        editedParagraph = paragraph
    }

    private func saveSpeakerName() {
        guard let segment = renamedSpeakerSegment else { return }
        let trimmed = speakerName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == speakerOriginalName { renameSpeakerID = nil; return }
        var renamed = false
        let saved = model.patch(id: document.id) { doc in
            renamed = doc.renameSpeaker(in: segment, to: trimmed.isEmpty ? nil : trimmed)
        }
        if saved && renamed { renameSpeakerID = nil }
        else if saved {
            sheetError = language.text("현재 전사에서 이 화자를 찾을 수 없습니다. 창을 닫고 다시 선택해 주세요.", "This speaker is no longer in the current transcript. Close this sheet and select it again.")
        } else {
            sheetError = model.errorMessage ?? language.text("이름을 저장하지 못했습니다.", "Could not save this name.")
        }
    }

    private func beginRenaming(_ paragraph: TranscriptParagraph) {
        guard paragraph.representative.speakerID != nil else { return }
        sheetError = nil
        model.transcriptEditorID = document.id
        renameSpeakerID = paragraph.representative.speakerID
        renamedSpeakerSegment = paragraph.representative
        speakerName = speakerLabels.name(for: paragraph.representative, language: language) ?? ""
        speakerOriginalName = speakerName
    }

    private var readerActionParagraph: TranscriptParagraph? {
        let contains = LibrarySearchIndex.matcher(for: model.transcriptSearch)
        let labels = speakerLabels
        let matches = TranscriptParagraph.group(document.displaySegments).filter {
            model.transcriptSearch.isEmpty || contains($0.text) || contains(labels.name(for: $0.representative, language: language) ?? "")
        }
        return matches.first(where: { $0.id == focusedReaderParagraphID }) ?? matches.first
    }

    private func copyReadableTranscript() {
        let paragraphs = TranscriptParagraph.group(recording ? model.liveSegments : document.displaySegments)
        let labels = speakerLabels
        var prior: String?
        let text = paragraphs.map { paragraph in
            let name = labels.name(for: paragraph.representative, language: language)
            defer { prior = name }
            return (name != prior ? name.map { $0 + "\n" } ?? "" : "") + paragraph.text
        }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func paragraphEditor(_ paragraph: TranscriptParagraph) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(language.text("전사 수정", "Edit transcript")).font(.title2.weight(.semibold))
            Text(language.text("수정할 구간을 고르세요. 원래 전사와 시간은 이력에 보존됩니다.", "Edit the passages you need. Original text and timing remain in history."))
                .font(SiftTypography.secondary).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(paragraph.segments) { segment in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(durationLabel(segment.start)).font(SiftTypography.secondary.monospacedDigit()).foregroundStyle(.secondary)
                                Spacer()
                                if segment.parentSegmentID != nil {
                                    Text(language.text("수정본", "Edited")).font(SiftTypography.secondary).foregroundStyle(.secondary)
                                }
                            }
                            TextField(language.text("전사 내용", "Transcript text"), text: Binding(get: { paragraphDrafts[segment.id] ?? segment.text }, set: { paragraphDrafts[segment.id] = $0 }), axis: .vertical)
                                .textFieldStyle(.plain).font(SiftTypography.body).lineSpacing(5)
                                .padding(12).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                            if let parentID = segment.parentSegmentID, let original = document.segments.first(where: { $0.id == parentID }) {
                                DisclosureGroup(language.text("원래 발화 보기", "View original passage")) {
                                    Text(original.text).font(SiftTypography.secondary).foregroundStyle(.secondary)
                                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                                }.font(SiftTypography.secondary)
                            }
                        }
                    }
                }
            }
            if let sheetError { Label(sheetError, systemImage: "exclamationmark.triangle").font(.callout) }
            HStack {
                Button(language.text("취소", "Cancel")) { editedParagraph = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(language.text("수정 저장", "Save changes")) {
                    var editError: Error?
                    let saved = model.patch(id: document.id) { doc in
                        var updated = doc
                        do {
                            for segment in paragraph.segments {
                                let text = paragraphDrafts[segment.id] ?? segment.text
                                if text != segment.text { try updated.editSegment(id: segment.id, text: text) }
                            }
                            doc = updated
                        } catch { editError = error }
                    }
                    if let editError { sheetError = editError.localizedDescription }
                    else if saved { editedParagraph = nil }
                    else { sheetError = model.errorMessage ?? language.text("수정본을 저장하지 못했습니다.", "Could not save your changes.") }
                }.buttonStyle(ReaderButtonStyle(prominent: true))
            }
        }.padding(26).frame(width: 560, height: 490)
    }

    private func passage(_ segment: TranscriptSegment, labels: TranscriptSpeakerLabels) -> some View {
        let inspect: (() -> Void)? = segment.parentSegmentID != nil
            && document.segments.contains(where: { $0.id == segment.parentSegmentID })
            ? { inspectedEdit = segment } : nil
        return TranscriptPassage(segment: segment, query: model.transcriptSearch, speakerName: labels.name(for: segment, language: language), showsTimeline: showsTimeline, isRecording: recording && model.capture.isRecording,
                          isPlaying: playingSegment?.id == segment.id,
                          canPlay: canPlayAudio, canEdit: !busy && !recording, seek: {
            model.seek(segment.start)
        }, edit: {
            sheetError = nil
            model.transcriptEditorID = document.id
            editedSegmentID = segment.id
            editedText = segment.text
        }, rename: nil, inspect: inspect)
    }

    private var summary: some View {
        Group {
            if document.summary.isEmpty {
                VStack(spacing: 10) {
                    if model.summarizing[document.id] != nil {
                        ProgressView().controlSize(.small)
                        Text(language.text("전사에서 핵심 내용을 정리하고 있어요", "Summarizing the transcript…")).font(.headline)
                    } else if let progress = model.summaryDownloadProgress {
                        summaryDownload(progress)
                    } else if document.displaySegments.isEmpty {
                        Text(language.text("전사가 있으면 요약과 제목을 만들 수 있습니다.", "A transcript is needed to create a summary and title.")).font(.callout).foregroundStyle(.secondary)
                    } else if model.preferences.summaryExecution == .onDevice && !model.summaryModelInstalled {
                        Text(language.text("설정에서 요약 모델을 다운로드하세요.", "Download a summary model in Settings.")).font(.callout).foregroundStyle(.secondary)
                        Button(language.text("요약 모델 설정…", "Summary model settings…")) { showSettings(.summary) }.buttonStyle(ReaderButtonStyle())
                    } else {
                        if model.summaryProviderName != nil && !document.attachments.isEmpty {
                            Toggle(language.text("첨부 자료의 용어 포함", "Include reference terms"), isOn: $includeSummaryReferences)
                                .font(SiftTypography.secondary).fixedSize()
                        }
                        Button { generateSummary(.standard) } label: {
                            Label(summaryActionLabel, systemImage: "text.alignleft")
                        }.buttonStyle(ReaderButtonStyle(prominent: true))
                            .disabled(summaryActionUnavailable || model.summarizing[document.id] != nil)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let progress = model.summaryDownloadProgress { summaryDownload(progress) }
                        if model.summaryIsOutdated(document) {
                            Label(language.text("요약을 만든 뒤 전사가 변경되었습니다.", "The transcript has changed since this summary was created."), systemImage: "clock.arrow.circlepath")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if !document.titleEditedByUser, let suggested = document.summaryRevisions.last?.generatedTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !suggested.isEmpty, suggested != titleDraft {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(language.text("제안 제목", "Suggested title")).font(SiftTypography.secondary).foregroundStyle(.secondary)
                                Text(suggested).font(.body.weight(.medium)).textSelection(.enabled)
                                Spacer(minLength: 4)
                                Button(language.text("적용", "Apply")) {
                                    titleDraft = suggested
                                    DocumentTextWriter.shared.update(\.title, to: suggested, id: document.id, model: model)
                                    flushText()
                                }
                                .controlSize(.small)
                            }
                        }
                        if document.summaryRevisions.last?.condensedFromSections == true {
                            Text(language.text("구간별 요약을 합친 결과입니다. 중요한 내용은 전사와 함께 확인하세요.", "Combined from section summaries. Check key details against the transcript."))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        SummaryReader(document: document, provider: model.summaryProviderName,
                                      running: model.summarizing[document.id],
                                      disabled: summaryActionUnavailable || document.displaySegments.isEmpty,
                                      includeReferences: $includeSummaryReferences, generate: generateSummary)
                            .id(document.id)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).documentColumn().padding(.top, 18).padding(.bottom, playerClearance + 18).background { ReaderScrollStyle().allowsHitTesting(false) }
                }
            }
        }
    }

    private func summaryDownload(_ progress: Double) -> some View {
        DownloadModelRow(title: language.text("요약 모델", "Summary model"), bytes: model.summaryModel.downloadBytes, installed: model.summaryModelInstalled,
                         progress: progress, download: model.downloadSummaryModel, cancel: model.cancelSummaryDownload)
            .frame(maxWidth: 300)
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(language.text("내 메모", "My notes")).font(SiftTypography.secondary).foregroundStyle(.secondary)
            TextEditor(text: Binding(get: { notesDraft }, set: { text in
                notesDraft = text
                DocumentTextWriter.shared.update(\.notes, to: text, id: document.id, model: model)
            }))
            .font(SiftTypography.body).scrollContentBackground(.hidden).lineSpacing(5)
            .focused($textFocus, equals: .notes).accessibilityLabel(language.text("녹음 메모", "Recording notes"))
            Text(language.text("메모는 자동 저장되며 전사 작업과 별도로 보관됩니다.", "Notes save automatically and are kept separately from the transcript.")).font(.system(size: 13)).foregroundStyle(.secondary)
        }.documentColumn().padding(.top, 22).padding(.bottom, playerClearance + 22)
    }

    private var contextualTranscript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label(language.text("별도의 용어 참고 전사", "Transcript with reference terms"), systemImage: "text.magnifyingglass").font(.headline)
                Text(language.text("자료의 용어를 참고해 같은 녹음을 다시 읽은 결과입니다. 원래 전사와 비교할 수 있습니다.", "The same recording transcribed using reference terms. Compare it with the original transcript."))
                    .font(SiftTypography.secondary).foregroundStyle(.secondary).lineSpacing(4)
                if document.contextualSegments.isEmpty {
                    emptyState(icon: "text.magnifyingglass", title: language.text("용어 검토 전사가 없습니다", "No reference transcript yet"), message: language.text("자료를 첨부한 뒤 녹음 작업에서 ‘자료 용어를 참고해 다시 전사’를 선택하세요.", "Attach files, then choose Transcribe with reference terms in Recording actions."))
                } else {
                    let paragraphs = TranscriptParagraph.group(document.contextualSegments)
                    let labels = TranscriptSpeakerLabels(segments: document.contextualSegments)
                    TranscriptDocumentText(paragraphs: paragraphs,
                        speakerNames: Dictionary(uniqueKeysWithValues: paragraphs.compactMap { paragraph in
                            labels.name(for: paragraph.representative, language: language).map { (paragraph.id, $0) }
                        }), query: "", showsTimeline: showsTimeline,
                        seek: !canPlayAudio ? nil : { model.seek($0) })
                        .id(document.id)
                }
            }.documentColumn().padding(.top, 22).padding(.bottom, playerClearance + 22)
                .background { ReaderScrollStyle().allowsHitTesting(false).accessibilityHidden(true) }
        }
    }

    private var references: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(language.text("강의·회의 자료", "Reference materials")).font(.headline)
                Spacer()
                Button { model.attachReferences() } label: { Label(language.text("자료 첨부", "Attach files"), systemImage: "plus") }.buttonStyle(ReaderButtonStyle()).disabled(busy)
            }
            Text(language.text("이 Mac에서 자료의 용어를 참고해 전사합니다. API로 보낼 때는 자료 포함 여부를 따로 선택합니다.", "Reference terms help local transcription. Including them in an API request is a separate choice."))
                .font(SiftTypography.secondary).foregroundStyle(.secondary).lineSpacing(4)
            if document.attachments.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "doc.text").font(.system(size: 26, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 64, height: 64).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 18))
                    Text(language.text("자료와 함께 더 정확하게", "Bring your references")).font(.system(size: 17, weight: .semibold))
                    Text(language.text("강의 슬라이드나 회의 자료를 첨부하고\n전문 용어를 참고해 전사할 수 있습니다.", "Attach lecture slides or meeting notes\nto use their terminology during transcription."))
                        .font(SiftTypography.secondary).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(4)
                    Button(language.text("파일 선택", "Choose files")) { model.attachReferences() }.buttonStyle(ReaderButtonStyle()).disabled(busy)
                    Text(language.text("PDF · PPTX · TXT · Markdown / 파일당 30 MB", "PDF · PPTX · TXT · Markdown / 30 MB per file"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(24)
            } else {
                    LazyVStack(spacing: 12) {
                        ForEach(document.attachments) { attachment in
                            DisclosureGroup {
                                Text(String(attachment.extractedText.prefix(12000))).font(SiftTypography.secondary).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "doc.text").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(attachment.filename).font(.callout.weight(.medium))
                                        Text(language.text("\(attachment.extractedText.count.formatted())자 추출됨", "\(attachment.extractedText.count.formatted()) characters extracted")).font(.system(size: 13)).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                            }.padding(16).background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
            }
        }.documentColumn().padding(.top, 22).padding(.bottom, playerClearance + 22)
            .background { ReaderScrollStyle().allowsHitTesting(false).accessibilityHidden(true) }
        }
    }

    private func playback(_ player: PlaybackController, segments: [TranscriptSegment]) -> some View {
        let duration = player.duration > 0 ? player.duration : document.duration
        let limit = max(duration, 1)
        let activeAsset = player.assetID ?? (document.audioFiles.first { $0.source == .mixed } ?? document.audioFiles.first)?.id
        return HStack(spacing: 9) {
            Button { model.seek(max(0, player.time - 10)) } label: {
                Image(systemName: "gobackward.10").frame(width: 24, height: 30)
            }.buttonStyle(.plain).accessibilityLabel(language.text("10초 뒤로", "Back 10 seconds")).help(language.text("10초 뒤로", "Back 10 seconds"))
            Button { model.play(document: document) } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(.primary.opacity(0.07), in: Circle())
            }.buttonStyle(.plain).accessibilityLabel(player.isPlaying ? language.text("일시 정지", "Pause") : language.text("재생", "Play"))
            Button { model.seek(min(duration, player.time + 10)) } label: {
                Image(systemName: "goforward.10").frame(width: 24, height: 30)
            }.buttonStyle(.plain).accessibilityLabel(language.text("10초 앞으로", "Forward 10 seconds")).help(language.text("10초 앞으로", "Forward 10 seconds"))
            VStack(spacing: 4) {
                if showsTimeline && !segments.isEmpty {
                    TimelineStrip(segments: segments, duration: limit, progress: player.time) {
                        model.seek($0)
                    }.frame(height: 18)
                }
                HStack(spacing: 8) {
                    Text(durationLabel(player.time))
                    Slider(value: Binding(get: { min(player.time, limit) }, set: { model.seek($0) }), in: 0...limit)
                        .accessibilityLabel(language.text("오디오 재생 위치", "Playback position"))
                        .accessibilityValue("\(durationLabel(player.time)) / \(durationLabel(duration))")
                    Text(durationLabel(duration))
                }.font(SiftTypography.secondary.monospacedDigit()).foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            Menu {
                ForEach(document.audioFiles) { asset in
                    Button { model.selectAudio(asset, document: document) } label: {
                        if activeAsset == asset.id { Label(audioSourceLabel(asset.source, language: language), systemImage: "checkmark") }
                        else { Text(audioSourceLabel(asset.source, language: language)) }
                    }
                }
            } label: { Image(systemName: "waveform").frame(width: 26, height: 28) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(language.text("오디오 트랙 선택", "Choose audio track")).help(language.text("오디오 트랙 선택", "Choose audio track"))
        }
        .fontWeight(.medium)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .disabled(!canPlayAudio)
        .modifier(PlaybackSurface()).documentColumn().padding(.vertical, 12)
        .onChange(of: player.time, initial: true) { _, time in
            updatePlayingSegment(segments, time: time, playing: player.isPlaying)
        }
        .onChange(of: player.isPlaying) { _, playing in
            updatePlayingSegment(segments, time: player.time, playing: playing)
        }
        .onChange(of: segments) { _, updated in
            playingSegment = nil
            updatePlayingSegment(updated, time: player.time, playing: player.isPlaying)
        }
    }

    private func updatePlayingSegment(_ segments: [TranscriptSegment], time: Double, playing: Bool) {
        if playing, let current = playingSegment, current.start <= time, time < current.end { return }
        let next = playing ? segments.first { $0.start <= time && time < $0.end } : nil
        if next?.id != playingSegment?.id { playingSegment = next }
    }

    private func emptyState(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 25, weight: .medium)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(4)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }

    private func showSettings(_ page: SettingsPage) {
        UserDefaults.standard.set(page.rawValue, forKey: SettingsPage.defaultsKey)
        openSettings()
    }

    private var summaryActionLabel: String {
        if let provider = model.summaryProviderName {
            return language.text("\(provider)로 요약", "Summarize with \(provider)")
        }
        return language.text("요약 생성", "Create summary")
    }

    private func generateSummary(_ style: SummaryStyle) {
        flushText()
        if model.preferences.summaryExecution == .onDevice && !model.summaryModelInstalled {
            showSettings(.summary)
            return
        }
        let include = model.tab == .summary && includeSummaryReferences && !document.attachments.isEmpty
        includeSummaryReferences = false
        model.tab = .summary
        model.generateConfiguredSummary(id: document.id, style: style, includeReferences: include)
    }

    private func updateEditorState() {
        if editedParagraph != nil || editedSegmentID != nil || renameSpeakerID != nil { model.transcriptEditorID = document.id }
        else if model.transcriptEditorID == document.id { model.transcriptEditorID = nil }
    }

    private func flushText() {
        DocumentTextWriter.shared.flush(document.id, model: model)
    }

    private func saveTags() {
        DocumentTextWriter.shared.flush(document.id, model: model)
    }
}

/// AppKit sends didLiveScroll only after a user-initiated change of scroll origin.
/// New or multiline captions may move the tail without changing the reader's intent.
private struct LiveScrollObserver: NSViewRepresentable {
    let following: Bool
    let userScrolled: (Bool) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.userScrolled = userScrolled
        view.observe(view.enclosingScrollView)
        view.following = following
    }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.observe(nil) }

    final class Probe: NSView {
        var userScrolled: ((Bool) -> Void)?
        private weak var observed: NSScrollView?
        private weak var document: NSView?
        private var scheduled = false
        var following = false {
            didSet { if following && !oldValue { scheduleTail() } }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observe(window == nil ? nil : enclosingScrollView)
        }

        func observe(_ scroll: NSScrollView?) {
            guard observed !== scroll || document !== scroll?.documentView else { return }
            let center = NotificationCenter.default
            center.removeObserver(self)
            observed = scroll
            document = scroll?.documentView
            if let scroll, let document {
                center.addObserver(self, selector: #selector(didScroll), name: NSScrollView.didLiveScrollNotification, object: scroll)
                document.postsFrameChangedNotifications = true
                center.addObserver(self, selector: #selector(contentResized), name: NSView.frameDidChangeNotification, object: document)
                scheduleTail()
            }
        }

        @objc private func contentResized(_ notification: Notification) { scheduleTail() }

        private func scheduleTail() {
            guard following && !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                guard following, let scroll = observed, let document, document.bounds.height > 1 else { return }
                let y = document.isFlipped ? document.bounds.maxY - 1 : document.bounds.minY
                document.scrollToVisible(NSRect(x: scroll.documentVisibleRect.midX, y: y, width: 1, height: 1))
            }
        }

        @objc private func didScroll(_ notification: Notification) {
            guard let scroll = observed, let document = scroll.documentView else { return }
            let visible = scroll.documentVisibleRect
            let remaining = document.isFlipped ? document.bounds.maxY - visible.maxY : visible.minY - document.bounds.minY
            let atTail = remaining <= 24
            if !atTail { following = false }
            userScrolled?(atTail)
        }
    }
}

func speakerColor(_ id: String?) -> Color {
    let shades = [0.40, 0.63, 0.85]
    let index = (id ?? "").utf8.reduce(0) { ($0 + Int($1)) % shades.count }
    return Color.primary.opacity(shades[index])
}

func audioSourceLabel(_ source: AudioSource, language: InterfaceLanguage = .ko) -> String {
    switch source { case .microphone: return language.text("마이크", "Microphone"); case .system: return language.text("시스템 오디오", "System audio"); case .mixed: return language.text("마이크 + 시스템", "Microphone + system"); case .imported: return language.text("가져온 원본", "Imported audio") }
}

struct LevelMeter: View {
    let level: Float
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<16) { index in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Float(index) / 16 < max(0, min(1, level)) ? Color.siftAccent : Color.primary.opacity(0.08))
            }
        }
    }
}

struct ObservedCaptureView<Content: View>: View {
    @ObservedObject var capture: CaptureController
    @ViewBuilder let content: (CaptureController) -> Content
    var body: some View { content(capture) }
}

struct TimelineStrip: View {
    @Environment(\.interfaceLanguage) private var language
    let segments: [TranscriptSegment]
    let duration: Double
    let progress: Double
    let seek: (Double) -> Void
    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                context.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 4), with: .color(.primary.opacity(0.03)))
                for segment in segments {
                    let x = max(0, min(1, segment.start / duration)) * size.width
                    let width = max(2, min(1, max(0, segment.end - segment.start) / duration) * size.width)
                    let rect = CGRect(x: x, y: 4, width: min(width, size.width - x), height: size.height - 8)
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(speakerColor(segment.speakerID)))
                }
                let x = max(0, min(1, progress / duration)) * size.width
                context.fill(Path(CGRect(x: x, y: 0, width: 1.5, height: size.height)), with: .color(.siftAccent))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { value in seek(max(0, min(duration, value.location.x / max(1, geometry.size.width) * duration))) })
            .accessibilityLabel(language.text("화자별 타임라인", "Speaker timeline"))
        }
    }
}
