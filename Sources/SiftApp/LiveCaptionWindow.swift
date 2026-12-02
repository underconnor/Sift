import SwiftUI
import AppKit
import SiftCapture

struct LiveCaptionWindow: View {
    @ObservedObject var capture: CaptureController
    @EnvironmentObject private var workspace: WorkspaceModel
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                Circle().fill(capture.isRecording ? Color.red : .secondary).frame(width: 6, height: 6)
                Text(capture.isRecording ? "실시간 자막" : "녹음 대기").font(.caption.weight(.semibold))
                Spacer()
                Text(durationLabel(capture.elapsed)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if capture.isRecording {
                    Button("중지") { Task { await workspace.stopRecording() } }.controlSize(.small).disabled(workspace.stoppingRecording)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if capture.segments.isEmpty {
                        Text(capture.isRecording ? "듣고 있습니다…" : "녹음을 시작하면 여기에 실시간 자막이 표시됩니다.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(capture.segments.suffix(3)) { segment in
                        Text(segment.text).foregroundStyle(segment.isFinal ? Color.primary : .secondary).textSelection(.enabled)
                    }
                }.font(.system(size: 20, weight: .medium)).lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading)
            }.defaultScrollAnchor(.bottom)
            Text(capture.captionStatus).font(.caption2).foregroundStyle(.tertiary)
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
