import SwiftUI
import SiftCore

struct SettingsSection<Content: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail).font(SiftTypography.secondary).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One focusable control per choice, with room for the explanation to wrap.
struct SettingsChoice: View {
    let title: String
    var detail: String? = nil
    var symbol: String? = nil
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 11) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .medium)).frame(width: 20)
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(SiftTypography.body.weight(selected ? .semibold : .regular))
                    if let detail {
                        Text(detail).font(SiftTypography.secondary).foregroundStyle(.secondary)
                    }
                }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .opacity(selected ? 1 : 0).accessibilityHidden(true)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(Color.primary.opacity(selected ? 0.075 : hovering ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable()
        .focused($focused).focusEffectDisabled()
        .overlay { if focused { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.5), lineWidth: 1.5) } }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SettingsSwitch: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(SiftTypography.body)
                if let detail {
                    Text(detail).font(SiftTypography.secondary).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.regular)
        .accessibilityLabel(title)
        .accessibilityHint(detail ?? "")
        .padding(.vertical, 4)
    }
}

struct SettingsValue: View {
    let title: String
    let value: String

    var body: some View {
        LabeledContent(title) {
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .font(SiftTypography.secondary)
        .accessibilityElement(children: .combine)
    }
}

struct ModelDownloadProgress {
    let fraction: Double
    var percentage: String { fraction.formatted(.percent.precision(.fractionLength(0))) }

    init(_ value: Double) { fraction = value.isNaN ? 0 : min(1, max(0, value)) }
}

struct DownloadModelRow: View {
    @Environment(\.interfaceLanguage) private var language
    let title: String
    let bytes: Int64?
    let installed: Bool
    let progress: Double?
    let download: () -> Void
    let cancel: (() -> Void)?

    var body: some View {
        let value = progress.map(ModelDownloadProgress.init)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "shippingbox").font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(SiftTypography.body.weight(.medium))
                    if let bytes {
                        Text(bytes.formatted(.byteCount(style: .file).locale(language.locale)))
                            .font(SiftTypography.secondary).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let value {
                    Text(value.percentage).font(SiftTypography.secondary.monospacedDigit())
                    if let cancel {
                        Button(language.text("취소", "Cancel"), action: cancel)
                            .accessibilityLabel(language.text("\(title) 다운로드 취소", "Cancel \(title) download"))
                    }
                } else if installed {
                    Label(language.text("설치됨", "Installed"), systemImage: "checkmark.circle")
                        .font(SiftTypography.secondary).foregroundStyle(.secondary)
                } else {
                    Button(language.text("다운로드", "Download"), action: download)
                        .accessibilityLabel(language.text("\(title) 다운로드", "Download \(title)"))
                }
            }
            if let value {
                ProgressView(value: value.fraction)
                    .accessibilityLabel(language.text("\(title) 다운로드", "Downloading \(title)")).accessibilityValue(value.percentage)
            }
        }
    }
}
