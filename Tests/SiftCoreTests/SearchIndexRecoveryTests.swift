import Foundation
import XCTest
@testable import SiftCore

final class SearchIndexRecoveryTests: StoreFixture {
    func testUnreadableIndexCanBeClearedAndRebuiltFromOriginals() async throws {
        let asset = AudioAsset(relativePath: "original.caf", source: .microphone)
        let document = RecordingDocument(title: "Fixture", audioFiles: [asset],
                                         segments: [.init(start: 0, end: 1, text: "original passage")],
                                         summary: "saved summary", notes: "saved notes")
        try store.save(document)
        let audioURL = try store.audioURL(recordingID: document.id, asset: asset)
        let audio = Data([1, 2, 3])
        try audio.write(to: audioURL)
        let index = LibrarySearchIndex(rootURL: store.rootURL)
        try await index.rebuild(documents: [document])

        let database = store.rootURL.appendingPathComponent("SearchIndex/library.sqlite3")
        for corruptHeader in [true, false] {
            if corruptHeader {
                try Data("unreadable index fixture".utf8).write(to: database)
            } else {
                let modified = try SearchIndexDirectory.use(rootURL: store.rootURL, create: false, writing: true) { directory in
                    let db = try XCTUnwrap(directory.connect())
                    try db.execute("PRAGMA user_version=99")
                    return true
                }
                XCTAssertEqual(modified, true)
            }
            do {
                _ = try await index.statistics()
                XCTFail("Expected unreadable index statistics")
            } catch is SearchIndexError {}

            try await index.clear()
            let cleared = try await index.statistics()
            XCTAssertFalse(cleared.isReady)
            XCTAssertEqual(try store.load(id: document.id), document)
            XCTAssertEqual(try Data(contentsOf: audioURL), audio)
            try await index.rebuild(documents: store.list())
            let hits = try await index.search("passage")
            XCTAssertEqual(hits.map(\.id), [document.id])
        }
    }
}
