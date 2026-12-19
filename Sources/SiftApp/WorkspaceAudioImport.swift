import AppKit
import AVFoundation
import SiftCore
import UniformTypeIdentifiers

extension WorkspaceModel {
    func importAudio() {
        guard transcriptEditorID == nil, !importingAudio else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importAudio(from: url)
    }

    @discardableResult
    func importAudio(from url: URL, copy: @escaping @Sendable (URL, URL) throws -> Void = {
        try FileManager.default.copyItem(at: $0, to: $1)
    }) -> Task<Void, Never>? {
        guard transcriptEditorID == nil, !importingAudio, let store else { return nil }
        let navigation = documentNavigationID
        let initialFilter = filter
        let initialSearch = search
        var document = RecordingDocument(title: url.deletingPathExtension().lastPathComponent)
        let id = document.id
        document.modelID = selectedLocalModel?.id ?? ""
        document.language = preferences.language.inferenceCode
        let language = preferences.interfaceLanguage
        importingAudio = true
        busyRecordings.insert(id)
        Self.hasActiveWork = true
        return Task {
            defer {
                busyRecordings.remove(id)
                importingAudio = false
                Self.hasActiveWork = recordingID != nil || !busyRecordings.isEmpty || !pendingCloudSaves.isEmpty
            }
            do {
                let audio = try await AudioImport.stage(url, id: id, store: store, language: language, copy: copy)
                document.duration = audio.duration
                document.audioFiles = [audio]
                document.status = .ready
                if case .category(let parent) = initialFilter, categories.contains(where: { $0.id == parent }) {
                    document.categoryID = parent
                }
                try Task.checkCancellation()
                try await AudioImport.save(document, in: store)
                // A folder can disappear while waiting for the library's write lock.
                if let parent = document.categoryID, !categories.contains(where: { $0.id == parent }) {
                    document.categoryID = nil
                    try await AudioImport.save(document, in: store)
                }
                documents.insert(document, at: 0)
                scheduleSearchIndexUpdate(id: id)
                // Do not pull the reader away from a different recording, search or editor.
                guard documentNavigationID == navigation, transcriptEditorID == nil, !showCommandSearch,
                      filter == initialFilter, search == initialSearch else { return }
                search = ""
                filter = .all
                selection = id
                tab = .transcript
            } catch {
                await AudioImport.discard(id: id, store: store)
                if !(error is CancellationError) {
                    errorMessage = LocalWorkspaceController.displayMessage(error.localizedDescription, language: language)
                }
            }
        }
    }
}

// Keep provider-backed file access, copying, media inspection and cleanup off MainActor.
private enum AudioImport {
    static func stage(_ url: URL, id: UUID, store: LibraryStore, language: InterfaceLanguage,
                      copy: @Sendable (URL, URL) throws -> Void) async throws -> AudioAsset {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let source = url.resolvingSymlinksInPath()
        let unreadable = SiftUIError.message(language.text("읽을 수 있는 오디오가 아닙니다.", "This audio file could not be read."))
        guard source.isFileURL, try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw unreadable }
        let ext = source.pathExtension.isEmpty ? "audio" : source.pathExtension.lowercased()
        let destination = try store.directory(for: id).appendingPathComponent("original.\(ext)")
        try Task.checkCancellation()
        try copy(source, destination)
        let asset = AVURLAsset(url: destination)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, try await !asset.loadTracks(withMediaType: .audio).isEmpty
        else { throw unreadable }
        return AudioAsset(relativePath: destination.lastPathComponent, source: .imported, duration: duration)
    }

    static func save(_ document: RecordingDocument, in store: LibraryStore) async throws {
        try store.save(document)
    }

    static func discard(id: UUID, store: LibraryStore) async {
        try? store.delete(id: id)
    }
}
