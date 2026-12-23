import CryptoKit
import Foundation

// MARK: - LiteRT runner

/// Runs Gemma on Google's LiteRT, in a small server Beluga starts and owns
/// (`LiteRTServer`). Everything is in `Application Support/Beluga/litert/`:
/// its own Python, the LiteRT library and the models. Brain only.
/// There are two, which share all of that: one on the GPU, one on the Neural Engine.
public final class LiteRTRunner: ModelRunner {
    public let kind: RunnerKind
    public private(set) var client: OpenAICompatibleClient
    private let fileManager: FileManager
    private var process: Process?
    private let lock = NSLock()
    /// The start in progress, shared by everyone who needs the server.
    private var starting: Task<Void, Error>?

    public init(_ kind: RunnerKind = .litert, fileManager: FileManager = .default) {
        self.kind = kind
        self.fileManager = fileManager
        client = OpenAICompatibleClient(baseURL: URL(string: "http://127.0.0.1:1")!, runnerName: kind.displayName)
    }

    // MARK: Paths

    static var directory: URL { LlamaCppRunner.supportDirectory.appendingPathComponent("litert", isDirectory: true) }
    static var modelsDirectory: URL { directory.appendingPathComponent("models", isDirectory: true) }
    /// Compiled models: LiteRT makes them on the first load, which is slower.
    static var cacheDirectory: URL { directory.appendingPathComponent("cache", isDirectory: true) }

    static func modelFile(_ id: String) -> URL { modelsDirectory.appendingPathComponent(id + ".litertlm") }

    /// The ids of the models this runner can use, in a list of file names. A
    /// file for the Neural Engine runs nowhere else, and has "coreai" in its name.
    func modelIDs(fileNames: [String]) -> [String] {
        fileNames.filter { $0.hasSuffix(".litertlm") && $0.contains("coreai") == (kind == .litertNeuralEngine) }
            .map { String($0.dropLast(".litertlm".count)) }.sorted()
    }

    public func isInstalled() -> Bool {
        LiteRTInstaller.isInstalled
            && (kind == .litert || (kind.macProblem() == nil && LiteRTInstaller.isNeuralEngineInstalled))
    }

    // MARK: Server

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

    private func startIfNeeded() async throws {
        if let process = lock.withLock({ process }), process.isRunning, await isHealthy() { return }
        stopServer()
        guard isInstalled() else { throw RunnerError.notInstalled(runner: kind.displayName) }
        for folder in [Self.modelsDirectory, Self.cacheDirectory] {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let script = Self.directory.appendingPathComponent("beluga-litert-server.py")
        try LiteRTServer.script.write(to: script, atomically: true, encoding: .utf8)

        let port = LlamaCppRunner.freePort() ?? 18_932
        let new = Process()
        new.executableURL = LiteRTInstaller.python
        // -s and -E: ignore the user's own Python packages and settings.
        new.arguments = ["-s", "-E", script.path, Self.modelsDirectory.path, Self.cacheDirectory.path, String(port), LiteRTInstaller.library.path]
            + (kind == .litertNeuralEngine ? [LiteRTInstaller.neuralEngine.path] : [])
        new.standardOutput = FileHandle.nullDevice
        new.standardError = FileHandle.nullDevice
        do {
            try new.run()
        } catch {
            throw RunnerError.failedToStart(runner: kind.displayName, detail: error.localizedDescription)
        }
        lock.withLock {
            process = new
            client = OpenAICompatibleClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!, runnerName: kind.displayName)
        }
        for _ in 0..<60 {
            try await Task.sleep(nanoseconds: 250_000_000)
            if !new.isRunning { break }
            if await isHealthy() { return }
        }
        stopServer()
        throw RunnerError.failedToStart(runner: kind.displayName, detail: "The LiteRT server stopped while starting.")
    }

    private func isHealthy() async -> Bool {
        var request = URLRequest(url: client.baseURL.appendingPathComponent("health"))
        request.timeoutInterval = 1
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// The server also stops by itself when Beluga is gone.
    private func stopServer() {
        let running: Process? = lock.withLock {
            defer { process = nil }
            return process
        }
        if let running, running.isRunning { running.terminate() }
    }

    public func shutdown() { stopServer() }

    // MARK: Models

    public func listModels() async throws -> [RunnerModel] {
        let names = (try? fileManager.contentsOfDirectory(atPath: Self.modelsDirectory.path)) ?? []
        return modelIDs(fileNames: names).map { id in
            let size = (try? fileManager.attributesOfItem(atPath: Self.modelFile(id).path)[.size] as? Int64) ?? 0
            return RunnerModel(id: id, size: size, capabilities: [.chat])
        }
    }

    public func download(_ model: CatalogModel, progress: @escaping (TransferProgress) -> Void) async throws {
        guard let file = model.files.first, let url = model.downloadURL(for: file) else {
            throw RunnerError.downloadFailed("\(model.displayName) has no LiteRT download.")
        }
        try fileManager.createDirectory(at: Self.modelsDirectory, withIntermediateDirectories: true)
        let downloaded = try await FileDownloader.download(url) { fraction in
            progress(TransferProgress(fraction: fraction, status: "Downloading \(model.displayName)"))
        }
        let target = Self.modelFile(model.id)
        try? fileManager.removeItem(at: target)
        try fileManager.moveItem(at: downloaded, to: target)
    }

    public func canDelete(modelID: String) -> Bool { fileManager.fileExists(atPath: Self.modelFile(modelID).path) }

    public func delete(modelID: String) async throws {
        // The server may have it open. The next use starts it again.
        stopServer()
        do {
            try fileManager.removeItem(at: Self.modelFile(modelID))
        } catch {
            throw RunnerError.deleteFailed(error.localizedDescription)
        }
        // Its compiled copy, which can be as big as the model.
        for name in (try? fileManager.contentsOfDirectory(atPath: Self.cacheDirectory.path)) ?? [] where name.hasPrefix(modelID + ".litertlm") {
            try? fileManager.removeItem(at: Self.cacheDirectory.appendingPathComponent(name))
        }
    }
}

// MARK: - LiteRT installer

/// Installs LiteRT with a Python of its own, so users need neither Python nor
/// Homebrew. Both versions are pinned and checked, because LiteRT changes often.
enum LiteRTInstaller {
    static let version = "0.21.0"

    struct Package {
        let url: URL
        let sha256: String
    }

    static let pythonPackage = Package(
        url: URL(string: "https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.13.18%2B20261215-aarch64-apple-darwin-install_only_stripped.tar.gz")!,
        sha256: "d48c41b0e03bb060c3a87e18b00e4b1947671fb0286fa6c9066e1637f40c82c8"
    )
    static let libraryPackage = Package(
        url: URL(string: "https://files.pythonhosted.org/packages/e8/82/0907a6286c28d78461be48517e27cec8b5537dbc84b43ff01793a8745b13/litert_lm_api-0.21.0-py3-none-macosx_12_0_arm64.whl")!,
        sha256: "dea8e951c0d3ee071b5699d28b21d3029b100bb5096340984e8250f2d5c05a42"
    )

    /// The part of LiteRT that talks to Apple's Core AI. Google ships it inside
    /// a 598 MB archive of every platform's parts, so only its bytes are fetched.
    static let neuralEnginePackage = Package(
        url: URL(string: "https://storage.googleapis.com/litert/binaries/2.5.0/litert_prebuilts.zip")!,
        sha256: "5bec59873fe750044e40c62d9027736a4f257bbfa284e00167c4871bd7bfc075"
    )
    static let neuralEngineBytes = 325_244_326...325_598_953

    static var folder: URL { LiteRTRunner.directory.appendingPathComponent(version, isDirectory: true) }
    static var python: URL { folder.appendingPathComponent("python/bin/python3") }
    static var library: URL { folder.appendingPathComponent("library", isDirectory: true) }

    /// The folder LiteRT looks in for the Neural Engine part.
    static var neuralEngine: URL { folder.appendingPathComponent("neural-engine", isDirectory: true) }
    static var neuralEngineLibrary: URL { neuralEngine.appendingPathComponent("libLiteRtDispatch_AppleCoreAI.dylib") }

    static var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: python.path)
            && FileManager.default.fileExists(atPath: library.appendingPathComponent("litert_lm").path)
    }
    static var isNeuralEngineInstalled: Bool { FileManager.default.fileExists(atPath: neuralEngineLibrary.path) }

    /// Installs what is missing: LiteRT itself, and its Neural Engine part if asked for.
    static func install(neuralEngine: Bool, progress: @escaping (TransferProgress) -> Void) async throws {
        guard LlamaCppInstaller.isArm64 else {
            throw RunnerError.downloadFailed("LiteRT needs a Mac with Apple silicon.")
        }
        if !isInstalled { try await installLiteRT(progress: progress) }
        if neuralEngine, !isNeuralEngineInstalled { try await installNeuralEngine(progress: progress) }
    }

    private static func installNeuralEngine(progress: @escaping (TransferProgress) -> Void) async throws {
        progress(TransferProgress(fraction: nil, status: "Downloading the Neural Engine part"))
        var request = URLRequest(url: neuralEnginePackage.url)
        request.setValue("bytes=\(neuralEngineBytes.lowerBound)-\(neuralEngineBytes.upperBound)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        // Anything but 206 is an error, or the whole archive.
        guard (response as? HTTPURLResponse)?.statusCode == 206 else {
            bytes.task.cancel()
            throw RunnerError.downloadFailed("Google's server did not send the Neural Engine part.")
        }
        var packed = Data()
        for try await byte in bytes { packed.append(byte) }
        // Zip files hold plain deflate, which is what Apple calls zlib.
        guard let data = try? (packed as NSData).decompressed(using: .zlib) as Data, isExpected(data, neuralEnginePackage) else {
            throw RunnerError.downloadFailed("The file is not the one Beluga expects. Try again.")
        }
        try FileManager.default.createDirectory(at: neuralEngine, withIntermediateDirectories: true)
        try data.write(to: neuralEngineLibrary, options: .atomic)
    }

    private static func installLiteRT(progress: @escaping (TransferProgress) -> Void) async throws {
        let fileManager = FileManager.default
        let python = try await fetch(pythonPackage, status: "Downloading Python for LiteRT", progress: progress)
        defer { try? fileManager.removeItem(at: python) }
        let wheel = try await fetch(libraryPackage, status: "Downloading LiteRT \(version)", progress: progress)
        defer { try? fileManager.removeItem(at: wheel) }
        progress(TransferProgress(fraction: 1, status: "Unpacking"))

        // Unpacked beside its place and moved in one go: never half installed.
        let partial = LiteRTRunner.directory.appendingPathComponent(version + ".partial", isDirectory: true)
        try? fileManager.removeItem(at: partial)
        let partialLibrary = partial.appendingPathComponent("library", isDirectory: true)
        try fileManager.createDirectory(at: partialLibrary, withIntermediateDirectories: true)
        try LlamaCppInstaller.run("/usr/bin/tar", ["-xzf", python.path, "-C", partial.path])
        // A Python wheel is a zip file.
        try LlamaCppInstaller.run("/usr/bin/ditto", ["-x", "-k", wheel.path, partialLibrary.path])
        try? fileManager.removeItem(at: folder)
        try fileManager.moveItem(at: partial, to: folder)
    }

    private static func fetch(_ package: Package, status: String, progress: @escaping (TransferProgress) -> Void) async throws -> URL {
        let file = try await FileDownloader.download(package.url) { fraction in
            progress(TransferProgress(fraction: fraction, status: status))
        }
        guard isExpected(try Data(contentsOf: file), package) else {
            try? FileManager.default.removeItem(at: file)
            throw RunnerError.downloadFailed("The file is not the one Beluga expects. Try again.")
        }
        return file
    }

    private static func isExpected(_ data: Data, _ package: Package) -> Bool {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == package.sha256
    }
}
