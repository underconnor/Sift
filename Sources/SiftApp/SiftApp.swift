import SwiftUI
import AppKit

private enum WorkspaceWindow: String, Codable {
    case library
}

@main
struct SiftApp: App {
    @NSApplicationDelegateAdaptor(SiftAppDelegate.self) var delegate
    @StateObject private var workspace = WorkspaceModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup("Sift", for: WorkspaceWindow.self) { _ in
            WorkspaceView()
                .environmentObject(workspace)
                .frame(minWidth: 1080, minHeight: 642)
                .tint(.siftAccent)
                .onAppear { delegate.workspace = workspace; workspace.activateLocalModels() }
        } defaultValue: { .library }
        .defaultSize(width: 1380, height: 880)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("새 녹음") {
                    openWindow(value: WorkspaceWindow.library)
                    Task { await workspace.startRecording(title: "") }
                }
                .keyboardShortcut("n")
                .disabled(workspace.recordingID != nil)
                Button("오디오 가져오기…") { workspace.importAudio() }
                    .keyboardShortcut("i")
            }
            CommandMenu("녹음") {
                Button(workspace.recordingNeedsSave ? "녹음 저장 다시 시도" : "녹음 중지") { Task { await workspace.stopRecording() } }
                    .keyboardShortcut(".", modifiers: [.command])
                    .disabled(workspace.recordingID == nil || workspace.startingRecording || workspace.stoppingRecording)
                Button("자료 첨부…") { workspace.attachReferences() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(workspace.selectedDocument == nil)
            }
        }
        Settings {
            SettingsView().environmentObject(workspace).frame(width: 820, height: 620)
        }
        Window("Sift · 실시간 자막", id: "live-captions") {
            LiveCaptionWindow(capture: workspace.capture).environmentObject(workspace)
                .frame(minWidth: 440, minHeight: 220)
                .background(FloatingWindowAccessor())
        }.defaultSize(width: 580, height: 280)
    }
}

final class SiftAppDelegate: NSObject, NSApplicationDelegate {
    weak var workspace: WorkspaceModel?
    private var waitingForLocalWork = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if waitingForLocalWork { return .terminateLater }
        let work = workspace?.quitWork ?? (WorkspaceModel.hasActiveWork ? .otherWork : .idle)
        let savedDrafts = workspace.map { DocumentTextWriter.shared.flushAll(model: $0) } ?? true
        if !savedDrafts {
            let alert = NSAlert()
            alert.messageText = "저장하지 못한 변경이 있습니다"
            alert.informativeText = "저장 공간과 접근 권한을 확인해 주세요. 지금 종료하면 저장하지 못한 제목, 메모, 태그 변경을 잃게 됩니다."
            alert.addButton(withTitle: "Sift로 돌아가기")
            if work == .idle { alert.addButton(withTitle: "저장하지 않고 종료") }
            let discard = alert.runModal() == .alertSecondButtonReturn
            return discard && workspace?.quitWork == .idle ? .terminateNow : .terminateCancel
        }
        guard work != .idle else { return .terminateNow }
        let alert = NSAlert()
        alert.addButton(withTitle: "Sift로 돌아가기")
        if work == .localProcessing, let workspace {
            alert.messageText = "로컬 작업이 진행 중입니다"
            alert.informativeText = "저장된 원본과 전사는 유지됩니다. 녹음 후 전사가 남아 있으면 다음에 녹음을 열어 ‘계속’을 눌러 주세요."
            alert.addButton(withTitle: "작업 취소 후 종료")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            waitingForLocalWork = true
            Task {
                let mayQuit = await workspace.cancelLocalWorkForQuit(writer: .shared)
                self.waitingForLocalWork = false
                sender.reply(toApplicationShouldTerminate: mayQuit)
            }
            return .terminateLater
        }
        if work == .recording {
            alert.messageText = "녹음을 저장한 뒤 종료해 주세요"
            alert.informativeText = "녹음을 중지하고 저장을 마쳐 주세요. 저장 대기 중이면 ‘저장 다시 시도’를 눌러 주세요."
        } else {
            alert.messageText = "진행 중인 작업이 있습니다"
            alert.informativeText = "진행 중인 작업의 결과가 저장된 뒤 종료해 주세요."
        }
        alert.runModal()
        return .terminateCancel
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
