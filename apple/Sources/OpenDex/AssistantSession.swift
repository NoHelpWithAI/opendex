import AppKit
import Foundation
import Observation

/// The voice session: owns the agent host, conversation history, speech in/out
/// and the status every view renders. The native counterpart of the renderer's
/// `useDex` (pipeline mode: listen → agent turn → speak).
@MainActor
@Observable
final class AssistantSession {
    enum Status: String { case starting, idle, listening, thinking, speaking, offline }

    private(set) var status: Status = .starting
    private(set) var transcript: [TranscriptLine] = []
    private(set) var partialHeard = ""
    private(set) var activity: String?
    private(set) var hostError: String?
    private(set) var config: HostConfig?
    private(set) var secretsPresent: [String: Bool] = [:]
    private(set) var skills: [SkillMeta] = []
    var permissionPrompt: PermissionPrompt?

    @ObservationIgnored private let host = AgentHost()
    @ObservationIgnored private let speech = SpeechOutput()
    @ObservationIgnored private let input = SpeechInput()
    @ObservationIgnored private var history: [Any] = []
    @ObservationIgnored private var currentRequest: String?
    @ObservationIgnored private var sentences = SentenceBuffer()
    @ObservationIgnored private var permissionAnswer: CheckedContinuation<PermissionDecision, Never>?
    @ObservationIgnored private var restarts = 0

    var needsKey: Bool {
        guard let provider = config.flatMap({ Provider(rawValue: $0.llm.provider) }) else { return false }
        return secretsPresent[provider.secret.rawValue] != true
    }

    // MARK: Startup

    func start() {
        host.onEvent = { [weak self] name, data in self?.handleEvent(name, data) }
        host.onRequest = { [weak self] method, params in
            guard let self else { throw AgentHost.HostError.notRunning }
            return try await self.handleHostRequest(method, params)
        }
        host.onExit = { [weak self] status in self?.hostExited(status) }
        speech.synthesize = { [weak self] text in
            guard let self else { throw AgentHost.HostError.notRunning }
            let result = try await self.host.request("tts.synthesize", ["text": text])
            guard let b64 = (result as? [String: Any])?["audio"] as? String,
                  let data = Data(base64Encoded: b64) else { throw AgentHost.HostError.badResponse("tts.synthesize") }
            return data
        }
        speech.onError = { [weak self] message in self?.append(.error, message) }
        input.onPartial = { [weak self] text in self?.partialHeard = text }
        launchHost()
    }

    func shutdown() {
        host.onExit = nil
        host.stop()
    }

    private func launchHost() {
        status = .starting
        do {
            try host.start()
        } catch {
            hostError = error.localizedDescription
            status = .offline
            return
        }
        Task {
            do {
                let hello = try await host.call("hello", as: HostHello.self)
                guard hello.protocolVersion == AgentHost.protocolVersion else {
                    throw AgentHost.HostError.remote("Agent host speaks protocol \(hello.protocolVersion); this app expects \(AgentHost.protocolVersion). Rebuild with `pnpm build:host`.")
                }
                skills = hello.skills
                apply(try await host.call("secrets.set", Keychain.all(), as: ConfigSnapshot.self))
                hostError = nil
                restarts = 0
                status = .idle
            } catch {
                hostError = error.localizedDescription
                status = .offline
            }
        }
    }

    private func hostExited(_ code: Int32) {
        abortTurn(reason: nil)
        guard restarts < 3 else {
            hostError = "The agent host keeps exiting (status \(code)). See Console for its log."
            status = .offline
            return
        }
        restarts += 1
        launchHost()
    }

    private func apply(_ snapshot: ConfigSnapshot) {
        config = snapshot.config
        secretsPresent = snapshot.secrets
        speech.engine = snapshot.config.tts.engine == "elevenlabs" ? .elevenlabs : .system
    }

    // MARK: Turns

    /// Push-to-talk: start listening, or stop and send what was heard.
    func pushToTalk() {
        switch status {
        case .listening:
            input.finish()
        case .thinking, .speaking:
            interrupt()
            listen()
        case .idle:
            listen()
        case .starting, .offline:
            NSSound.beep()
        }
    }

    private func listen() {
        status = .listening
        partialHeard = ""
        Task {
            do {
                let heard = try await input.listen()
                partialHeard = ""
                let text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { status = .idle } else { submit(text) }
            } catch is CancellationError {
                if status == .listening { status = .idle }
            } catch {
                partialHeard = ""
                append(.error, error.localizedDescription)
                status = .idle
            }
        }
    }

    /// Run one agent turn for typed or spoken text.
    func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, host.isRunning else { return }
        if status == .thinking || status == .speaking { interrupt() }

        let requestId = UUID().uuidString
        currentRequest = requestId
        sentences = SentenceBuffer()
        history.append(["role": "user", "content": trimmed])
        append(.user, trimmed)
        append(.assistant, "")
        status = .thinking

        Task {
            do {
                let result = try await host.request("chat.start", [
                    "requestId": requestId,
                    "mode": "command",
                    "messages": history,
                ])
                guard currentRequest == requestId else { return }
                if let messages = (result as? [String: Any])?["messages"] as? [Any] {
                    history.append(contentsOf: messages)
                }
                if let rest = sentences.flush() { speech.enqueue(rest) }
                currentRequest = nil
                activity = nil
                await finishSpeaking()
            } catch {
                guard currentRequest == requestId else { return }
                currentRequest = nil
                append(.error, error.localizedDescription)
                status = .idle
            }
        }
    }

    private func finishSpeaking() async {
        if speech.isSpeaking { status = .speaking }
        await speech.waitUntilDone()
        if status == .speaking || status == .thinking { status = .idle }
    }

    /// Stop the reply in flight (model, tools and voice) and go back to idle.
    func interrupt() {
        abortTurn(reason: nil)
        if input.isListening { input.cancel() }
        status = host.isRunning ? .idle : .offline
    }

    private func abortTurn(reason: String?) {
        if let id = currentRequest {
            currentRequest = nil
            Task { _ = try? await host.request("chat.cancel", ["requestId": id]) }
        }
        speech.stop()
        activity = nil
        if let answer = permissionAnswer {
            permissionAnswer = nil
            permissionPrompt = nil
            answer.resume(returning: .deny)
        }
        if let reason { append(.error, reason) }
    }

    func clearConversation() {
        interrupt()
        history.removeAll()
        transcript.removeAll()
    }

    // MARK: Host traffic

    private func handleEvent(_ name: String, _ data: [String: Any]) {
        guard let requestId = data["requestId"] as? String else { return }
        guard requestId == currentRequest else { return }
        switch name {
        case "chat.delta":
            let text = data["text"] as? String ?? ""
            appendToAssistant(text)
            for sentence in sentences.push(text) { speech.enqueue(sentence) }
            if speech.isSpeaking { status = .speaking }
        case "chat.tool":
            let tool = data["toolName"] as? String ?? "tool"
            activity = "Using \(tool)…"
            append(.tool, "→ \(tool) \(JSON.string(data["input"]))")
        case "chat.toolResult":
            activity = nil
        default:
            break
        }
    }

    private func handleHostRequest(_ method: String, _ params: [String: Any]) async throws -> Any {
        switch method {
        case "permission.request":
            let prompt = PermissionPrompt(
                id: params["id"] as? String ?? UUID().uuidString,
                skillId: params["skillId"] as? String ?? "",
                label: params["label"] as? String ?? "A skill",
                detail: params["detail"] as? String ?? ""
            )
            NSApp.activate(ignoringOtherApps: true)
            let decision = await withCheckedContinuation { cont in
                permissionAnswer?.resume(returning: .deny) // only one prompt at a time
                permissionAnswer = cont
                permissionPrompt = prompt
            }
            return ["decision": decision.rawValue]
        case "desktop.openExternal":
            guard let s = params["url"] as? String, let url = URL(string: s) else {
                throw AgentHost.HostError.remote("Invalid URL.")
            }
            NSWorkspace.shared.open(url)
            return ["ok": true]
        case "desktop.openPath":
            let path = (params["path"] as? String ?? "") as NSString
            let url = URL(fileURLWithPath: path.expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else { return ["error": "No such file or folder: \(url.path)"] }
            return ["error": NSWorkspace.shared.open(url) ? "" : "Couldn't open \(url.path)."]
        default:
            throw AgentHost.HostError.remote("The app doesn't handle \(method).")
        }
    }

    func answerPermission(_ decision: PermissionDecision) {
        let answer = permissionAnswer
        permissionAnswer = nil
        permissionPrompt = nil
        answer?.resume(returning: decision)
    }

    // MARK: Settings

    func updateConfig(_ patch: [String: Any]) {
        Task {
            do { apply(try await host.call("config.update", patch, as: ConfigSnapshot.self)) }
            catch { append(.error, error.localizedDescription) }
        }
    }

    func saveSecret(_ secret: Secret, _ value: String) {
        Keychain.set(secret, value)
        Task {
            do { apply(try await host.call("secrets.set", [secret.rawValue: value], as: ConfigSnapshot.self)) }
            catch { append(.error, error.localizedDescription) }
        }
    }

    func isSkillEnabled(_ skill: SkillMeta) -> Bool {
        let flag = config?.skills.enabled[skill.id]
        return skill.optIn == true ? flag == true : flag != false
    }

    func setSkill(_ skill: SkillMeta, enabled: Bool) {
        updateConfig(["skills": ["enabled": [skill.id: enabled]]])
    }

    func setPermission(_ skill: SkillMeta, _ value: String) {
        updateConfig(["skills": ["permissions": [skill.id: value]]])
    }

    func restartHost() {
        restarts = 0
        host.onExit = nil
        host.stop()
        host.onExit = { [weak self] status in self?.hostExited(status) }
        launchHost()
    }

    // MARK: Transcript

    private func append(_ role: TranscriptLine.Role, _ text: String) {
        transcript.append(TranscriptLine(role: role, text: text))
    }

    private func appendToAssistant(_ text: String) {
        if let i = transcript.lastIndex(where: { $0.role == .assistant }) {
            transcript[i].text += text
        } else {
            append(.assistant, text)
        }
    }
}
