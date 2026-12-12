import AppKit
import SiftCore
import SwiftUI

struct AboutSiftView: View {
    @Environment(\.interfaceLanguage) private var language
    @State private var showingLicenses = false

    private var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return language.text("버전 \(version) (빌드 \(build))", "Version \(version) (build \(build))")
    }

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 5) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().scaledToFit().frame(width: 98, height: 98)
                    .accessibilityHidden(true)
                Text("Sift").font(.system(size: 28, weight: .bold))
                Text(version).font(.system(size: 14)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            VStack(spacing: 13) {
                LabeledContent(language.text("개발자", "Developer")) {
                    Link("underconnor", destination: URL(string: "https://github.com/underconnor")!)
                }
                Divider()
                LabeledContent(language.text("라이선스", "License")) {
                    Button { showingLicenses = true } label: {
                        HStack(spacing: 5) {
                            Text("MIT")
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        }
                    }.buttonStyle(.plain).accessibilityLabel(language.text("MIT 및 오픈 소스 라이선스", "MIT and open source licenses"))
                }
            }.font(.system(size: 14, weight: .medium)).padding(16)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
            Link(destination: URL(string: "https://github.com/underconnor/Sift")!) {
                Label(language.text("GitHub에서 보기", "View on GitHub"), systemImage: "arrow.up.right.square")
            }.font(.system(size: 13, weight: .medium))
            Text("© 2026 Sift contributors").font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 34).padding(.vertical, 30).frame(width: 396).tint(.primary)
        .sheet(isPresented: $showingLicenses) { licenseSheet }
    }

    private var licenseSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(language.text("라이선스", "Licenses")).font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(notices, id: \.self) { url in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(url.lastPathComponent).font(.headline)
                            Text(verbatim: (try? String(contentsOf: url, encoding: .utf8)) ?? language.text("파일을 읽을 수 없습니다.", "File unavailable."))
                                .font(.system(size: 13)).textSelection(.enabled)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button(language.text("완료", "Done")) { showingLicenses = false }.keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 540, height: 480)
    }

    private var notices: [URL] {
        guard let root = Bundle.main.resourceURL else { return [] }
        let directory = root.appendingPathComponent("ThirdParty")
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return [root.appendingPathComponent("Sift-LICENSE")] + items.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
