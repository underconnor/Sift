import Darwin
import Foundation
import PDFKit

enum ReferenceError: LocalizedError {
    case unsupported, unreadable, limit, invalid, empty, locked

    var errorDescription: String? {
        switch self {
        case .unsupported: return "PDF, PPTX, TXT, MD 파일을 선택해 주세요."
        case .unreadable: return "자료 파일을 열 수 없습니다."
        case .limit: return "자료가 안전하게 추출할 수 있는 크기 또는 페이지 한도를 초과했습니다."
        case .invalid: return "자료 형식이 잘못되었거나 지원하지 않는 인코딩입니다."
        case .empty: return "자료에서 읽을 수 있는 텍스트를 찾지 못했습니다."
        case .locked: return "암호로 잠긴 PDF의 텍스트를 읽을 수 없습니다."
        }
    }
}

public enum ReferenceExtractor {
    static let textByteLimit = 256_000

    public static func extract(url: URL) throws -> String {
        guard LocalInputFile.accepts(url) else { throw ReferenceError.unreadable }
        let format = url.pathExtension.lowercased()
        let result: String
        switch format {
        case "txt", "md":
            let data = try readRegularFile(url, limit: 512_000)
            let text: String?
            if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
                text = String(data: data, encoding: .utf16)
            } else {
                let bytes = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
                text = String(data: bytes, encoding: .utf8)
            }
            guard let text else { throw ReferenceError.invalid }
            result = text
        case "pdf":
            let data = try readRegularFile(url, limit: 24_000_000)
            guard let pdf = PDFDocument(data: data) else { throw ReferenceError.invalid }
            guard !pdf.isLocked else { throw ReferenceError.locked }
            guard pdf.pageCount <= 256 else { throw ReferenceError.limit }
            var text = ""
            for pageIndex in 0..<pdf.pageCount {
                try autoreleasepool {
                    guard let page = pdf.page(at: pageIndex) else { throw ReferenceError.invalid }
                    guard page.numberOfCharacters <= textByteLimit else { throw ReferenceError.limit }
                    if let pageText = page.string, !pageText.isEmpty { try append(pageText, to: &text) }
                }
            }
            result = text
        case "pptx":
            let data = try readRegularFile(url, limit: 32_000_000)
            result = try SlideArchive(data: data).text()
        default: throw ReferenceError.unsupported
        }
        guard result.utf8.count <= textByteLimit else { throw ReferenceError.limit }
        guard !result.utf8.contains(0) else { throw ReferenceError.invalid }
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ReferenceError.empty }
        return result
    }

    static func append(_ piece: String, to text: inout String) throws {
        let separator = text.isEmpty ? "" : "\n"
        guard text.utf8.count + separator.utf8.count + piece.utf8.count <= textByteLimit else { throw ReferenceError.limit }
        text += separator + piece
    }

    private static func readRegularFile(_ url: URL, limit: Int) throws -> Data {
        guard let file = LocalInputFile(url: url) else { throw ReferenceError.unreadable }
        defer { try? file.handle.close() }
        guard file.size <= limit else { throw ReferenceError.limit }
        var data = Data()
        while let bytes = try file.handle.read(upToCount: min(64_000, limit - data.count + 1)), !bytes.isEmpty {
            data.append(bytes)
            guard data.count <= limit else { throw ReferenceError.limit }
        }
        return data
    }
}
