import SwiftUI
import AppKit
import SiftCapture

struct LiveCaptionWindow: View {
    @ObservedObject var capture: CaptureController
    @EnvironmentObject private var workspace: WorkspaceModel
    var body: some View {
        let preparing = workspace.startingRecording && !capture.isRecording
        let interrupted = workspace.captureInterruption != nil && !preparing
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                if interrupted {
                    Label("녹음 중단", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.headline)
                } else {
                    Circle().fill(capture.isRecording ? Color.red : .secondary).frame(width: 6, height: 6)
                    Text(preparing ? "입력 준비 중" : (capture.isRecording ? "실시간 자막" : (workspace.lastRecordedID.map { workspace.isLocalProcessing($0) } == true ? "전사 정리 중" : "저장된 자막")))
                        .font(.caption.weight(.semibold))
                }
                Spacer()
                Text(durationLabel(capture.elapsed)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if interrupted {
                    Button("확인") { workspace.dismissCaptureInterruption() }
                        .controlSize(.small).accessibilityLabel("녹음 중단 알림 닫기")
                } else if capture.isRecording || preparing {
                    Button(preparing ? "준비 취소" : "중지") { Task { await workspace.stopRecording() } }.controlSize(.small).disabled(workspace.stoppingRecording)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if workspace.liveSegments.isEmpty {
                        Text(preparing ? "오디오 입력을 준비하고 있습니다." : (interrupted ? "표시할 자막이 없습니다." : (capture.isRecording ? "듣고 있습니다…" : "녹음을 시작하면 여기에 실시간 자막이 표시됩니다.")))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(workspace.liveSegments.suffix(3)) { segment in
                        Text(segment.text).foregroundStyle(segment.isFinal ? Color.primary : .secondary).textSelection(.enabled)
                    }
                }.font(.system(size: 20, weight: .medium)).lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading)
            }.defaultScrollAnchor(.bottom)
            Text(workspace.localCaptionStatus)
                .font(interrupted ? .callout : .caption2)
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
