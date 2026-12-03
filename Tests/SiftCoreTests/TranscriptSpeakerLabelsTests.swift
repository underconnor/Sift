import XCTest
@testable import SiftCore

extension MCPRequestHandlerTests {
    func testRenameScopesAnOverlayToTheSelectedRevisionAndItsCorrectedRows() throws {
        let sharedID = "part-1:A"
        func row(_ start: Double, _ text: String, speaker: String = "part-1:A") -> TranscriptSegment {
            TranscriptSegment(start: start, end: start + 1, speakerID: speaker, speakerName: "구간 1 · 화자 \(speaker.suffix(1))", text: text)
        }
        var document = RecordingDocument(title: "Synthetic")
        let original = row(0, "First run")
        document.applyFinalTranscript([original])
        let oldRevision = try XCTUnwrap(document.activeFinalRevisionID)
        try document.editSegment(id: original.id, text: "Historical correction")
        let historicalRow = try XCTUnwrap(document.displaySegments.first)
        let current = row(5, "Second run")
        document.applyFinalTranscript([current, row(7, "Same speaker"), row(9, "Other speaker", speaker: "part-1:B")])
        let newRevision = try XCTUnwrap(document.activeFinalRevisionID)
        try document.editSegment(id: current.id, text: "Current correction")
        let correctedRow = try XCTUnwrap(document.displaySegments.first)
        XCTAssertEqual(correctedRow.parentSegmentID, current.id)
        let rawHistory = document.segments
        let fingerprint = document.transcriptFingerprintInput
        XCTAssertFalse(document.renameSpeaker(in: historicalRow, to: "Wrong"))
        XCTAssertTrue(document.renameSpeaker(in: correctedRow, to: "  Mina  "))
        XCTAssertEqual(document.displaySegments.filter { $0.speakerID == sharedID }.map(\.speakerName), ["Mina", "Mina"])
        XCTAssertEqual(document.displaySegments.first?.speakerNameIsUserEdited, true)
        XCTAssertEqual(document.displaySegments.last?.speakerName, "구간 1 · 화자 B")
        XCTAssertNotEqual(document.transcriptFingerprintInput, fingerprint)
        XCTAssertEqual(document.segments, rawHistory)
        try store.save(document)
        var reopened = try store.load(id: document.id)
        XCTAssertEqual(reopened.exportTranscript(language: .en), document.exportTranscript(language: .en))
        XCTAssertTrue(reopened.selectFinalRevision(oldRevision))
        XCTAssertTrue(reopened.exportTranscript(language: .en).contains("Speaker 1: Historical correction"))
        XCTAssertFalse(reopened.renameSpeaker(in: correctedRow, to: "Wrong"))
        XCTAssertTrue(reopened.renameSpeaker(in: historicalRow, to: "Jo"))
        XCTAssertTrue(reopened.selectFinalRevision(newRevision))
        XCTAssertEqual(reopened.displaySegments.first?.speakerName, "Mina")
        XCTAssertTrue(reopened.renameSpeaker(in: correctedRow, to: "  "))
        XCTAssertTrue(reopened.exportTranscript(language: .en).contains("Speaker 1: Current correction"))
        XCTAssertNil(reopened.displaySegments.first?.speakerNameIsUserEdited)
        XCTAssertEqual(reopened.transcriptFingerprintInput, fingerprint)
        XCTAssertEqual(reopened.segments, rawHistory)
        XCTAssertTrue(reopened.selectFinalRevision(oldRevision))
        XCTAssertEqual(reopened.displaySegments.first?.speakerName, "Jo")
    }

    func testExplicitDefaultLookingRenameSurvivesEditsExportAndMCP() throws {
        let first = TranscriptSegment(start: 0, end: 1, speakerID: "local-fixture-2", speakerName: "화자 2", text: "First")
        let second = TranscriptSegment(start: 1, end: 2, speakerID: "local-fixture-1", speakerName: "Speaker 1", text: "Second")
        let oldJSON = try JSONEncoder().encode(second)
        XCTAssertFalse(String(decoding: oldJSON, as: UTF8.self).contains("speakerNameIsUserEdited"))
        let legacy = try JSONDecoder().decode(TranscriptSegment.self, from: oldJSON)
        XCTAssertNil(legacy.speakerNameIsUserEdited)
        var document = RecordingDocument(title: "Synthetic", segments: [first, legacy])
        try document.editSegment(id: second.id, text: "Edited")
        let originalFingerprint = document.transcriptFingerprintInput
        XCTAssertTrue(document.exportTranscript(language: .en).contains("Speaker 2: Edited"))
        document.segments[1].speakerNameIsUserEdited = true
        try store.save(document)
        let reopened = try store.load(id: document.id)
        XCTAssertEqual(reopened.displaySegments.last?.speakerNameIsUserEdited, true)
        XCTAssertTrue(reopened.exportTranscript(language: .en).contains("Speaker 1: Edited"))
        XCTAssertTrue(reopened.exportTranscript(language: .ko).contains("Speaker 1: Edited"))
        XCTAssertNotEqual(reopened.transcriptFingerprintInput, originalFingerprint)
        let display = try tool("get_transcript", ["recording_id": document.id.uuidString])
        let edited = try XCTUnwrap((display["segments"] as? [Object])?.last)
        XCTAssertEqual(edited["displaySpeaker"] as? String, "Speaker 1")
        XCTAssertEqual(edited["speakerNameIsUserEdited"] as? Bool, true)
        let history = try tool("get_transcript", ["recording_id": document.id.uuidString, "view": "all"])
        let raw = try XCTUnwrap(history["segments"] as? [Object])
        XCTAssertEqual(raw[1]["speakerNameIsUserEdited"] as? Bool, true)
        XCTAssertNil(raw[2]["speakerNameIsUserEdited"])

        var manual = second
        manual.id = UUID()
        manual.start = second.end
        manual.end = second.end + 1
        manual.speakerNameIsUserEdited = true
        XCTAssertEqual(TranscriptParagraph.group([second, manual]).count, 2)
        manual.speakerName = "Mina"
        var unmarked = manual
        unmarked.speakerNameIsUserEdited = nil
        XCTAssertEqual(RecordingDocument(title: "", segments: [manual]).transcriptFingerprintInput,
                       RecordingDocument(title: "", segments: [unmarked]).transcriptFingerprintInput)
    }

    func testDisplaySpeakerNamesMatchExportWithoutChangingMCPHistoryOrStoredNames() throws {
        var preferences = SiftPreferences()
        preferences.mcpEnabled = true
        preferences.interfaceLanguage = .en
        try SiftPreferencesRepository(rootURL: store.rootURL).save(preferences)
        let input = [
            TranscriptSegment(start: 0, end: 1, speakerID: "part-1:0", speakerName: "구간 1 · 화자 0", text: "First"),
            TranscriptSegment(start: 1, end: 2, speakerID: "part-1:A", speakerName: "Part 1 · Speaker A", text: "Second"),
            TranscriptSegment(start: 2, end: 3, speakerID: "part-2:0", speakerName: "Mina", text: "Third"),
            TranscriptSegment(start: 3, end: 4, speakerID: "part-1:0", text: "Fourth")
        ]
        let document = RecordingDocument(title: "Synthetic", segments: input)
        try store.save(document)
        let resource = try result("resources/read", ["uri": "sift://recordings/\(document.id)/transcript"])
        let rendered = try XCTUnwrap((resource["contents"] as? [Object])?.first?["text"] as? String)
        XCTAssertEqual(rendered, document.exportTranscript(language: .en))
        XCTAssertEqual(rendered, "[00:00:00] Speaker 1: First\n[00:00:01] Speaker 2: Second\n[00:00:02] Mina: Third\n[00:00:03] Speaker 1: Fourth")
        XCTAssertEqual(document.transcriptFingerprintInput, "[00:00:00] 구간 1 · 화자 0: First\n[00:00:01] Part 1 · Speaker A: Second\n[00:00:02] Mina: Third\n[00:00:03] part-1:0: Fourth")
        let query: Object = ["recording_id": document.id.uuidString, "cursor": "1", "limit": 1]
        let display = try tool("get_transcript", query)
        let row = try XCTUnwrap((display["segments"] as? [Object])?.first)
        XCTAssertEqual(row["displaySpeaker"] as? String, "Speaker 2")
        XCTAssertEqual(row["speakerName"] as? String, "Part 1 · Speaker A")
        let history = try tool("get_transcript", ["recording_id": document.id.uuidString, "view": "all"])
        let raw = try XCTUnwrap((history["segments"] as? [Object])?.first)
        XCTAssertNil(raw["displaySpeaker"])
        XCTAssertEqual(raw["speakerID"] as? String, "part-1:0")
        XCTAssertEqual(raw["speakerName"] as? String, "구간 1 · 화자 0")
        XCTAssertEqual(try store.load(id: document.id).segments, input)
    }
}
