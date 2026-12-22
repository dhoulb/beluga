import Foundation

// MARK: - llama.cpp runner

/// Runs `llama-server` in router mode. Beluga starts and owns the server
/// (on a free local port) and keeps models in
/// `~/Library/Application Support/Beluga/models/<model id>/`. Router mode
/// also lists models in the shared Hugging Face cache, where new models go.
public final class LlamaCppRunner: ModelRunner {
    public let kind = RunnerKind.llamaCpp
    public private(set) var client: OpenAICompatibleClient
    private let fileManager: FileManager
    private var process: Process?
    private let lock = NSLock()
    private let defaults: UserDefaults
    /// The start in progress, shared by everyone who needs the server.
    private var starting: Task<Void, Error>?
    /// Downloads in progress, by catalog id.
    private var downloads: [String: LlamaCppDownload] = [:]

    public init(fileManager: FileManager = .default, defaults: UserDefaults = .standard) {
        self.fileManager = fileManager
        self.defaults = defaults
        client = OpenAICompatibleClient(baseURL: URL(string: "http://127.0.0.1:1")!, runnerName: "llama.cpp")
    }

    // MARK: Paths

    public static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beluga", isDirectory: true)
    }
    public static var modelsDirectory: URL { supportDirectory.appendingPathComponent("models", isDirectory: true) }
    /// Where Beluga installs llama.cpp when the user has none.
    public static var installDirectory: URL { supportDirectory.appendingPathComponent("llama.cpp", isDirectory: true) }

    /// Places to look for `llama-server`, in order: Homebrew, /usr/local,
    /// then each folder on PATH.
    public static func candidatePaths(environmentPath: String?) -> [String] {
        var paths = ["/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server"]
        for folder in (environmentPath ?? "").split(separator: ":") {
            let path = "\(folder)/llama-server"
            if !paths.contains(path) { paths.append(path) }
        }
        return paths
    }

    /// The `llama-server` binary to use, or nil if none is found. Prefers
    /// the system one, unless it is too old for Kokoro and Beluga has its own.
    public func serverBinary() -> URL? {
        let system = Self.candidatePaths(environmentPath: ProcessInfo.processInfo.environment["PATH"])
            .first(where: { fileManager.isExecutableFile(atPath: $0) })
            .map(URL.init(fileURLWithPath:))
        let own = Self.findServer(in: Self.installDirectory, fileManager: fileManager)
        if let system, let own, !Self.supportsKokoro(versionOutput: versionOutput(of: system)) {
            return own
        }
        return system ?? own
    }

    // MARK: Version

    private var versionCache: [String: String] = [:]

    /// The output of `llama-server --version`, cached per binary.
    private func versionOutput(of binary: URL) -> String {
        if let cached = lock.withLock({ versionCache[binary.path] }) { return cached }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--version"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        var output = ""
        if (try? process.run()) != nil {
            output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
        }
        lock.withLock { versionCache[binary.path] = output }
        return output
    }

    /// Reads "version: 1.1.1 (build …)". nil for other formats (older
    /// builds print a build number only).
    public static func parseVersion(_ output: String) -> [Int]? {
        guard let range = output.range(of: #"version: (\d+)\.(\d+)\.(\d+)"#, options: .regularExpression) else { return nil }
        let numbers = output[range].dropFirst("version: ".count).split(separator: ".").compactMap { Int($0) }
        return numbers.count == 3 ? numbers : nil
    }

    /// The build number in "version: 1.1.1 (build 12977, commit …)" or the
    /// older "version: 7123 (abc123)". nil for other formats.
    public static func parseBuild(_ output: String) -> Int? {
        for pattern in [#"\(build \d+"#, #"version: \d+ \("#] {
            if let range = output.range(of: pattern, options: .regularExpression) {
                return Int(output[range].filter(\.isNumber))
            }
        }
        return nil
    }

    /// The build of the llama.cpp in use, nil if unknown.
    public func build() -> Int? {
        serverBinary().flatMap { Self.parseBuild(versionOutput(of: $0)) }
    }

    /// Kokoro arrived in llama.cpp 1.1.1. An unknown version format is
    /// assumed to be new enough.
    public static func supportsKokoro(versionOutput: String) -> Bool {
        guard let version = parseVersion(versionOutput) else { return true }
        return version.lexicographicallyPrecedes([1, 1, 1]) == false
    }

    /// True when the llama.cpp in use can run Kokoro.
    public func supportsKokoro() -> Bool {
        guard let binary = serverBinary() else { return false }
        return Self.supportsKokoro(versionOutput: versionOutput(of: binary))
    }

    /// Finds `llama-server` anywhere under a folder (release archives nest it).
    static func findServer(in folder: URL, fileManager: FileManager) -> URL? {
        guard let enumerator = fileManager.enumerator(at: folder, includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in enumerator where url.lastPathComponent == "llama-server" {
            if fileManager.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    public func isInstalled() -> Bool {
        serverBinary() != nil
    }

    // MARK: Server

    /// Starts the server if it is not running. Two calls at once share one
    /// start, so no second server is left behind.
    public func ensureRunning() async throws {
        let task = lock.withLock { () -> Task<Void, Error> in
            if let starting { return starting }
            let new = Task {
                defer { self.lock.withLock { self.starting = nil } }
                try await self.startIfNeeded()
            }
            starting = new
            return new
        }
        try await task.value
    }

    /// Starts the server again, so it lists the models there are now.
    private func restart() async throws {
        let current = lock.withLock { starting }
        _ = try? await current?.value
        stopServer()
        try await ensureRunning()
    }

    private func startIfNeeded() async throws {
        if let process, process.isRunning, await isHealthy() { return }
        guard let binary = serverBinary() else { throw RunnerError.notInstalled(runner: "llama.cpp") }
        try fileManager.createDirectory(at: Self.modelsDirectory, withIntermediateDirectories: true)
        Self.stopLeftoverServers()

        let port = Self.freePort() ?? 18_931
        let newProcess = Process()
        newProcess.executableURL = binary
        newProcess.arguments = [
            "--models-dir", Self.modelsDirectory.path,
            "--host", "127.0.0.1",
            "--port", String(port),
            "--models-max", "3",
            // Without this, loading a model from the Hugging Face cache asks
            // Hugging Face for a newer version first, and downloads it.
            "--offline"
        ]
        newProcess.standardOutput = FileHandle.nullDevice
        newProcess.standardError = FileHandle.nullDevice
        do {
            try newProcess.run()
        } catch {
            throw RunnerError.failedToStart(runner: "llama.cpp", detail: error.localizedDescription)
        }
        try? String(newProcess.processIdentifier).write(to: Self.pidFile, atomically: true, encoding: .utf8)
        lock.withLock {
            process = newProcess
            client = OpenAICompatibleClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!, runnerName: "llama.cpp")
        }

        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 250_000_000)
            if !newProcess.isRunning { break }
            if await isHealthy() { return }
        }
        stopServer()
        throw RunnerError.failedToStart(runner: "llama.cpp", detail: "The llama.cpp server stopped while starting.")
    }

    private func isHealthy() async -> Bool {
        var request = URLRequest(url: client.baseURL.appendingPathComponent("health"))
        request.timeoutInterval = 1
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }

    /// Stops the server only. The next use starts it again, and it then lists
    /// new models.
    func stopServer() {
        let running: Process? = lock.withLock {
            let current = process
            process = nil
            return current
        }
        if let running, running.isRunning {
            running.terminate()
        }
        try? FileManager.default.removeItem(at: Self.pidFile)
    }

    /// Stops the server and any downloads. A stopped download carries on
    /// from the same place when it is asked for again.
    public func shutdown() {
        stopServer()
        lock.withLock { Array(downloads.values) }.forEach { $0.stop() }
    }

    // MARK: Leftover servers

    /// Where Beluga notes the pid of the llama-server it started, so a server
    /// left behind (Beluga crashed or was killed) is stopped at the next start.
    static var pidFile: URL {
        modelsDirectory.deletingLastPathComponent().appendingPathComponent("llama-server.pid")
    }

    /// True if a `ps` line ("<ppid> <command>") is a leftover llama-server
    /// serving Beluga's models folder: its parent is gone (ppid 1). A server
    /// whose Beluga is still running (a second copy, `--snapshot`) is kept.
    static func isLeftoverServer(psLine: String, modelsDirectory: String) -> Bool {
        let trimmed = psLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let space = trimmed.firstIndex(of: " "), Int(trimmed[..<space]) == 1 else { return false }
        let commandLine = trimmed[space...]
        return commandLine.contains("llama-server") && commandLine.contains("--models-dir \(modelsDirectory)")
    }

    /// Stops the servers and downloaders a crashed Beluga left behind.
    static func stopLeftoverServers() {
        stopLeftoverServer(pidFile: pidFile, modelsDirectory: modelsDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: LlamaCppDownload.folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "pid" {
            stopLeftoverServer(pidFile: file, modelsDirectory: LlamaCppDownload.folder)
        }
    }

    /// Stops the llama-server named in a pid file, if it is still Beluga's.
    static func stopLeftoverServer(pidFile: URL, modelsDirectory: URL) {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else { return }
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-o", "ppid=,command=", "-p", String(pid)]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return }
        ps.waitUntilExit()
        let psLine = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if isLeftoverServer(psLine: psLine, modelsDirectory: modelsDirectory.path) {
            try? FileManager.default.removeItem(at: pidFile)
            kill(pid, SIGTERM)
        }
    }

    /// Asks the OS for a free local TCP port.
    static func freePort() -> Int? {
        let socketFD = socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return nil }
        defer { close(socketFD) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFD, $0, length) == 0 && getsockname(socketFD, $0, &length) == 0
            }
        }
        guard bound else { return nil }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    // MARK: Models

    public func listModels() async throws -> [RunnerModel] {
        try await ensureRunning()
        var request = URLRequest(url: client.baseURL.appendingPathComponent("v1/models"))
        request.timeoutInterval = 10
        let (data, _) = try await URLSession.shared.data(for: request)
        return try Self.parseModels(from: data).map { id in
            RunnerModel(id: id, size: folderSize(Self.modelsDirectory.appendingPathComponent(id)), capabilities: [])
        }.compactMap { model in
            guard let capabilities = ModelClassifier.llamaCppCapabilities(id: model.id) else { return nil }
            return RunnerModel(id: model.id, size: model.size, capabilities: capabilities)
        }
    }

    /// Reads model ids from `GET /v1/models`. Leaves out models that are not
    /// fully downloaded.
    public static func parseModels(from data: Data) throws -> [String] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = object["data"] as? [[String: Any]] else {
            throw RunnerError.malformedResponse("Bad model list from llama.cpp.")
        }
        return list.compactMap { entry in
            let status = (entry["status"] as? [String: Any])?["value"] as? String
            return status == "downloading" || status == "incomplete" ? nil : entry["id"] as? String
        }
    }

    private func folderSize(_ folder: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// The models Beluga itself downloaded into the Hugging Face cache.
    private var cacheDownloads: [String] {
        get { defaults.stringArray(forKey: "llamaCpp.cacheDownloads") ?? [] }
        set { defaults.set(newValue, forKey: "llamaCpp.cacheDownloads") }
    }

    /// Beluga deletes only models it downloaded: in its own folder, or in the
    /// shared Hugging Face cache. Models other apps put there stay.
    public func canDelete(modelID: String) -> Bool {
        if cacheDownloads.contains(modelID) { return true }
        guard !modelID.contains("/"), !modelID.hasPrefix(".") else { return false }
        return fileManager.fileExists(atPath: Self.modelsDirectory.appendingPathComponent(modelID).path)
    }

    /// Unloads the model, deletes its folder, then restarts the server so
    /// router mode forgets it.
    public func delete(modelID: String) async throws {
        guard canDelete(modelID: modelID) else {
            throw RunnerError.downloadFailed("Beluga can only delete models it downloaded.")
        }
        if let process, process.isRunning {
            var request = URLRequest(url: client.baseURL.appendingPathComponent("models/unload"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": modelID])
            request.timeoutInterval = 10
            _ = try? await URLSession.shared.data(for: request)
        }
        if cacheDownloads.contains(modelID) {
            try await deleteFromCache(modelID)
            cacheDownloads.removeAll { $0 == modelID }
        } else {
            try fileManager.removeItem(at: Self.modelsDirectory.appendingPathComponent(modelID))
        }
        try await restart()
    }

    /// llama.cpp removes the files. It leaves the mmproj file unless asked,
    /// so that goes first, if no other size of the same model uses it.
    private func deleteFromCache(_ modelID: String) async throws {
        try await ensureRunning()
        let (list, _) = try await URLSession.shared.data(from: client.baseURL.appendingPathComponent("models"))
        if Self.ownsProjector(modelID, in: list) {
            try await sendDelete([URLQueryItem(name: "model", value: modelID), URLQueryItem(name: "sidecar", value: "mmproj")])
        }
        try await sendDelete([URLQueryItem(name: "model", value: modelID)])
    }

    /// True if `GET /models` says the model has an mmproj file and lists no
    /// other size from the same repo.
    static func ownsProjector(_ modelID: String, in data: Data) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = object["data"] as? [[String: Any]],
              let entry = list.first(where: { $0["id"] as? String == modelID }),
              (entry["sidecars"] as? [String])?.contains("mmproj") == true else { return false }
        func repo(_ id: String) -> Substring { id.prefix { $0 != ":" } }
        return !list.compactMap { $0["id"] as? String }.contains { $0 != modelID && repo($0) == repo(modelID) }
    }

    private func sendDelete(_ query: [URLQueryItem]) async throws {
        var parts = URLComponents(url: client.baseURL.appendingPathComponent("models"), resolvingAgainstBaseURL: false)!
        parts.queryItems = query
        var request = URLRequest(url: parts.url!)
        request.httpMethod = "DELETE"
        request.timeoutInterval = 30
        // A model that was in use takes a moment to unload.
        var message = "llama.cpp could not delete the model."
        for _ in 0..<10 {
            let (data, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 200 { return }
            message = OpenAICompatibleClient.errorMessage(in: data) ?? message
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        throw RunnerError.deleteFailed(message)
    }

    /// Downloads the model into the Hugging Face cache, where other apps can
    /// use it too, then restarts the server so router mode sees it. An older
    /// llama.cpp cannot do that: the files then go in `models/<id>/`.
    public func download(_ model: CatalogModel, progress: @escaping (TransferProgress) -> Void) async throws {
        guard let binary = serverBinary() else { throw RunnerError.notInstalled(runner: "llama.cpp") }
        let download = try LlamaCppDownload(model: model, binary: binary)
        lock.withLock { downloads[model.id] = download }
        defer { lock.withLock { downloads[model.id] = nil } }
        do {
            let id = try await download.run(progress: progress)
            if !cacheDownloads.contains(id) { cacheDownloads.append(id) }
        } catch is LlamaCppDownload.Unsupported {
            guard !model.files.isEmpty else {
                throw RunnerError.downloadFailed("\(model.displayName) needs a newer llama.cpp. Update it with Homebrew: brew upgrade llama.cpp")
            }
            try await downloadToOwnFolder(model, progress: progress)
        }
        progress(TransferProgress(fraction: 1, status: "success"))
        try await restart()
    }

    /// Downloads the model's files from Hugging Face into `models/<id>/`.
    private func downloadToOwnFolder(_ model: CatalogModel, progress: @escaping (TransferProgress) -> Void) async throws {
        let folder = Self.modelsDirectory.appendingPathComponent(model.id, isDirectory: true)
        let partial = Self.modelsDirectory.appendingPathComponent(".\(model.id).partial", isDirectory: true)
        try? fileManager.removeItem(at: partial)
        try fileManager.createDirectory(at: partial, withIntermediateDirectories: true)

        let count = Double(model.files.count)
        for (index, file) in model.files.enumerated() {
            guard let url = model.downloadURL(for: file) else { throw RunnerError.downloadFailed("No download address for \(file).") }
            let status = "Downloading \(index + 1) of \(model.files.count)"
            let downloaded = try await FileDownloader.download(url) { fraction in
                progress(TransferProgress(fraction: (Double(index) + (fraction ?? 0)) / count, status: status))
            }
            try fileManager.moveItem(at: downloaded, to: partial.appendingPathComponent(file))
        }
        try? fileManager.removeItem(at: folder)
        try fileManager.moveItem(at: partial, to: folder)
    }
}

// MARK: - llama.cpp installer

/// Installs llama.cpp from the official GitHub releases (no Homebrew).
public enum LlamaCppInstaller {
    public static let releasesURL = URL(string: "https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=10")!

    /// Picks the macOS archive for this Mac from a releases list. Returns
    /// the release tag and download URL.
    public static func pickAsset(fromReleases data: Data, arm64: Bool) -> (tag: String, url: URL)? {
        guard let releases = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        let suffix = arm64 ? "-bin-macos-arm64" : "-bin-macos-x64"
        for release in releases {
            guard let tag = release["tag_name"] as? String,
                  let assets = release["assets"] as? [[String: Any]] else { continue }
            for asset in assets {
                guard let name = asset["name"] as? String,
                      let link = asset["browser_download_url"] as? String,
                      let url = URL(string: link) else { continue }
                if name.contains(suffix) && (name.hasSuffix(".tar.gz") || name.hasSuffix(".zip")) {
                    return (tag, url)
                }
            }
        }
        return nil
    }

    static var isArm64: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// Downloads and unpacks llama.cpp into Application Support.
    public static func install(progress: @escaping (TransferProgress) -> Void) async throws {
        progress(TransferProgress(fraction: nil, status: "Finding the latest llama.cpp"))
        var request = URLRequest(url: releasesURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let asset = pickAsset(fromReleases: data, arm64: isArm64) else {
            throw RunnerError.downloadFailed("No llama.cpp build for this Mac was found on GitHub.")
        }

        let archive = try await FileDownloader.download(asset.url) { fraction in
            progress(TransferProgress(fraction: fraction, status: "Downloading llama.cpp \(asset.tag)"))
        }
        progress(TransferProgress(fraction: 1, status: "Unpacking"))

        let fileManager = FileManager.default
        let target = LlamaCppRunner.installDirectory.appendingPathComponent(asset.tag, isDirectory: true)
        try? fileManager.removeItem(at: target)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        let isZip = asset.url.lastPathComponent.hasSuffix(".zip")
        try run(isZip ? "/usr/bin/ditto" : "/usr/bin/tar",
                isZip ? ["-x", "-k", archive.path, target.path] : ["-xzf", archive.path, "-C", target.path])
        try? fileManager.removeItem(at: archive)
        // Downloads from a sandbox-free app are not quarantined, but clear it to be safe.
        try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", target.path])

        guard LlamaCppRunner.findServer(in: target, fileManager: fileManager) != nil else {
            throw RunnerError.downloadFailed("The llama.cpp download did not contain llama-server.")
        }
        progress(TransferProgress(fraction: 1, status: "success"))
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RunnerError.downloadFailed("\(URL(fileURLWithPath: tool).lastPathComponent) failed.")
        }
    }
}

// MARK: - File downloader

/// Downloads one file with progress. Returns a temporary file the caller
/// must move.
final class FileDownloader: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Double?) -> Void
    private var continuation: CheckedContinuation<URL, Error>?

    private init(onProgress: @escaping (Double?) -> Void) {
        self.onProgress = onProgress
    }

    static func download(_ url: URL, progress: @escaping (Double?) -> Void) async throws -> URL {
        let downloader = FileDownloader(onProgress: progress)
        let session = URLSession(configuration: .default, delegate: downloader, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                downloader.continuation = continuation
                session.downloadTask(with: url).resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(RunnerError.downloadFailed("The server answered \(http.statusCode).")))
            return
        }
        // The file at `location` is deleted when this returns, so move it.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            finish(.success(kept))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(RunnerError.downloadFailed(error.localizedDescription)))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }
}
