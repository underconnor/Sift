import CryptoKit
import Foundation

enum LocalSpeechError: LocalizedError {
    case unknownModel, notInstalled, invalidModel, busy, invalidAudio, closed, unsupportedLanguage, diskSpace
    case download(Int)
    var errorDescription: String? {
        switch self {
        case .unknownModel: return "지원하지 않는 로컬 전사 모델입니다."
        case .notInstalled: return "설정에서 선택한 로컬 모델을 먼저 다운로드해 주세요."
        case .invalidModel: return "모델 파일 또는 토크나이저가 손상되었습니다. 모델을 다시 다운로드해 주세요."
        case .busy: return "다른 로컬 모델 작업이 진행 중입니다."
        case .invalidAudio: return "유효한 16 kHz 오디오 또는 녹음 시간을 읽을 수 없습니다."
        case .closed: return "이미 종료된 실시간 전사 세션입니다."
        case .unsupportedLanguage: return "전사 언어는 한국어, 영어 또는 자동 감지를 선택해 주세요."
        case .diskSpace: return "로컬 모델을 설치할 디스크 공간이 부족합니다."
        case .download(let status): return "모델 서버에서 파일을 받을 수 없습니다 (HTTP \(status))."
        }
    }
}

private final class ModelTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: @Sendable (Int64) -> Void
    let increment: Int64
    private var last: Int64 = 0
    private let lock = NSLock()
    init(increment: Int64, report: @escaping @Sendable (Int64) -> Void) {
        self.increment = increment
        self.report = report
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock()
        let changed = totalBytesWritten - last >= increment || totalBytesWritten == totalBytesExpectedToWrite
        if changed { last = totalBytesWritten }
        lock.unlock()
        if changed { report(totalBytesWritten) }
    }
}

struct LocalModelStore: Sendable {
    let directory: URL
    init(directory: URL?) {
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "Sift/Models", directoryHint: .isDirectory)
        LocalModelStaging.cleanAbandoned(in: self.directory)
    }

    func installed(_ model: String) -> Bool {
        guard let spec = LocalAssetList.catalog[model] else { return false }
        let folder = directory.appendingPathComponent(model)
        return spec.files.allSatisfy { file in
            let attributes = try? folder.appendingPathComponent(file.path).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            return attributes?.isRegularFile == true && attributes?.isSymbolicLink == false && attributes?.fileSize == Int(file.bytes)
        }
    }

    func validate(_ model: String) throws -> URL {
        guard let spec = LocalAssetList.catalog[model] else { throw LocalSpeechError.unknownModel }
        guard installed(model) else { throw LocalSpeechError.notInstalled }
        let folder = directory.appendingPathComponent(model)
        for file in spec.files { try Self.verify(file, at: folder.appendingPathComponent(file.path)) }
        return folder
    }

    static func verify(_ file: LocalAssetFile, at url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let git = file.digest.count == 40
        var sha256 = SHA256()
        var sha1 = Insecure.SHA1()
        if git { sha1.update(data: Data("blob \(file.bytes)\0".utf8)) }
        var count: Int64 = 0
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
            try Task.checkCancellation()
            count += Int64(data.count)
            guard count <= file.bytes else { throw LocalSpeechError.invalidModel }
            if git { sha1.update(data: data) } else { sha256.update(data: data) }
        }
        let digest = git ? Array(sha1.finalize()) : Array(sha256.finalize())
        guard count == file.bytes, digest.map({ String(format: "%02x", $0) }).joined() == file.digest
        else { throw LocalSpeechError.invalidModel }
    }

    func install(_ model: String, configuration: URLSessionConfiguration = .ephemeral,
                 progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let spec = LocalAssetList.catalog[model] else { throw LocalSpeechError.unknownModel }
        if installed(model), (try? validate(model)) != nil { progress(1); return }
        try Task.checkCancellation()
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        LocalModelStaging.cleanAbandoned(in: directory)
        let total = spec.files.reduce(Int64(0)) { $0 + $1.bytes }
        let capacity = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let capacity, capacity < total + 32_000_000 { throw LocalSpeechError.diskSpace }
        let staging = try LocalModelStaging(in: directory)
        defer { staging.finish() }
        let stage = staging.url
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var completed: Int64 = 0
        progress(0)
        for file in spec.files {
            try Task.checkCancellation()
            let isTokenizer = file.path.hasPrefix("tokenizer/")
            let repo = isTokenizer ? spec.tokenizerRepo : "argmaxinc/whisperkit-coreml"
            let revision = isTokenizer ? spec.tokenizerRevision : LocalAssetList.modelRevision
            let path = isTokenizer ? String(file.path.dropFirst("tokenizer/".count)) : model + "/" + file.path
            let url = URL(string: "https://huggingface.co")!.appending(path: "\(repo)/resolve/\(revision)/\(path)")
            let offset = completed
            let delegate = ModelTransfer(increment: max(256_000, total / 400)) { bytes in
                progress(min(0.999, Double(offset + min(bytes, file.bytes)) / Double(total)))
            }
            let (temporary, response) = try await session.download(from: url, delegate: delegate)
            defer { try? fm.removeItem(at: temporary) }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw LocalSpeechError.download((response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            try Self.verify(file, at: temporary)
            let destination = stage.appendingPathComponent(file.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: temporary, to: destination)
            completed += file.bytes
        }
        try Task.checkCancellation()
        let destination = directory.appendingPathComponent(model)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: stage)
        } else {
            do { try fm.moveItem(at: stage, to: destination) }
            catch { if (try? validate(model)) == nil { throw error } }
        }
        progress(1)
    }
}

