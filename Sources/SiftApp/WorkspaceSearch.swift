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
        // An explicit clear lasts for this workspace session. A new workspace starts with nil statistics.
        guard searchIndexStatistics == nil else { return }
        maintainSearchIndex(forceRebuild: false)
    }

    func rebuildSearchIndex() { maintainSearchIndex(forceRebuild: true) }

    private func maintainSearchIndex(forceRebuild: Bool) {
        guard let searchIndex, searchIndexOperation == nil else { return }
        let token = UUID()
        let previousUpdates = searchIndexUpdateTask
        let snapshot = documents
        searchIndexOperationID = token
        searchIndexProgress = 0
        searchIndexMessage = nil
        searchIndexOperation = Task {
            await previousUpdates?.value
            do {
                try Task.checkCancellation()
                let existing = try await searchIndex.statistics()
                if existing.isReady && !forceRebuild {
                    try await searchIndex.synchronize(documents: snapshot)
                } else {
                    try await searchIndex.rebuild(documents: snapshot) { [weak self] completed, total in
                        guard completed == total || completed.isMultiple(of: max(1, total / 100)) else { return }
                        Task { @MainActor in
                            guard self?.searchIndexOperationID == token else { return }
                            self?.searchIndexProgress = total > 0 ? Double(completed) / Double(total) : 1
                        }
                    }
                }
                let statistics = try await searchIndex.statistics()
                guard token == searchIndexOperationID else { return }
                searchIndexStatistics = statistics
                if forceRebuild {
                    searchIndexMessage = preferences.interfaceLanguage.text("검색 색인을 다시 만들었습니다.", "Search index rebuilt.")
                }
            } catch {
                guard token == searchIndexOperationID else { return }
                if Task.isCancelled {
                    searchIndexMessage = preferences.interfaceLanguage.text("색인 갱신을 취소했습니다.", "Index update cancelled.")
                } else {
                    searchIndexStatistics = nil
                    searchIndexMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage)
                }
            }
            finishSearchIndexOperation(token)
        }
    }

    func cancelSearchIndex() { searchIndexOperation?.cancel() }

    func clearSearchIndex() {
        guard let searchIndex else { return }
        let previous = searchIndexOperation
        let previousUpdates = searchIndexUpdateTask
        previous?.cancel()
        let token = UUID()
        searchIndexOperationID = token
        searchIndexProgress = 0
        searchIndexMessage = nil
        searchIndexOperation = Task {
            await previous?.value
            await previousUpdates?.value
            guard token == searchIndexOperationID else { return }
            do {
                try await searchIndex.clear()
                let statistics = try await searchIndex.statistics()
                guard token == searchIndexOperationID else { return }
                searchIndexStatistics = statistics
                searchIndexDirtyIDs.removeAll()
                searchIndexDeletedIDs.removeAll()
                searchIndexMessage = preferences.interfaceLanguage.text("색인을 삭제했습니다. 다음 실행 때 다시 만듭니다.", "Index removed. Sift will recreate it at the next launch.")
            } catch {
                guard token == searchIndexOperationID else { return }
                searchIndexStatistics = nil
                searchIndexMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage)
            }
            finishSearchIndexOperation(token)
        }
    }

    private func finishSearchIndexOperation(_ token: UUID) {
        guard token == searchIndexOperationID else { return }
        searchIndexOperationID = UUID()
        searchIndexProgress = nil
        searchIndexOperation = nil
        searchContentRevision &+= 1
        drainSearchIndexChanges()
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

    private var hasPendingSearchIndexWrites: Bool {
        searchIndexDirtyIDs.contains(where: { $0 != recordingID }) || !searchIndexDeletedIDs.isEmpty
    }

    private func drainSearchIndexChanges() {
        guard let searchIndex, searchIndexStatistics?.isReady == true, searchIndexOperation == nil,
              searchIndexUpdateTask == nil, hasPendingSearchIndexWrites else { return }
        searchIndexUpdateTask = Task {
            defer {
                searchIndexUpdateTask = nil
                drainSearchIndexChanges()
            }
            do {
                try await Task.sleep(for: .milliseconds(250))
                while searchIndexOperation == nil && hasPendingSearchIndexWrites {
                    for id in Array(searchIndexDeletedIDs) {
                        guard searchIndexOperation == nil else { return }
                        guard searchIndexDeletedIDs.contains(id) else { continue }
                        try await searchIndex.remove(id: id)
                        searchIndexDeletedIDs.remove(id)
                    }
                    for id in Array(searchIndexDirtyIDs) where id != recordingID {
                        guard searchIndexOperation == nil else { return }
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
                if token == searchIndexOperationID && searchIndexOperation == nil { searchIndexStatistics = statistics }
            } catch {
                guard searchIndexOperation == nil else { return }
                searchIndexStatistics = nil
                searchIndexMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: preferences.interfaceLanguage)
            }
        }
    }

    func findRecordings(_ rawQuery: String) async -> [LibrarySearchItem] {
        let query = String(rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4096))
        if query.isEmpty {
            return documents.sorted { $0.updatedAt > $1.updatedAt }.prefix(20).map {
                LibrarySearchItem(id: $0.id, title: $0.title, snippet: "", field: "title", time: nil)
            }
        }
        if let searchIndex, searchIndexOperation == nil, searchIndexStatistics?.isReady == true {
            do {
                let revision = searchContentRevision
                var fresh = searchIndexDirtyIDs
                if let recordingID { fresh.insert(recordingID) }
                // Fetch enough candidates to replace stale hits excluded below. FTS caps results at 100.
                let candidateLimit = 40 + fresh.count + searchIndexDeletedIDs.count
                if candidateLimit > 100 { return await currentMatches(query) }
                let indexed = try await searchIndex.search(query, limit: candidateLimit)
                if revision != searchContentRevision || searchIndexOperation != nil { return await currentMatches(query) }
                let ids = Set(documents.map(\.id))
                let hits = indexed.filter { ids.contains($0.recordingID) && !fresh.contains($0.recordingID) }.map {
                    LibrarySearchItem(id: $0.recordingID, title: $0.title, snippet: $0.snippet, field: $0.matchField, time: $0.time)
                }
                guard !fresh.isEmpty else { return Array(hits.prefix(40)) }
                let current = await currentMatches(query, restrictedTo: fresh)
                if revision != searchContentRevision { return await currentMatches(query) }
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
        let candidates = ids.map { ids in documents.filter { ids.contains($0.id) } } ?? documents
        for document in candidates.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            if Task.isCancelled || result.count >= 40 { break }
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
