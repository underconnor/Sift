import SwiftUI
import AppKit
import SiftCore

private enum WorkspaceWindow: String, Codable {
    case library
}

@main
struct SiftApp: App {
    @NSApplicationDelegateAdaptor(SiftAppDelegate.self) var delegate
    @StateObject private var workspace = WorkspaceModel()
    @Environment(\.openWindow) private var openWindow

    private var language: InterfaceLanguage { workspace.preferences.interfaceLanguage }

    var body: some Scene {
        let startupSize = NSScreen.main.map { StartupWindow.defaultSize(for: $0.visibleFrame.size) } ?? StartupWindow.preferredSize
        WindowGroup("Sift", id: "sift-library", for: WorkspaceWindow.self) { _ in
            WorkspaceView()
                .background(StartupWindowAccessor())
                .environmentObject(workspace)
                .tint(.siftAccent)
                .siftInterfaceLanguage(workspace.preferences.interfaceLanguage)
                .onAppear { delegate.workspace = workspace; workspace.activateLocalModels() }
        } defaultValue: { .library }
        .defaultSize(width: startupSize.width, height: startupSize.height)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(language.text("Sift 정보", "About Sift")) { openWindow(id: "about-sift") }
            }
            CommandGroup(replacing: .newItem) {
                Button(workspace.startRecordingLabel) {
                    openWindow(value: WorkspaceWindow.library)
                    Task { await workspace.startRecording(title: "") }
                }
                .keyboardShortcut("n")
                .disabled(workspace.transcriptEditorID != nil || workspace.recordingID != nil || workspace.startingRecording || workspace.stoppingRecording)
                Button(language.text("녹음 검색…", "Search recordings…")) {
                    openWindow(value: WorkspaceWindow.library)
                    workspace.showCommandSearch = true
                }.keyboardShortcut("k")
                    .disabled(workspace.transcriptEditorID != nil)
                Button(language.text("오디오 가져오기…", "Import Audio…")) { workspace.importAudio() }
                    .keyboardShortcut("i")
                    .disabled(workspace.transcriptEditorID != nil || workspace.importingAudio)
            }
            CommandMenu(language.text("녹음", "Recording")) {
                Button(workspace.recordingID == nil && !workspace.startingRecording ? language.text("녹음 중지", "Stop Recording") : workspace.recordingActionTitle) { Task { await workspace.stopRecording() } }
                    .keyboardShortcut(".", modifiers: [.command])
                    .disabled((workspace.recordingID == nil && !workspace.startingRecording) || workspace.stoppingRecording)
                Button(language.text("자료 첨부…", "Attach References…")) { workspace.attachReferences() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(workspace.transcriptEditorID != nil || workspace.selectedDocument == nil)
            }
        }
        Window(language.text("Sift 정보", "About Sift"), id: "about-sift") {
            AboutSiftView().siftInterfaceLanguage(language)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)
        Settings {
            SettingsView().environmentObject(workspace).frame(width: 820, height: 620)
                .siftInterfaceLanguage(workspace.preferences.interfaceLanguage)
        }
        Window(language.text("Sift · 실시간 자막", "Sift · Live Captions"), id: "live-captions") {
            LiveCaptionWindow(capture: workspace.capture).environmentObject(workspace)
                .siftInterfaceLanguage(workspace.preferences.interfaceLanguage)
                .frame(minWidth: 440, minHeight: 220)
                .background(FloatingWindowAccessor())
        }.defaultSize(width: 580, height: 280)
    }
}

final class SiftAppDelegate: NSObject, NSApplicationDelegate {
    weak var workspace: WorkspaceModel?
    private var waitingForQuit = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if waitingForQuit { return .terminateLater }
        let language = workspace?.preferences.interfaceLanguage ?? .system
        if workspace?.transcriptEditorID != nil {
            let alert = NSAlert()
            alert.messageText = language.text("전사를 수정 중입니다", "A transcript editor is open")
            alert.informativeText = language.text("수정 창에서 저장하거나 취소한 뒤 종료해 주세요.", "Save or cancel in the editor before quitting.")
            alert.addButton(withTitle: language.text("수정으로 돌아가기", "Return to editor"))
            alert.runModal()
            return .terminateCancel
        }
        let work = workspace?.quitWork ?? (WorkspaceModel.hasActiveWork ? .otherWork : .idle)
        let savedDrafts = workspace.map { DocumentTextWriter.shared.flushAll(model: $0) } ?? true
        if !savedDrafts {
            let alert = NSAlert()
            alert.messageText = language.text("저장하지 못한 변경이 있습니다", "Some changes could not be saved")
            alert.informativeText = language.text("저장 공간과 접근 권한을 확인해 주세요. 지금 종료하면 저장하지 못한 제목, 메모, 태그 변경을 잃게 됩니다.", "Check your available storage and permissions. Quitting now will discard unsaved changes to titles, notes, and tags.")
            alert.addButton(withTitle: language.text("Sift로 돌아가기", "Return to Sift"))
            if work == .idle { alert.addButton(withTitle: language.text("저장하지 않고 종료", "Quit Without Saving")) }
            let discard = alert.runModal() == .alertSecondButtonReturn
            return discard && workspace?.quitWork == .idle ? .terminateNow : .terminateCancel
        }
        guard work != .idle else { return .terminateNow }
        let alert = NSAlert()
        alert.addButton(withTitle: language.text("Sift로 돌아가기", "Return to Sift"))
        if let workspace, workspace.startingRecording, !workspace.stoppingRecording, !workspace.capture.isRecording,
           let id = workspace.recordingID {
            alert.messageText = language.text("녹음 입력을 준비하고 있습니다", "Recording input is being prepared")
            alert.informativeText = language.text("준비를 취소하고 종료할 수 있습니다. 이미 녹음이 시작되었다면 Sift에서 녹음을 중지해 주세요.", "You can cancel preparation and quit. If recording has already started, stop it in Sift before quitting.")
            alert.addButton(withTitle: language.text("준비 취소 후 종료", "Cancel Preparation and Quit"))
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            return finishQuit(sender, workspace: workspace) { await workspace.cancelPreparationForQuit(id: id, writer: .shared) }
        }
        if work == .localProcessing, let workspace {
            alert.messageText = language.text("로컬 작업이 진행 중입니다", "On-device processing is in progress")
            alert.informativeText = language.text("저장된 원본과 전사는 유지됩니다. 녹음 후 전사가 남아 있으면 다음에 녹음을 열어 ‘계속’을 눌러 주세요.", "Your saved audio and transcript will be kept. To finish a pending transcript, reopen the recording and choose Continue.")
            alert.addButton(withTitle: language.text("작업 취소 후 종료", "Cancel Processing and Quit"))
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            return finishQuit(sender, workspace: workspace) { await workspace.cancelLocalWorkForQuit(writer: .shared) }
        }
        if work == .recording {
            alert.messageText = language.text("녹음을 저장한 뒤 종료해 주세요", "Save the recording before quitting")
            alert.informativeText = language.text("녹음을 중지하고 저장을 마쳐 주세요. 저장 대기 중이면 ‘저장 다시 시도’를 눌러 주세요.", "Stop recording and wait for it to save. If saving is pending, choose Retry Saving.")
        } else {
            alert.messageText = language.text("진행 중인 작업이 있습니다", "Work is still in progress")
            alert.informativeText = language.text("진행 중인 작업의 결과가 저장된 뒤 종료해 주세요.", "Wait for the results to be saved before quitting.")
        }
        alert.runModal()
        return .terminateCancel
    }

    @MainActor private func finishQuit(_ sender: NSApplication, workspace: WorkspaceModel,
                            after operation: @escaping @MainActor () async -> Bool) -> NSApplication.TerminateReply {
        waitingForQuit = true
        Task {
            let mayQuit = await operation()
            self.waitingForQuit = false
            sender.reply(toApplicationShouldTerminate: mayQuit)
            if !mayQuit {
                let language = workspace.preferences.interfaceLanguage
                let alert = NSAlert()
                alert.messageText = language.text("Sift를 종료하지 않았습니다", "Sift is still open")
                if workspace.recordingNeedsSave || !DocumentTextWriter.shared.pending.isEmpty {
                    alert.informativeText = language.text("변경 사항을 저장하지 못했습니다. 저장 공간과 접근 권한을 확인한 뒤 다시 시도해 주세요.", "Your changes could not be saved. Check your available storage and permissions, then try again.")
                } else {
                    alert.informativeText = language.text("녹음이나 다른 작업의 상태가 변경되었습니다. 진행 상황을 확인한 뒤 다시 종료해 주세요.", "The recording or another task changed while Sift was preparing to quit. Check its progress and try again.")
                }
                alert.addButton(withTitle: language.text("확인", "OK"))
                alert.runModal()
            }
        }
        return .terminateLater
    }
}

extension Color {
    static let siftAccent = Color(nsColor: .labelColor)
}

func durationLabel(_ time: TimeInterval) -> String {
    let seconds = Int(max(0, min(time.isFinite ? time : 0, 315_360_000)))
    if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
}
