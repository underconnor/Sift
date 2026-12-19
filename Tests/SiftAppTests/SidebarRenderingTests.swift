import AppKit
import SwiftUI
import XCTest
import SiftCore
@testable import SiftApp

@MainActor
final class SidebarRenderingTests: XCTestCase {
    func testLongTitlesAtCompactAndExpandedSidebarWidths() throws {
        let parent = RecordingCategory(name: "실험 자료")
        let child = RecordingCategory(name: "연구 세미나", parentID: parent.id)
        let filed = RecordingDocument(title: "언어 이해 세미나 실험 결과와 다음 주 토론 주제 정리", categoryID: child.id)
        let loose = RecordingDocument(title: "Seminar discussion of the latest synthetic experiment results")
        let (model, _) = try workspace(for: filed, additional: [loose])
        model.categories = [parent, child]
        model.selection = nil
        let rows = model.sidebarRows(collapsed: [])
        XCTAssertEqual(rows.compactMap(\.folder).map(\.id), [parent.id, child.id])
        XCTAssertEqual(rows.first { $0.document?.id == loose.id }?.depth, 0)
        _ = NSApplication.shared

        for width in [215, 258, 330] {
            let bounds = NSRect(x: 0, y: 0, width: width, height: 320)
            let sidebar = LibrarySidebar(showTable: .constant(false), select: { _ in }, rename: { _ in }, delete: { _ in })
                .environmentObject(model).siftInterfaceLanguage(.ko)
                .frame(width: bounds.width, height: bounds.height)
                .background(Color.white).environment(\.colorScheme, .light)
            let host = NSHostingView(rootView: sidebar)
            let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: bounds))
            host.cacheDisplay(in: bounds, to: bitmap)
            if ProcessInfo.processInfo.environment["SIFT_SIDEBAR_SNAPSHOTS"] == "1" {
                let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                let directory = root.appendingPathComponent(".team/061-snapshots")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: directory.appendingPathComponent("sidebar-\(width).png"))
            }
            XCTAssertEqual(host.bounds.size, bounds.size)
            let image = try XCTUnwrap(bitmap.cgImage)
            let bands = try rowInkBounds(image, size: bounds.size)
            // Header, parent, child, nested title, and loose title; an extra section
            // heading for unfiled items would produce a sixth band.
            XCTAssertEqual(bands.count, 5, "At \(width) pt: \(bands)")
            guard bands.count == 5 else { continue }
            for title in bands.suffix(2) {
                XCTAssertGreaterThan(title.width, bounds.width * 0.48, "At \(width) pt")
                XCTAssertGreaterThan(title.height, 20, "Long titles should occupy two lines")
                XCTAssertLessThan(title.height, 42, "Long titles should stay within two lines")
            }
            XCTAssertGreaterThan(bands[3].minX, bands[4].minX, "Unfiled recording should sit at root")
        }
    }

    // Sample at one pixel per point to avoid depending on the display scale.
    // A row's internal line gap is smaller than the padding between rows.
    private func rowInkBounds(_ image: CGImage, size: CGSize) throws -> [CGRect] {
        let width = Int(size.width), height = Int(size.height)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var bands: [CGRect] = []
        for y in 0..<height {
            let offset = y * context.bytesPerRow
            let columns = 0..<width
            guard let first = columns.first(where: { pixels[offset + $0] < 160 }),
                  let last = columns.last(where: { pixels[offset + $0] < 160 }) else { continue }
            let span = CGRect(x: first, y: y, width: last - first + 1, height: 1)
            if let previous = bands.last, span.minY - previous.maxY < 9 {
                bands[bands.count - 1] = previous.union(span)
            } else {
                bands.append(span)
            }
        }
        return bands
    }
}
