import Foundation

// MARK: - Hugging Face cache

/// The model folder that Hugging Face's own tools, llama.cpp and other apps
/// share (`~/.cache/huggingface/hub`). A file any of them downloaded is found
/// here, so Beluga does not download it again.
public enum HuggingFaceCache {
    /// Where the cache is. Same order as llama.cpp, so both look in one place.
    public static func directory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let places: [(variable: String, subfolder: String)] = [
            ("LLAMA_CACHE", ""), ("HF_HUB_CACHE", ""), ("HUGGINGFACE_HUB_CACHE", ""),
            ("HF_HOME", "hub"), ("XDG_CACHE_HOME", "huggingface/hub")
        ]
        for place in places {
            guard let path = environment[place.variable], !path.isEmpty else { continue }
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            return place.subfolder.isEmpty ? folder : folder.appendingPathComponent(place.subfolder, isDirectory: true)
        }
        return home.appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
    }

    /// The cached copy of one file of a repo's main version, or nil. Returns
    /// the real file, not the link to it in `snapshots/`, which goes away when
    /// the repo gets a new version.
    public static func file(_ file: String, repo: String, in directory: URL = directory(), fileManager: FileManager = .default) -> URL? {
        let folder = directory.appendingPathComponent("models--" + repo.replacingOccurrences(of: "/", with: "--"), isDirectory: true)
        guard let text = try? String(contentsOf: folder.appendingPathComponent("refs/main"), encoding: .utf8) else { return nil }
        let commit = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !commit.isEmpty else { return nil }
        let link = folder.appendingPathComponent("snapshots/\(commit)/\(file)")
        guard fileManager.fileExists(atPath: link.path) else { return nil }
        return link.resolvingSymlinksInPath()
    }
}

// MARK: - Download into the cache

/// Downloads a model into the Hugging Face cache with llama.cpp's own
/// downloader, which follows the cache's layout and locks and carries on a
/// download that was stopped. It runs in a second, short-lived llama-server:
/// the main one is `--offline`, and restarts when models change.
final class LlamaCppDownload {
    /// One model's state in the server's `GET /models` list.
    enum State: Equatable {
        case downloading(done: Int64, total: Int64)
        /// Stopped part way. Asking again carries on.
        case incomplete
        /// Complete, with the id the server lists it under.
        case finished(id: String)
        case missing
    }

    /// The llama.cpp found cannot download models itself (an older version).
    struct Unsupported: Error {}

    /// The downloaders' `--models-dir`: no models, only their pid files.
    static var folder: URL { LlamaCppRunner.supportDirectory.appendingPathComponent("download", isDirectory: true) }

    private let model: CatalogModel
    private let process: Process
    private let pidFile: URL
    private let client: OpenAICompatibleClient

    init(model: CatalogModel, binary: URL) throws {
        self.model = model
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        pidFile = Self.folder.appendingPathComponent("\(model.id).pid")
        let port = LlamaCppRunner.freePort() ?? 18_932
        client = OpenAICompatibleClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!, runnerName: "llama.cpp")
        process = Process()
        process.executableURL = binary
        process.arguments = ["--models-dir", Self.folder.path, "--host", "127.0.0.1", "--port", String(port)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }

    func stop() {
        if process.isRunning { process.terminate() }
        try? FileManager.default.removeItem(at: pidFile)
    }

    /// Runs the download to its end. Returns the id llama.cpp lists the model under.
    func run(progress: @escaping (TransferProgress) -> Void) async throws -> String {
        do {
            try process.run()
        } catch {
            throw RunnerError.failedToStart(runner: "llama.cpp", detail: error.localizedDescription)
        }
        defer { stop() }
        try? String(process.processIdentifier).write(to: pidFile, atomically: true, encoding: .utf8)

        var isUp = false
        for _ in 0..<40 where !isUp {
            try await Task.sleep(nanoseconds: 250_000_000)
            guard process.isRunning else { break }
            isUp = (try? await get("health")) != nil
        }
        guard isUp else { throw RunnerError.failedToStart(runner: "llama.cpp", detail: "The llama.cpp server stopped while starting.") }

        try await requestDownload()
        // The list can miss the model for a moment as the download starts and ends.
        var misses = 0
        while misses < 20 {
            try await Task.sleep(nanoseconds: 500_000_000)
            guard process.isRunning else { break }
            let state = (try? await get("models")).map { Self.state(of: model, in: $0) } ?? .missing
            switch state {
            case .downloading(let done, let total):
                misses = 0
                // The total grows as the server starts on each file.
                let expected = max(total, model.approximateSize)
                progress(TransferProgress(fraction: min(1, Double(done) / Double(expected)), status: "Downloading"))
            case .finished(let id):
                return id
            case .incomplete, .missing:
                misses += 1
            }
        }
        throw RunnerError.downloadFailed("It stopped part way. Check your connection and free space, then press Download to carry on.")
    }

    private func requestDownload() async throws {
        var request = URLRequest(url: client.baseURL.appendingPathComponent("models"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The server looks the repo up on Hugging Face before it answers.
        request.timeoutInterval = 60
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.requestBody(for: model))
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if [404, 405, 501].contains(status) { throw Unsupported() }
        guard (200..<300).contains(status) else {
            throw RunnerError.downloadFailed(OpenAICompatibleClient.errorMessage(in: data) ?? "The server answered \(status).")
        }
    }

    private func get(_ path: String) async throws -> Data {
        var request = URLRequest(url: client.baseURL.appendingPathComponent(path))
        request.timeoutInterval = 5
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw RunnerError.unreachable(runner: "llama.cpp") }
        return data
    }

    // MARK: Pure parts

    static func requestBody(for model: CatalogModel) -> [String: Any] {
        // The mmproj adds audio and image input: only where the catalog wants it.
        let wantsProjector = model.files.contains { $0.hasPrefix("mmproj") }
        return ["model": model.cacheName ?? model.id, "sidecars": (wantsProjector ? ["mmproj"] : []) as [String]]
    }

    /// Reads a model's state from `GET /models`.
    static func state(of model: CatalogModel, in data: Data) -> State {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = object["data"] as? [[String: Any]] else { return .missing }
        var finished: String?
        var isIncomplete = false
        for entry in list {
            guard let id = entry["id"] as? String, model.matches(id) else { continue }
            let status = entry["status"] as? [String: Any]
            switch status?["value"] as? String {
            case "downloading":
                // Wins over any other entry: the first part of a split model
                // is listed as a model while the rest still downloads.
                let files = (status?["progress"] as? [String: [String: Any]]) ?? [:]
                func sum(_ key: String) -> Int64 { files.values.reduce(0) { $0 + (($1[key] as? NSNumber)?.int64Value ?? 0) } }
                return .downloading(done: sum("done"), total: sum("total"))
            case "incomplete":
                isIncomplete = true
            default:
                finished = id
            }
        }
        if isIncomplete { return .incomplete }
        return finished.map { .finished(id: $0) } ?? .missing
    }
}
