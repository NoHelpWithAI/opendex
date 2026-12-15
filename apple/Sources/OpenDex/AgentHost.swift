import Foundation

/// Spawns the headless TypeScript agent host and speaks its newline-delimited
/// JSON protocol (src/contracts/host-protocol.ts) over stdin/stdout. Both sides
/// can send requests: the app calls `chat.start`, `config.update`, …; the host
/// calls back for `permission.request` and `desktop.*` mid-turn.
final class AgentHost: @unchecked Sendable {
    static let protocolVersion = 1

    enum HostError: LocalizedError {
        case notRunning
        case remote(String)
        case badResponse(String)
        case missingRuntime(String)

        var errorDescription: String? {
            switch self {
            case .notRunning: return "The agent host is not running."
            case .remote(let message): return message
            case .badResponse(let method): return "Unexpected response to \(method)."
            case .missingRuntime(let detail): return detail
            }
        }
    }

    /// Host → app notifications (`chat.delta`, `chat.tool`, …). Called on main.
    var onEvent: ((_ event: String, _ data: [String: Any]) -> Void)?
    /// Host → app requests. Called on main; return a JSON-serializable result.
    var onRequest: ((_ method: String, _ params: [String: Any]) async throws -> Any)?
    /// The host process ended. Called on main.
    var onExit: ((_ status: Int32) -> Void)?

    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var pending: [String: CheckedContinuation<Any, Error>] = [:]
    private let stateLock = NSLock()
    private let writeLock = NSLock()

    var isRunning: Bool { process?.isRunning ?? false }

    // MARK: Lifecycle

    func start() throws {
        let (node, script) = try Self.locateRuntime()
        let proc = Process()
        proc.executableURL = node
        proc.arguments = [script.path]
        var env = ProcessInfo.processInfo.environment
        env["NODE_ENV"] = env["NODE_ENV"] ?? "production"
        proc.environment = env

        let input = Pipe(), output = Pipe(), errors = Pipe()
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = errors

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.consume(data)
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            FileHandle.standardError.write(data) // host logs → our stderr / Console
        }
        proc.terminationHandler = { [weak self] p in
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            let status = p.terminationStatus
            DispatchQueue.main.async {
                // A process we already replaced (stop() → start()) is not news.
                guard let self, self.process === p else { return }
                self.process = nil
                self.stdin = nil
                self.failAllPending(HostError.notRunning)
                self.onExit?(status)
            }
        }

        stateLock.lock(); buffer.removeAll(); stateLock.unlock()
        try proc.run()
        process = proc
        stdin = input.fileHandleForWriting
    }

    func stop() {
        try? stdin?.close() // host exits when its stdin closes
        stdin = nil
        if let p = process, p.isRunning {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
        }
        process = nil
        failAllPending(HostError.notRunning)
    }

    /// Bundled app: Contents/Resources/{node, agent-host/host.mjs}.
    /// Development (`swift run` from apple/): ../out/host/host.mjs + a Node on disk.
    /// Overrides: OPENDEX_NODE, OPENDEX_HOST_SCRIPT.
    static func locateRuntime() throws -> (node: URL, script: URL) {
        let env = ProcessInfo.processInfo.environment
        let fm = FileManager.default
        let resources = Bundle.main.resourceURL
        // apple/Sources/OpenDex/AgentHost.swift → repo root (development builds).
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()

        let scriptCandidates: [URL] = [
            env["OPENDEX_HOST_SCRIPT"].map { URL(fileURLWithPath: $0) },
            resources?.appendingPathComponent("agent-host/host.mjs"),
            repoRoot.appendingPathComponent("out/host/host.mjs"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("../out/host/host.mjs").standardized,
        ].compactMap { $0 }
        guard let script = scriptCandidates.first(where: { fm.fileExists(atPath: $0.path) }) else {
            throw HostError.missingRuntime("Agent host not found. Build the app in Xcode once (it builds the host), or run `pnpm build:host` in the repo.")
        }

        // The Xcode build records which Node it built with (node-path.txt).
        let recordedNode = resources
            .flatMap { try? String(contentsOf: $0.appendingPathComponent("node-path.txt"), encoding: .utf8) }
            .map { URL(fileURLWithPath: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let nodeCandidates: [URL] = [
            env["OPENDEX_NODE"].map { URL(fileURLWithPath: $0) },
            resources?.appendingPathComponent("node"),
            recordedNode,
            URL(fileURLWithPath: "/opt/homebrew/bin/node"),
            URL(fileURLWithPath: "/usr/local/bin/node"),
        ].compactMap { $0 }
        guard let node = nodeCandidates.first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
            throw HostError.missingRuntime("Node.js not found. Install it (brew install node) and build again.")
        }
        return (node, script)
    }

    // MARK: Requests

    /// Send a request to the host and await its raw JSON result.
    func request(_ method: String, _ params: [String: Any]? = nil) async throws -> Any {
        guard isRunning else { throw HostError.notRunning }
        let id = UUID().uuidString
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Any, Error>) in
            stateLock.lock(); pending[id] = cont; stateLock.unlock()
            do {
                try send(["type": "request", "id": id, "method": method, "params": params ?? [String: Any]()])
            } catch {
                stateLock.lock(); let c = pending.removeValue(forKey: id); stateLock.unlock()
                c?.resume(throwing: error)
            }
        }
    }

    /// Typed request: decodes the result with JSONDecoder.
    func call<T: Decodable>(_ method: String, _ params: [String: Any]? = nil, as type: T.Type) async throws -> T {
        let raw = try await request(method, params)
        return try JSON.decode(T.self, from: raw)
    }

    // MARK: Wire

    private func send(_ object: [String: Any]) throws {
        guard let stdin else { throw HostError.notRunning }
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        writeLock.lock(); defer { writeLock.unlock() }
        try stdin.write(contentsOf: data)
    }

    private func consume(_ data: Data) {
        stateLock.lock()
        buffer.append(data)
        var lines: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer[buffer.startIndex..<nl])
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        stateLock.unlock()
        for line in lines where !line.isEmpty { handle(line: line) }
    }

    private func handle(line: Data) {
        guard let msg = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = msg["type"] as? String else {
            FileHandle.standardError.write("[app] dropped a malformed host line\n".data(using: .utf8)!)
            return
        }
        switch type {
        case "response":
            guard let id = msg["id"] as? String else { return }
            stateLock.lock(); let cont = pending.removeValue(forKey: id); stateLock.unlock()
            if let error = msg["error"] as? [String: Any] {
                cont?.resume(throwing: HostError.remote(error["message"] as? String ?? "Unknown host error."))
            } else {
                cont?.resume(returning: msg["result"] ?? NSNull())
            }
        case "event":
            let name = msg["event"] as? String ?? ""
            let payload = msg["data"] as? [String: Any] ?? [:]
            DispatchQueue.main.async { self.onEvent?(name, payload) }
        case "request":
            guard let id = msg["id"] as? String, let method = msg["method"] as? String else { return }
            let params = msg["params"] as? [String: Any] ?? [:]
            Task { @MainActor in
                do {
                    guard let handler = self.onRequest else { throw HostError.remote("No handler for \(method).") }
                    let result = try await handler(method, params)
                    try self.send(["type": "response", "id": id, "result": result])
                } catch {
                    try? self.send(["type": "response", "id": id, "error": ["message": error.localizedDescription]])
                }
            }
        default:
            break
        }
    }

    private func failAllPending(_ error: Error) {
        stateLock.lock()
        let all = pending.values
        pending.removeAll()
        stateLock.unlock()
        for cont in all { cont.resume(throwing: error) }
    }
}

/// Small helpers for moving between JSONSerialization values and Codable types.
enum JSON {
    static func decode<T: Decodable>(_ type: T.Type, from value: Any) throws -> T {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func string(_ value: Any?) -> String {
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
            return value.map { "\($0)" } ?? ""
        }
        return String(decoding: data, as: UTF8.self)
    }
}
