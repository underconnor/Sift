import SwiftUI
import SiftCore

enum SettingsMCPClient: String, CaseIterable {
    case codex = "Codex", claude = "Claude Code", json = "JSON"

    func configuration(command: URL, library: URL) -> String {
        let executable = command.path(percentEncoded: false)
        let arguments = ["--library", library.path(percentEncoded: false)]
        if self == .json {
            let entry: [String: Any] = ["command": executable, "args": arguments]
            let config = ["mcpServers": ["sift": entry]]
            guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
        let prefix = self == .codex ? "codex mcp add sift -- " : "claude mcp add --transport stdio --scope user sift -- "
        let invocation = ([executable] + arguments).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return prefix + invocation.joined(separator: " ")
    }
}

struct SettingsMCP: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @State private var client: SettingsMCPClient = .codex
    @State private var copied = false

    var body: some View {
        SettingsSection(title: language.text("라이브러리 접근", "Library access")) {
            SettingsSwitch(title: language.text("MCP 접근 허용", "Allow MCP access"),
                           detail: language.text("연결한 앱이 이 라이브러리의 제목, 전사, 요약과 메모를 읽을 수 있습니다.",
                                                 "Connected apps can read recording titles, transcripts, summaries and notes in this library."),
                           isOn: $model.preferences.mcpEnabled)
            SettingsSwitch(title: language.text("원본 오디오 접근 허용", "Allow access to original audio"),
                           detail: language.text("연결한 앱에 오디오 파일의 경로와 내용을 제공합니다.",
                                                 "Let connected apps request audio file paths and contents."),
                           isOn: $model.preferences.mcpAllowAudio)
                .disabled(!model.preferences.mcpEnabled)
        }
        Divider()
        SettingsSection(title: language.text("클라이언트 연결", "Connect a client"),
                        detail: language.text("Codex와 Claude Code는 터미널에서 명령을 실행하세요. Claude Desktop은 JSON 설정을 사용합니다.",
                                              "Run the command in Terminal for Codex or Claude Code. Use JSON for Claude Desktop.")) {
            HStack(spacing: 14) {
                ForEach(SettingsMCPClient.allCases, id: \.self) { item in
                    SettingsTab(title: item.rawValue, selected: item == client) { client = item; copied = false }
                }
            }
            if let root = model.store?.rootURL, let helper = helperURL {
                let value = client.configuration(command: helper, library: root)
                Text(value).font(.system(size: 13, design: .monospaced))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                HStack(spacing: 14) {
                    Button {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(value, forType: .string)
                    } label: {
                        Label(copied ? language.text("복사됨", "Copied") : language.text("복사", "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    Link(language.text("연결 안내", "Connection guide"), destination: URL(string: "https://github.com/underconnor/Sift/blob/main/docs/mcp.md")!)
                }
            } else {
                Text(language.text("설치한 Sift 앱에서 열면 이 라이브러리의 연결 설정을 복사할 수 있습니다.",
                                   "Open the installed Sift app to copy connection settings for this library."))
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
            }
            Text(language.text("최초 설정 후 또는 Sift 업데이트 후 클라이언트를 다시 연결하세요. MCP로는 녹음과 문서를 읽을 수만 있습니다.",
                               "Reconnect your client after setup or a Sift update. MCP opens recordings and documents read-only."))
                .font(SiftTypography.secondary).foregroundStyle(.secondary)
        }
    }

    private var helperURL: URL? {
        let bundle = Bundle.main
        let packaged = bundle.bundleURL.appendingPathComponent("Contents/Helpers/sift-mcp")
        let sibling = bundle.executableURL?.deletingLastPathComponent().appendingPathComponent("sift-mcp")
        return [packaged, sibling].compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

struct SettingsTab: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(SiftTypography.sidebar.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .padding(.vertical, 7)
                .overlay(alignment: .bottom) {
                    if selected { Capsule().frame(height: 2) }
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SettingsSearchIndex: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.interfaceLanguage) private var language
    @State private var confirmingRemoval = false

    var body: some View {
        let statusUnavailable = model.searchIndexStatistics == nil && model.searchIndexMessage != nil
        SettingsSection(title: language.text("라이브러리 검색", "Library search"),
                        detail: language.text("⌘K로 녹음을 찾습니다. Sift가 이 Mac에 검색 색인을 자동으로 만들고 녹음과 문서의 변경 사항을 반영합니다.",
                                              "Press ⌘K to find recordings. Sift automatically creates a search index on this Mac and updates it as your library changes.")) {
            if let progress = model.searchIndexProgress {
                if progress > 0 {
                    let value = ModelDownloadProgress(progress)
                    SettingsValue(title: language.text("인덱스 갱신 중", "Updating index"), value: value.percentage)
                    ProgressView(value: value.fraction)
                        .accessibilityLabel(language.text("인덱스 갱신", "Updating index")).accessibilityValue(value.percentage)
                } else {
                    ProgressView(language.text("인덱스 갱신 중", "Updating index")).controlSize(.small)
                }
            } else if let stats = model.searchIndexStatistics {
                SettingsValue(title: language.text("상태", "Status"),
                              value: stats.isReady ? language.text("사용 가능", "Ready") : language.text("생성 전", "Not built"))
                if stats.isReady {
                    SettingsValue(title: language.text("색인한 녹음", "Indexed recordings"), value: String(stats.docCount))
                    SettingsValue(title: language.text("사용 공간", "Disk usage"),
                                  value: stats.byteCount.formatted(.byteCount(style: .file).locale(language.locale)))
                    if let date = stats.builtAt {
                        SettingsValue(title: language.text("마지막 생성", "Last built"), value: date.formatted(.dateTime.year().month().day().hour().minute().locale(language.locale)))
                    }
                }
            } else if statusUnavailable {
                SettingsValue(title: language.text("상태", "Status"),
                              value: language.text("인덱스를 읽을 수 없음", "Index unavailable"))
                Text(language.text("기존 인덱스를 삭제한 다음 라이브러리에서 다시 만들 수 있습니다.",
                                   "Remove the existing index, then build it again from your library."))
                    .font(SiftTypography.secondary).foregroundStyle(.secondary)
            }
            if let message = model.searchIndexMessage {
                Text(message).font(SiftTypography.secondary).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack(spacing: 10) {
                Button(model.searchIndexStatistics?.isReady == true ? language.text("인덱스 다시 만들기", "Rebuild index") : language.text("인덱스 만들기", "Build index")) {
                    model.rebuildSearchIndex()
                }
                if model.searchIndexStatistics?.isReady == true || statusUnavailable {
                    Button(language.text("인덱스 삭제…", "Remove index…")) { confirmingRemoval = true }
                }
            }
            .disabled(model.searchIndexProgress != nil || model.store == nil)
            .padding(.top, 4)
        }
        .alert(language.text("검색 인덱스를 삭제할까요?", "Remove the search index?"), isPresented: $confirmingRemoval) {
            Button(language.text("취소", "Cancel"), role: .cancel) {}
            Button(language.text("인덱스 삭제", "Remove index"), role: .destructive) { model.clearSearchIndex() }
        } message: {
            Text(language.text("검색용 사본을 삭제합니다. 녹음은 계속 검색할 수 있으며 다음 실행 때 색인을 자동으로 다시 만듭니다.",
                               "Sift removes the search copy. You can still search recordings. Sift recreates the index at the next launch."))
        }
    }
}
