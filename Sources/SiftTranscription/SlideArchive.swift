import Compression
import Foundation

/// Read conventional stored/deflated OOXML slide parts in memory. Entry names never
/// become file paths. The central directory bounds the work before any decompression.
struct SlideArchive {
    let data: Data

    private struct Slide {
        let number: Int
        let name: Data
        let offset: Int
        let compressed: Int
        let size: Int
        let method: Int
        let crc: UInt32
    }

    func text() throws -> String {
        let last = data.count - 22
        guard last >= 0 else { throw ReferenceError.invalid }
        let range = max(0, last - 65_535)...last
        guard let end = range.reversed().first(where: {
            u32($0) == 0x06054B50 && $0 + 22 + u16($0 + 20) == data.count
        }), u16(end + 4) == 0, u16(end + 6) == 0, u16(end + 8) == u16(end + 10)
        else { throw ReferenceError.invalid }
        let count = u16(end + 10)
        guard count <= 4_096 else { throw ReferenceError.limit }
        let directory = u32(end + 16)
        guard directory + u32(end + 12) == end else { throw ReferenceError.invalid }
        var cursor = directory
        var slides: [Slide] = []
        var numbers: Set<Int> = []
        var expandedSize = 0
        for _ in 0..<count {
            guard cursor + 46 <= end, u32(cursor) == 0x02014B50 else { throw ReferenceError.invalid }
            let nameLength = u16(cursor + 28)
            let nameStart = cursor + 46
            let next = nameStart + nameLength + u16(cursor + 30) + u16(cursor + 32)
            guard next <= end, nameLength > 0, nameLength <= 1024, u16(cursor + 34) == 0 else { throw ReferenceError.invalid }
            let nameData = data.subdata(in: nameStart..<nameStart + nameLength)
            guard let name = String(data: nameData, encoding: .utf8),
                  !name.contains("\\"), !name.contains("\0"), !name.hasPrefix("/"),
                  !name.split(separator: "/").contains("..") else { throw ReferenceError.invalid }
            if let number = slideNumber(name) {
                let mode = u32(cursor + 38) >> 16
                let method = u16(cursor + 10)
                guard numbers.insert(number).inserted, u16(cursor + 8) & 0x41 == 0,
                      mode & 0o170000 != 0o120000, method == 0 || method == 8 else { throw ReferenceError.invalid }
                let size = u32(cursor + 24)
                expandedSize += size
                guard size > 0, size <= 1_000_000, expandedSize <= 8_000_000, slides.count < 256 else { throw ReferenceError.limit }
                slides.append(Slide(number: number, name: nameData, offset: u32(cursor + 42),
                                    compressed: u32(cursor + 20), size: size, method: method, crc: UInt32(u32(cursor + 16))))
            }
            cursor = next
        }
        guard cursor == end, !slides.isEmpty else { throw ReferenceError.invalid }
        var result = ""
        for slide in slides.sorted(by: { $0.number < $1.number }) {
            let xml = try inflate(slide, before: directory)
            let text = try SlideText.parse(xml)
            if !text.isEmpty { try ReferenceExtractor.append(text, to: &result) }
        }
        return result
    }

    private func slideNumber(_ name: String) -> Int? {
        let prefix = "ppt/slides/slide"
        guard name.hasPrefix(prefix), name.hasSuffix(".xml") else { return nil }
        let digits = name.dropFirst(prefix.count).dropLast(4)
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(digits)
    }

    private func inflate(_ slide: Slide, before directory: Int) throws -> Data {
        let header = slide.offset
        guard header + 30 <= directory, u32(header) == 0x04034B50,
              u16(header + 6) & 0x41 == 0, u16(header + 8) == slide.method else { throw ReferenceError.invalid }
        let nameStart = header + 30
        let nameEnd = nameStart + u16(header + 26)
        let start = nameEnd + u16(header + 28)
        let end = start + slide.compressed
        guard end <= directory, slide.compressed > 0, data[nameStart..<nameEnd] == slide.name else { throw ReferenceError.invalid }
        let expanded: Data
        if slide.method == 0 {
            guard slide.size == slide.compressed else { throw ReferenceError.invalid }
            expanded = data.subdata(in: start..<end)
        } else {
            // One extra destination byte detects expansion beyond the declared size.
            var destination = Data(count: slide.size + 1)
            let decoded = destination.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                    compression_decode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, out.count,
                                              input.bindMemory(to: UInt8.self).baseAddress!.advanced(by: start),
                                              slide.compressed, nil, COMPRESSION_ZLIB)
                }
            }
            guard decoded == slide.size else { throw ReferenceError.invalid }
            destination.count = decoded
            expanded = destination
        }
        var crc = UInt32.max
        for byte in expanded { crc = (crc >> 8) ^ Self.crcTable[Int((crc ^ UInt32(byte)) & 255)] }
        guard ~crc == slide.crc else { throw ReferenceError.invalid }
        return expanded
    }

    private static let crcTable: [UInt32] = (0..<256).map { i in
        var value = UInt32(i)
        for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0xEDB88320) }
        return value
    }

    private func u16(_ index: Int) -> Int { Int(data[index]) | Int(data[index + 1]) << 8 }
    private func u32(_ index: Int) -> Int { u16(index) | u16(index + 2) << 16 }
}

private final class SlideText: NSObject, XMLParserDelegate {
    private var output = ""
    private var inText = false
    private var depth = 0
    private var exceededLimit = false

    static func parse(_ data: Data) throws -> String {
        guard !data.contains(0), let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw ReferenceError.invalid }
        // Interpret markup with the same encoding used for the declaration checks.
        let prefix = String(decoding: data.prefix(512), as: UTF8.self).drop(while: { $0 == "\u{FEFF}" })
        if prefix.hasPrefix("<?xml"), prefix.dropFirst(5).first?.isWhitespace == true {
            guard let end = prefix.range(of: "?>") else { throw ReferenceError.invalid }
            let declaration = prefix[..<end.lowerBound]
            if declaration.contains("encoding"),
               declaration.range(of: #"\bencoding\s*=\s*(['"])utf-8\1"#, options: [.regularExpression, .caseInsensitive]) == nil {
                throw ReferenceError.invalid
            }
        }
        let reader = SlideText()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        let success = parser.parse()
        guard !reader.exceededLimit else { throw ReferenceError.limit }
        guard success, parser.parserError == nil else { throw ReferenceError.invalid }
        return reader.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func drawing(_ uri: String?) -> Bool {
        uri == "http://schemas.openxmlformats.org/drawingml/2006/main" || uri == "http://purl.oclc.org/ooxml/drawingml/main"
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        depth += 1
        guard depth <= 128 else { exceededLimit = true; parser.abortParsing(); return }
        if drawing(namespaceURI), elementName == "t" { inText = true }
        if drawing(namespaceURI), elementName == "br" { append("\n", parser: parser) }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { append(string, parser: parser) }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if inText, let text = String(data: CDATABlock, encoding: .utf8) { append(text, parser: parser) }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        depth -= 1
        if drawing(namespaceURI), elementName == "t" { inText = false }
        if drawing(namespaceURI), elementName == "p" { append("\n", parser: parser) }
    }

    private func append(_ text: String, parser: XMLParser) {
        guard output.utf8.count + text.utf8.count <= ReferenceExtractor.textByteLimit else {
            exceededLimit = true
            parser.abortParsing()
            return
        }
        output += text
    }
}
