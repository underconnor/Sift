import SwiftUI
import AppKit
import SiftCapture
import SiftCore

struct LiveCaptionWindow: View {
    @Environment(\.interfaceLanguage) private var language
    let capture: CaptureController
    @EnvironmentObject private var workspace: WorkspaceModel
    private var preparing: Bool { workspace.startingRecording && !capture.isRecording }
    private var interrupted: Bool { workspace.captureInterruption != nil && !preparing }

    private var heading: String {
        if preparing || capture.isPaused { return workspace.recordingStatus }
        if capture.isRecording { return language.text("실시간 자막", "Live captions") }
        if let id = workspace.lastRecordedID, workspace.isLocalProcessing(id) {
            return language.text("전사 정리 중", "Finishing transcript")
        }
        return language.text("저장된 자막", "Saved captions")
    }

    private var emptyState: String {
        if preparing { return workspace.stoppingRecording ? workspace.recordingStatus : language.text("오디오 입력을 준비하고 있습니다.", "Preparing audio input.") }
        if interrupted { return language.text("표시할 자막이 없습니다.", "No captions to show.") }
        if capture.isPaused { return language.text("녹음을 일시정지했습니다.", "Recording paused.") }
        if capture.isRecording { return language.text("듣고 있습니다…", "Listening…") }
        return language.text("녹음을 시작하면 여기에 실시간 자막이 표시됩니다.", "Start a recording to see live captions here.")
    }

    var body: some View {
        // Resolve transcript edits once per workspace revision. Clock/level ticks
        // update only the observed view with its already prepared caption tail.
        let tail = TranscriptParagraph.group(Array(workspace.liveSegments.suffix(20))).suffix(2)
        ObservedCaptureView(capture: capture) { _ in
            content(tail)
        }
    }

    private func content(_ tail: ArraySlice<TranscriptParagraph>) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                if interrupted {
                    Label(language.text("녹음 중단", "Recording interrupted"), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.headline)
                } else {
                    Circle().fill(capture.isPaused ? Color.orange : capture.isRecording ? Color.red : .secondary).frame(width: 6, height: 6)
                    Text(heading)
                        .font(.system(size: 13, weight: .semibold))
                }
                Spacer()
                Text(durationLabel(capture.elapsed)).font(.system(size: 13).monospacedDigit()).foregroundStyle(.secondary)
                if interrupted {
                    Button(language.text("확인", "OK")) { workspace.dismissCaptureInterruption() }
                        .controlSize(.small).accessibilityLabel(language.text("녹음 중단 알림 닫기", "Dismiss recording interruption"))
                } else if capture.isRecording || preparing {
                    Button(workspace.recordingActionTitle) { Task { await workspace.stopRecording() } }.buttonStyle(ReaderButtonStyle(destructive: true)).disabled(workspace.stoppingRecording)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if tail.isEmpty {
                        Text(emptyState)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(tail) { paragraph in
                        Text(paragraph.text).foregroundStyle(Color.primary).textSelection(.enabled)
                    }
                }.font(.system(size: 20, weight: .medium)).lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading)
            }.defaultScrollAnchor(.bottom)
            Text(workspace.localCaptionStatus)
                .font(.system(size: 13))
                .foregroundStyle(interrupted ? Color.primary : Color.secondary)
                .textSelection(.enabled)
        }.padding(24).background(.regularMaterial)
    }
}

struct FloatingWindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { view.window?.level = .floating }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
