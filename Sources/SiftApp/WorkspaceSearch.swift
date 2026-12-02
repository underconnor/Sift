import Foundation
import SiftCore

struct LibrarySearchItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let snippet: String
    let field: String
    let time: Double?
}

@MainActor
extension WorkspaceModel {
    func refreshSearchIndexOnLaunch() {
        guard let searchIndex else { return }
        let token = searchIndexOperationID
        Task {
            do {
                let statistics = try await searchIndex.statistics()
                guard token == searchIndexOperationID else { return }
                searchIndexStatistics = statistics
                if statistics.isReady {
                    let snapshot = documents
                    try await searchIndex.synchronize(documents: snapshot)
                    guard token == searchIndexOperationID else { return }
                    let original = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.id, $0) })
                    searchIndexDirtyIDs.formUnion(documents.filter { original[$0.id] != $0 }.map(\.id))
                    searchIndexDeletedIDs.formUnion(Set(snapshot.map(\.id)).subtracting(documents.map(\.id)))
                    drainSearchIndexChanges()
                    searchContentRevision &+= 1
                }
            } catch { searchIndexMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage) }
        }
    }

    func rebuildSearchIndex() {
        guard let searchIndex, searchIndexOperation == nil else { return }
        let token = UUID()
        searchIndexOperationID = token
        searchIndexProgress = 0
        searchIndexMessage = nil
        let snapshot = documents
        searchIndexOperation = Task {
            do {
                try await searchIndex.rebuild(documents: snapshot) { [weak self] completed, total in
                    Task { @MainActor in
                        guard self?.searchIndexOperationID == token else { return }
                        self?.searchIndexProgress = total > 0 ? Double(completed) / Double(total) : 1
                    }
                }
                // A recording or edit can finish while the snapshot is being indexed.
                let currentIDs = Set(documents.map(\.id))
                let original = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.id, $0) })
                searchIndexDirtyIDs.formUnion(documents.filter { original[$0.id] != $0 }.map(\.id))
                searchIndexDeletedIDs.formUnion(Set(snapshot.map(\.id)).subtracting(currentIDs))
                drainSearchIndexChanges()
                searchIndexStatistics = try await searchIndex.statistics()
                searchContentRevision &+= 1
                if searchIndexOperationID == token {
                    searchIndexMessage = preferences.interfaceLanguage.text("검색 색인을 최신 상태로 만들었습니다.", "Search index is up to date.")
                }
            } catch {
                if searchIndexOperationID == token {
                    searchIndexMessage = Task.isCancelled
                        ? preferences.interfaceLanguage.text("색인 생성을 취소했습니다. 기존 색인은 유지됩니다.", "Indexing cancelled. The previous index is preserved.")
                        : error.localizedDescription
                }
            }
            guard searchIndexOperationID == token else { return }
            searchIndexOperationID = UUID()
            searchIndexProgress = nil
            searchIndexOperation = nil
        }
    }

    func cancelSearchIndex() { searchIndexOperation?.cancel() }

    func clearSearchIndex() {
        guard let searchIndex else { return }
        let previous = searchIndexOperation
        previous?.cancel()
        let token = UUID()
        searchIndexOperationID = token
        searchIndexProgress = 0
        searchIndexOperation = Task {
            await previous?.value
            do {
                try await searchIndex.clear()
                let statistics = try await searchIndex.statistics()
                guard token == searchIndexOperationID else { return }
                searchIndexStatistics = statistics
                searchContentRevision &+= 1
                searchIndexMessage = preferences.interfaceLanguage.text("색인을 삭제했습니다. 녹음과 문서는 그대로 보관됩니다.", "Index removed. Recordings and documents are unchanged.")
            } catch { searchIndexMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage) }
            guard searchIndexOperationID == token else { return }
            searchIndexOperationID = UUID()
            searchIndexProgress = nil
            searchIndexOperation = nil
        }
    }

    func scheduleSearchIndexUpdate(id: UUID) {
        searchIndexDeletedIDs.remove(id)
        searchIndexDirtyIDs.insert(id)
        searchContentRevision &+= 1
        drainSearchIndexChanges()
    }

    func scheduleSearchIndexDeletion(id: UUID) {
        searchIndexDirtyIDs.remove(id)
        searchIndexDeletedIDs.insert(id)
        searchContentRevision &+= 1
        drainSearchIndexChanges()
    }

    private func drainSearchIndexChanges() {
        guard let searchIndex, searchIndexUpdateTask == nil else { return }
        searchIndexUpdateTask = Task {
            var completed = false
            defer {
                searchIndexUpdateTask = nil
                if completed && (searchIndexDirtyIDs.contains(where: { $0 != recordingID }) || !searchIndexDeletedIDs.isEmpty) { drainSearchIndexChanges() }
            }
            do {
                try await Task.sleep(for: .milliseconds(250))
                while searchIndexDirtyIDs.contains(where: { $0 != recordingID }) || !searchIndexDeletedIDs.isEmpty {
                    for id in Array(searchIndexDeletedIDs) {
                        try await searchIndex.remove(id: id)
                        searchIndexDeletedIDs.remove(id)
                    }
                    for id in Array(searchIndexDirtyIDs) where id != recordingID {
                        guard let document = documents.first(where: { $0.id == id }) else {
                            searchIndexDirtyIDs.remove(id)
                            continue
                        }
                        try await searchIndex.upsert(document)
                        if documents.first(where: { $0.id == id }) == document { searchIndexDirtyIDs.remove(id) }
                    }
                }
                let token = searchIndexOperationID
                let statistics = try await searchIndex.statistics()
                if token == searchIndexOperationID { searchIndexStatistics = statistics }
                completed = true
            } catch { searchIndexMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage) }
        }
    }

    func findRecordings(_ rawQuery: String) async -> [LibrarySearchItem] {
        let query = String(rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4096))
        if query.isEmpty {
            return documents.sorted { $0.updatedAt > $1.updatedAt }.prefix(20).map {
                LibrarySearchItem(id: $0.id, title: $0.title, snippet: "", field: "title", time: nil)
            }
        }
        if let searchIndex, searchIndexStatistics?.isReady == true {
            do {
                let revision = searchContentRevision
                let indexed = try await searchIndex.search(query, limit: 40)
                if revision != searchContentRevision { return await currentMatches(query) }
                var fresh = searchIndexDirtyIDs
                if let recordingID { fresh.insert(recordingID) }
                let ids = Set(documents.map(\.id))
                let hits = indexed.filter { ids.contains($0.recordingID) && !fresh.contains($0.recordingID) }.map {
                    LibrarySearchItem(id: $0.recordingID, title: $0.title, snippet: $0.snippet, field: $0.matchField, time: $0.time)
                }
                let current = await currentMatches(query, restrictedTo: fresh)
                return Array((current + hits).prefix(40))
            } catch { searchIndexMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage) }
        }
        return await currentMatches(query)
    }

    private func currentMatches(_ query: String, restrictedTo ids: Set<UUID>? = nil) async -> [LibrarySearchItem] {
        let snapshot = documents
        let task = Task.detached(priority: .userInitiated) {
            Self.scanDocuments(snapshot, query: query, restrictedTo: ids)
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private nonisolated static func scanDocuments(_ documents: [RecordingDocument], query: String,
                                                  restrictedTo ids: Set<UUID>?) -> [LibrarySearchItem] {
        let matches = LibrarySearchIndex.matcher(for: query)
        var result: [LibrarySearchItem] = []
        for document in documents.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            if Task.isCancelled || result.count >= 40 { break }
            guard ids == nil || ids!.contains(document.id) else { continue }
            let fields: [(String, String, Double?)] = [("title", document.title, nil), ("notes", document.notes, nil), ("summary", document.summary, nil)]
                + document.tags.map { ("tags", $0, nil) } + (document.displaySegments + document.unmatchedEdits).map { ("transcript", $0.text, $0.start) }
            guard let field = fields.first(where: { matches($0.1) }) else { continue }
            var snippet = field.1
            if let range = snippet.localizedStandardRange(of: query) {
                let start = snippet.index(range.lowerBound, offsetBy: -60, limitedBy: snippet.startIndex) ?? snippet.startIndex
                snippet = (start == snippet.startIndex ? "" : "…") + String(snippet[start...].prefix(240))
            }
            result.append(LibrarySearchItem(id: document.id, title: document.title, snippet: String(snippet.prefix(240)), field: field.0, time: field.2))
        }
        return result
    }
}
