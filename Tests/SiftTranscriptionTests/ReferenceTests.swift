import Foundation
import AppKit
import PDFKit
import XCTest
@testable import SiftTranscription

final class ReferenceTests: XCTestCase {
    func testInvalidFileURLIsRejectedBeforeChoosingAParser() throws {
        let invalid = try XCTUnwrap(URL(string: "file:///invalid%00.unsupported"))
        XCTAssertThrowsError(try ReferenceExtractor.extract(url: invalid)) { error in
            guard case ReferenceError.unreadable = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testPlainTextAndMarkdownPreserveKoreanAndRejectOversize() throws {
        let dir = try directory()
        for ext in ["txt", "md"] {
            let file = dir.appendingPathComponent("reference." + ext)
            try "# 용어\n\nSift glossary".write(to: file, atomically: true, encoding: .utf8)
            XCTAssertEqual(try ReferenceExtractor.extract(url: file), "# 용어\n\nSift glossary")
            try Data(repeating: 65, count: 2_000_000).write(to: file)
            XCTAssertThrowsError(try ReferenceExtractor.extract(url: file))
        }
    }

    func testPDFExtractsTextFromGeneratedPage() throws {
        let dir = try directory()
        let file = dir.appendingPathComponent("terms.pdf")
        var box = CGRect(x: 0, y: 0, width: 360, height: 240)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Sift glossary", attributes: [
            .font: NSFont.systemFont(ofSize: 16)
        ]))
        context.textPosition = CGPoint(x: 30, y: 60)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        XCTAssertTrue(try ReferenceExtractor.extract(url: file).contains("Sift glossary"))
    }

    private func deck(_ slides: [String: String]) throws -> URL {
        let dir = try directory()
        for (name, text) in slides {
            let file = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        let zip = Process()
        let file = dir.appendingPathComponent("source.pptx")
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", file.path] + slides.keys.sorted()
        zip.currentDirectoryURL = dir
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0)
        return file
    }

    private func slide(_ text: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><p:cSld><a:p><a:r><a:t>\(text)</a:t></a:r></a:p></p:cSld></p:sld>
        """
    }

    func testPPTXReadsOnlySlidesInNumericOrderAndDecodesTextRuns() throws {
        let file = try deck(["ppt/slides/slide10.xml":slide("마지막"), "ppt/slides/slide2.xml": slide("A &amp; B"),
                             "ppt/notesSlides/notesSlide1.xml":slide("private notes")])
        let result = try ReferenceExtractor.extract(url: file)
        XCTAssertEqual(result.split(separator: "\n").map(String.init), ["A & B", "마지막"])
    }

    func testMalformedDeckAndOversizedSlideFail() throws {
        let unsupportedEncoding = slide("term").replacingOccurrences(of: "UTF-8", with: "ISO-8859-1")
        for source in ["<p:broken", "<!DOCTYPE slide><slide/>", unsupportedEncoding, slide(String(repeating: "x", count: 1_100_000))] {
            let file = try deck(["ppt/slides/slide1.xml": source])
            XCTAssertThrowsError(try ReferenceExtractor.extract(url: file))
        }
    }

    func testCorruptArchiveMetadataIsRejected() throws {
        let file = try deck(["ppt/slides/slide1.xml": slide("plain words")])
        let bytes = try Data(contentsOf: file)
        let central = try XCTUnwrap(bytes.range(of: Data([0x50, 0x4B, 0x01, 0x02]))).lowerBound
        var corrupted = bytes
        corrupted[central + 16] ^= 1 // Contradict the original slide's CRC.
        try corrupted.write(to: file)
        XCTAssertThrowsError(try ReferenceExtractor.extract(url: file))
        try bytes.dropLast(30).write(to: file)
        XCTAssertThrowsError(try ReferenceExtractor.extract(url: file))
    }

    func testSymlinkToPrivateReferenceIsRejected() throws {
        let dir = try directory()
        let file = dir.appendingPathComponent("original.md")
        try "text".write(to: file, atomically: true, encoding: .utf8)
        let link = dir.appendingPathComponent("alias.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try ReferenceExtractor.extract(url: link))
    }
}
