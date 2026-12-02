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
    @State private var renameSpeakerID: String?
    @State private var speakerName = ""
    @State private var editedSegmentID: UUID?
    @State private var editedText = ""
    @State private var tagDraft = ""
    @State private var sheetError: String?
    @State private var titleDraft = ""
    @State private var notesDraft = ""
    @State private var editingTags = false
    @State private var showingSearch = false
    @State private var inspectedEdit: TranscriptSegment?
    @State private var playingSegment: TranscriptSegment?
    @State private var followsLiveTail = true
    @State private var showingTranscriptHistory = false
    private enum TextFocus { case title, notes }
    @FocusState private var textFocus: TextFocus?
    @FocusState private var searchFocused: Bool

    private var recording: Bool { model.recordingID == document.id }
    private var busy: Bool { model.busyRecordings.contains(document.id) }
    private var localActionUnavailable: Bool { model.recordingID != nil || busy || model.localBusy || model.pendingCloudSaves[document.id] != nil }

    var body: some View {
        VStack(spacing: 0) {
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
            if !document.audioFiles.isEmpty, !recording {
                let segments = document.displaySegments
                ObservedPlaybackView(playback: model.playback) { player in
                    playback(player, segments: segments)
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .tint(.primary)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: generateSummary) {
                    Label(language.text("요약 생성", "Create summary"), systemImage: "text.badge.plus").labelStyle(.titleAndIcon)
                }
                .disabled(localActionUnavailable || document.displaySegments.isEmpty)
                .help(model.summaryModelInstalled ? language.text("이 Mac에서 요약과 제목 생성", "Create a summary and title on this Mac") : language.text("설정에서 요약 모델을 다운로드하세요", "Download a summary model in Settings"))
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
                    Button(language.text("전사 내보내기…", "Export transcript…"), systemImage: "square.and.arrow.up") { model.exportTranscript(document) }
                    Button(language.text("전사 이력…", "Transcript history…"), systemImage: "clock.arrow.circlepath") { showingTranscriptHistory = true }
                        .disabled(document.segments.isEmpty && document.contextualSegments.isEmpty && document.contextualHistory.isEmpty)
                    Button(language.text("원본 폴더 열기", "Open original folder"), systemImage: "folder") { model.revealRecording(document) }
                    Button(language.text("자료 첨부…", "Attach files…"), systemImage: "paperclip") { model.attachReferences() }.disabled(busy)
                    Divider()
                    Menu(language.text("API로 보내기…", "Send to an API…")) {
                        Button(language.text("오디오 전사…", "Transcribe audio…")) { model.requestCloud(.transcribe) }.disabled(document.audioFiles.isEmpty)
                        Button(language.text("전사 요약…", "Summarize transcript…")) { model.requestCloud(.summarize) }.disabled(document.displaySegments.isEmpty)
                    }.disabled(recording || busy || model.pendingCloudSaves[document.id] != nil)
                } label: { Label(language.text("녹음 작업", "Recording actions"), systemImage: "ellipsis") }
            }
        }
        .onAppear {
            let unsaved = DocumentTextWriter.shared.pending[document.id]
            tagDraft = unsaved?.tags ?? document.tags.joined(separator: ", ")
            titleDraft = unsaved?.title ?? document.title
            notesDraft = unsaved?.notes ?? document.notes
        }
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
        .onDisappear { flushText(); saveTags() }
        .sheet(isPresented: $showingTranscriptHistory) {
            TranscriptHistoryView(document: document).siftInterfaceLanguage(model.preferences.interfaceLanguage)
        }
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
        .sheet(isPresented: Binding(get: { editedSegmentID != nil }, set: { if !$0 { editedSegmentID = nil } })) {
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
        .sheet(isPresented: Binding(get: { renameSpeakerID != nil }, set: { if !$0 { renameSpeakerID = nil } })) {
            VStack(alignment: .leading, spacing: 20) {
                Text(language.text("화자 이름", "Speaker name")).font(.title2.bold())
                TextField(language.text("이름", "Name"), text: $speakerName).textFieldStyle(.roundedBorder)
                if let sheetError { Label(sheetError, systemImage: "exclamationmark.triangle").font(.callout) }
                HStack {
                    Spacer()
                    Button(language.text("취소", "Cancel")) { renameSpeakerID = nil }
                    Button(language.text("저장", "Save")) {
                        guard let id = renameSpeakerID else { return }
                        let trimmed = speakerName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let saved = model.patch(id: document.id) { doc in
                            for index in doc.segments.indices where doc.segments[index].speakerID == id {
                                doc.segments[index].speakerName = trimmed.isEmpty ? nil : trimmed
                            }
                        }
                        if saved { renameSpeakerID = nil }
                        else { sheetError = model.errorMessage ?? language.text("이름을 저장하지 못했습니다.", "Could not save this name.") }
                    }.buttonStyle(.bordered)
                }
            }.padding(28).frame(width: 360)
        }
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
                Text(document.createdAt.formatted(date: .abbreviated, time: .shortened))
                if !recording {
                    Text("·").accessibilityHidden(true)
                    Text(durationLabel(document.duration)).monospacedDigit()
                }
                Text("·").accessibilityHidden(true)
                Text(document.language == "auto" ? language.text("언어 자동 감지", "Auto-detect language") : (document.language == "en" ? "English" : (document.language.contains(",") ? "한국어 + English" : "한국어")))
            }.font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Menu {
                    Picker(language.text("카테고리", "Category"), selection: Binding<UUID?>(get: { document.categoryID }, set: { value in
                        model.patch(id: document.id) { $0.categoryID = value }
                    })) {
                        Text(language.text("미분류", "Uncategorized")).tag(UUID?.none)
                        ForEach(model.categories) { Text($0.name).tag(Optional($0.id)) }
                    }.pickerStyle(.inline)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                        Text(model.categories.first { $0.id == document.categoryID }?.name ?? language.text("미분류", "Uncategorized"))
                            .lineLimit(1)
                        Image(systemName: "chevron.down").font(SiftTypography.secondary)
                    }.padding(.vertical, 4)
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(.secondary)
                    .frame(maxWidth: 150, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                    .help(language.text("카테고리 변경", "Change category"))
                Button {
                    tagDraft = DocumentTextWriter.shared.pending[document.id]?.tags ?? document.tags.joined(separator: ", ")
                    editingTags.toggle()
                } label: {
                    HStack(spacing: 5) {
                        if document.tags.isEmpty {
                            Label(language.text("태그 추가", "Add tags"), systemImage: "tag")
                        } else {
                            ForEach(Array(document.tags.prefix(2).enumerated()), id: \.offset) { _, tag in
                                Text("#\(tag)").lineLimit(1).truncationMode(.tail)
                                    .padding(.vertical, 3)
                            }
                            if document.tags.count > 2 { Text("+\(document.tags.count - 2)").monospacedDigit() }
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
                                .textFieldStyle(.roundedBorder).onSubmit { editingTags = false }
                            HStack { Spacer(); Button(language.text("완료", "Done")) { editingTags = false }.keyboardShortcut(.defaultAction) }
                        }.padding(16).frame(width: 245)
                    }
                Spacer(minLength: 4)
            }.font(.callout)
        }.documentColumn().padding(.top, 16).padding(.bottom, 7)
    }

    private var recordingBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Circle().fill(model.recordingNeedsSave ? Color.orange : (model.capture.isRecording ? .red : .secondary)).frame(width: 7, height: 7)
                Text(model.recordingStatus).font(.callout.weight(.medium))
                Text(durationLabel(model.capture.elapsed)).monospacedDigit().font(.callout)
                Spacer()
                LevelMeter(level: model.capture.level).frame(width: 90, height: 20).accessibilityLabel(language.text("입력 음량", "Input level"))
                Button { openWindow(id: "live-captions") } label: { Image(systemName: "captions.bubble") }.buttonStyle(.plain).help(language.text("작은 실시간 자막 창", "Floating live captions")).accessibilityLabel(language.text("실시간 자막 창 열기", "Open live captions"))
                Button { Task { await model.stopRecording() } } label: {
                    Label(model.recordingActionTitle, systemImage: model.recordingNeedsSave ? "arrow.clockwise" : "stop.fill")
                }.controlSize(.small).disabled(model.stoppingRecording)
            }
            Text(model.recordingNeedsSave ? language.text("녹음은 멈췄습니다. 저장 공간과 접근 권한을 확인한 뒤 다시 저장해 주세요.", "Recording stopped. Check storage space and permissions, then try saving again.") : (model.capture.errorMessage ?? model.localCaptionStatus))
                .font(SiftTypography.secondary).foregroundStyle(model.capture.errorMessage == nil ? Color.secondary : .orange)
        }.padding(16).background(Color.siftAccent.opacity(0.055))
    }

    private var transcript: some View {
        let query = model.transcriptSearch
        let contains = LibrarySearchIndex.matcher(for: query)
        let matches: (TranscriptSegment) -> Bool = { segment in
            query.isEmpty || contains(segment.text) || contains(segment.visibleSpeaker(in: language) ?? "")
        }
        let current = (recording ? model.liveSegments : document.displaySegments).filter(matches)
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
                        LazyVStack(alignment: .leading, spacing: 17) {
                            if !current.isEmpty && !preserved.isEmpty {
                                Button {
                                    proxy.scrollTo("preserved-edits", anchor: .top)
                                } label: {
                                    Label(language.text("보관한 수정본 \(preserved.count)개", "\(preserved.count) preserved edits"), systemImage: "text.badge.checkmark")
                                }.buttonStyle(.borderless).font(.callout)
                            }
                            ForEach(current) { segment in
                                passage(segment).transition(.opacity)
                            }
                            if !preserved.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Divider().padding(.bottom, 6)
                                    Text(language.text("보관한 수정본", "Preserved edits")).font(.headline).accessibilityAddTraits(.isHeader)
                                    Text(language.text("새 전사의 구간과 연결되지 않은 이전 수정 내용입니다.", "Earlier edits that could not be matched to the new transcript."))
                                        .font(.callout).foregroundStyle(.secondary)
                                }.id("preserved-edits")
                                ForEach(preserved) { segment in passage(segment) }
                            }
                            if recording {
                                Label(language.text("듣는 중…", "Listening…"), systemImage: "waveform")
                                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
                            }
                        }.documentColumn().padding(.vertical, 22)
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
                    .overlay(alignment: .bottomTrailing) {
                        if recording && !followsLiveTail && !showingSearch && model.transcriptSearch.isEmpty {
                            Button(language.text("최신 자막으로", "Latest captions"), systemImage: "arrow.down") {
                                followsLiveTail = true
                            }.padding(10)
                        }
                    }
                }
            }
        }
    }

    private func passage(_ segment: TranscriptSegment) -> some View {
        let inspect: (() -> Void)? = segment.parentSegmentID != nil
            && document.segments.contains(where: { $0.id == segment.parentSegmentID })
            ? { inspectedEdit = segment } : nil
        return TranscriptPassage(segment: segment, query: model.transcriptSearch, isRecording: recording && model.capture.isRecording,
                          isPlaying: playingSegment?.id == segment.id,
                          canPlay: !recording && !document.audioFiles.isEmpty, canEdit: !busy && !recording, play: {
            model.play(document: document, at: segment.start)
        }, edit: {
            sheetError = nil
            editedSegmentID = segment.id
            editedText = segment.text
        }, rename: {
            sheetError = nil
            renameSpeakerID = segment.speakerID
            speakerName = segment.visibleSpeaker(in: language) ?? ""
        }, inspect: inspect)
    }

    private var summary: some View {
        Group {
            if document.summary.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "text.alignleft").font(.system(size: 23)).foregroundStyle(.secondary)
                    Text(language.text("아직 요약이 없습니다", "No summary yet")).font(.headline)
                    if let progress = model.summaryDownloadProgress {
                        summaryDownload(progress)
                    } else if document.displaySegments.isEmpty {
                        Text(language.text("전사가 있으면 요약과 제목을 만들 수 있습니다.", "A transcript is needed to create a summary and title.")).font(.callout).foregroundStyle(.secondary)
                    } else if !model.summaryModelInstalled {
                        Text(language.text("설정에서 요약 모델을 다운로드하세요.", "Download a summary model in Settings.")).font(.callout).foregroundStyle(.secondary)
                        Button(language.text("요약 모델 설정…", "Summary model settings…")) { showSettings(.summary) }
                    } else {
                        Button(language.text("요약과 제목 생성", "Create summary and title"), action: generateSummary)
                            .disabled(localActionUnavailable)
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
                        if let suggested = document.summaryRevisions.last?.generatedTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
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
                        Text(document.summary).font(SiftTypography.body).lineSpacing(5)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).documentColumn().padding(.vertical, 18)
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
        }.documentColumn().padding(.vertical, 22)
    }

    private var contextualTranscript: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(language.text("별도의 용어 참고 전사", "Transcript with reference terms"), systemImage: "text.magnifyingglass").font(.headline)
            Text(language.text("자료의 용어를 참고해 같은 녹음을 다시 읽은 결과입니다. 원래 전사와 비교할 수 있습니다.", "The same recording transcribed using reference terms. Compare it with the original transcript."))
                .font(SiftTypography.secondary).foregroundStyle(.secondary).lineSpacing(4)
            if document.contextualSegments.isEmpty {
                emptyState(icon: "text.magnifyingglass", title: language.text("용어 검토 전사가 없습니다", "No reference transcript yet"), message: language.text("자료를 첨부한 뒤 녹음 작업에서 ‘자료 용어를 참고해 다시 전사’를 선택하세요.", "Attach files, then choose Transcribe with reference terms in Recording actions."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(document.contextualSegments) { segment in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(language.text("\(durationLabel(segment.start)) – \(durationLabel(segment.end)) · 용어 참고 구간", "\(durationLabel(segment.start)) – \(durationLabel(segment.end)) · Reference pass")).font(SiftTypography.secondary.monospacedDigit()).foregroundStyle(.secondary)
                                Text(segment.text).font(SiftTypography.body).lineSpacing(6).textSelection(.enabled)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.documentColumn().padding(.vertical, 22)
    }

    private var references: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(language.text("관련 자료", "Related files")).font(.headline)
                Spacer()
                Button { model.attachReferences() } label: { Label(language.text("자료 첨부", "Attach files"), systemImage: "paperclip") }.controlSize(.small)
            }
            Text(language.text("이 Mac에서 자료의 용어를 참고해 전사합니다. API로 보낼 때는 자료 포함 여부를 따로 선택합니다.", "Reference terms help local transcription. Including them in an API request is a separate choice."))
                .font(SiftTypography.secondary).foregroundStyle(.secondary).lineSpacing(4)
            if document.attachments.isEmpty {
                emptyState(icon: "doc.on.doc", title: language.text("첨부한 자료가 없습니다", "No attachments yet"), message: "PDF · PowerPoint(.pptx) · 텍스트 · Markdown\n파일당 최대 30 MB")
            } else {
                ScrollView {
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
            }
        }.documentColumn().padding(.vertical, 22)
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
                if !segments.isEmpty {
                    TimelineStrip(segments: segments, duration: limit, progress: player.time) {
                        model.play(document: document, at: $0)
                    }.frame(height: 14)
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

    private func generateSummary() {
        flushText()
        if model.summaryModelInstalled { model.summarizeLocally() }
        else { showSettings(.summary) }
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
