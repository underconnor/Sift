import SwiftUI
import AppKit

@main
struct SiftApp: App {
    @NSApplicationDelegateAdaptor(SiftAppDelegate.self) var delegate
    @StateObject private var workspace = WorkspaceModel()

    var body: some Scene {
        WindowGroup("Sift") {
            WorkspaceView()
                .environmentObject(workspace)
                .frame(minWidth: 1080, minHeight: 680)
                .tint(.siftAccent)
                .onAppear { delegate.workspace = workspace }
        }
        .defaultSize(width: 1380, height: 880)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("새 녹음") { workspace.showRecordingSetup = true }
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
            SettingsView().environmentObject(workspace).frame(width: 560, height: 440)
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
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let savedDrafts = workspace.map { DocumentTextWriter.shared.flushAll(model: $0) } ?? true
        if !WorkspaceModel.hasActiveWork {
            guard !savedDrafts else { return .terminateNow }
            let alert = NSAlert()
            alert.messageText = "저장하지 못한 변경이 있습니다"
            alert.informativeText = "저장 공간과 접근 권한을 확인해 주세요. 지금 종료하면 저장하지 못한 제목, 메모, 태그 변경을 잃게 됩니다."
            alert.addButton(withTitle: "Sift로 돌아가기")
            alert.addButton(withTitle: "저장하지 않고 종료")
            return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
        }
        let alert = NSAlert()
        alert.messageText = "진행 중인 작업이 있습니다"
        alert.informativeText = "녹음을 중지하고 저장을 마친 뒤 종료해 주세요. 저장 대기 중이면 ‘저장 다시 시도’를 눌러 주세요. 전사 작업은 완료하거나 취소할 수 있습니다."
        alert.addButton(withTitle: "Sift로 돌아가기")
        alert.runModal()
        return .terminateCancel
    }
}

extension Color {
    static let siftAccent = Color(red: 0.12, green: 0.43, blue: 0.40)
}

func durationLabel(_ time: TimeInterval) -> String {
    let seconds = Int(max(0, min(time.isFinite ? time : 0, 315_360_000)))
    if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
}
