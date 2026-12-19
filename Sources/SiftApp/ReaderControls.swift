import SwiftUI
import SiftCore

/// Small controls share one restrained surface, with pointer feedback and no native bezel.
struct ReaderButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 12).frame(minHeight: 34)
            .foregroundStyle(prominent ? Color(nsColor: .textBackgroundColor) : (destructive ? .red : .primary))
            .background(prominent ? Color.primary : Color.primary.opacity(configuration.isPressed ? 0.12 : (hovering ? 0.085 : 0.045)), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

struct SidebarRecorderWidget: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    let action: () -> Void
    let showRecording: () -> Void

    var body: some View {
        ObservedCaptureView(capture: model.capture) { capture in
            VStack(alignment: .leading, spacing: 12) {
                if model.recordingID != nil {
                    Button(action: showRecording) {
                        HStack(spacing: 8) {
                            Circle().fill(model.recordingNeedsSave || capture.isPaused ? Color.orange : .red).frame(width: 7, height: 7)
                            Text(model.recordingStatus).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(durationLabel(capture.elapsed)).font(.system(size: 13, weight: .medium).monospacedDigit())
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .help(language.text("진행 중인 녹음 열기", "Open current recording"))
                    HStack(spacing: 12) {
                        LevelMeter(level: capture.level).frame(maxWidth: .infinity).frame(height: 22)
                            .accessibilityLabel(language.text("입력 음량", "Input level"))
                        Button(action: action) {
                            Image(systemName: model.recordingNeedsSave ? "arrow.clockwise" : "stop.fill")
                                .font(.system(size: 13, weight: .semibold)).frame(width: 12)
                        }.buttonStyle(ReaderButtonStyle(destructive: true))
                            .disabled(model.stoppingRecording)
                            .help(model.recordingActionTitle).accessibilityLabel(model.recordingActionTitle)
                    }
                } else {
                    Button(action: action) {
                        HStack(spacing: 10) {
                            Image(systemName: "waveform").font(.system(size: 18, weight: .semibold))
                                .frame(width: 34, height: 34)
                                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(language.text("새 녹음", "New recording")).font(.system(size: 14, weight: .semibold))
                                Text(audioSourceLabel(model.source, language: language)).font(.system(size: 12)).foregroundStyle(.secondary)
                                if let provider = model.automaticSummaryProvider {
                                    Text(language.text("\(provider) 자동 요약", "\(provider) auto-summary"))
                                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(model.stoppingRecording)
                }
            }
            .padding(12)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.58), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

struct TranscriptParagraphView: View {
    @Environment(\.interfaceLanguage) private var language
    let paragraph: TranscriptParagraph
    let query: String
    let speakerName: String?
    let showsTimeline: Bool
    let isPlaying: Bool
    let canPlay: Bool
    let canEdit: Bool
    let seek: (Double) -> Void
    let play: () -> Void
    let edit: () -> Void
    let rename: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                if speakerName != nil || showsTimeline || paragraph.isProvisional || paragraph.segments.contains(where: { $0.origin == .edited }) {
                    HStack(spacing: 10) {
                        if let name = speakerName {
                            Button(action: rename) { Text(name).font(SiftTypography.secondary.weight(.semibold)) }
                                .buttonStyle(.plain).disabled(!canEdit || paragraph.representative.speakerID == nil)
                                .help(language.text("화자 이름 바꾸기", "Rename speaker"))
                        }
                        if showsTimeline {
                            Button(durationLabel(paragraph.start), action: play)
                                .buttonStyle(.plain).disabled(!canPlay)
                                .font(SiftTypography.secondary.monospacedDigit()).foregroundStyle(.secondary)
                                .accessibilityLabel(language.text("\(durationLabel(paragraph.start))부터 재생", "Play from \(durationLabel(paragraph.start))"))
                        }
                        if paragraph.segments.contains(where: { $0.origin == .edited }) {
                            Text(language.text("수정됨", "Edited")).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        if paragraph.isProvisional {
                            Text(language.text("인식 중", "Listening")).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                }
                TranscriptInteractiveText(paragraph: paragraph, query: query, canSeek: canPlay, seek: seek)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Menu {
                Button(language.text("구간별 전사 수정…", "Edit transcript passages…"), systemImage: "pencil", action: edit).disabled(!canEdit)
                if paragraph.representative.speakerID != nil {
                    Button(language.text("화자 이름 바꾸기…", "Rename speaker…"), systemImage: "person", action: rename).disabled(!canEdit)
                }
                Button(language.text("여기부터 재생", "Play from here"), systemImage: "play", action: play).disabled(!canPlay)
            } label: { Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).frame(width: 28, height: 24) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary)
                .accessibilityLabel(language.text("\(durationLabel(paragraph.start)) 문단 작업", "Paragraph actions at \(durationLabel(paragraph.start))"))
        }
        .overlay(alignment: .leading) {
            if isPlaying { Capsule().fill(.primary.opacity(0.6)).frame(width: 2).offset(x: -12).accessibilityHidden(true) }
        }
        .accessibilityValue(isPlaying ? language.text("현재 재생 중", "Now playing") : "")
    }

}
