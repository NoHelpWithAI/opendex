import Foundation

// Swift mirror of the parts of src/contracts that the app reads. The host always
// sends the full merged config, so these are strict subsets: unknown keys are
// ignored by JSONDecoder. Keep in step with src/contracts/{schema,host-protocol}.ts.

struct HostHello: Decodable {
    let protocolVersion: Int
    let version: String
    let skills: [SkillMeta]

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case version, skills
    }
}

struct SkillMeta: Decodable, Identifiable, Hashable {
    let id: String
    let label: String
    let description: String
    let sensitive: Bool
    let optIn: Bool?
}

struct ConfigSnapshot: Decodable {
    let config: HostConfig
    let secrets: [String: Bool]
}

struct HostConfig: Decodable {
    struct Assistant: Decodable { let name: String; let wakeWord: String }
    struct LLM: Decodable { let provider: String; let model: String }
    struct TTS: Decodable {
        struct ElevenLabs: Decodable { let voiceId: String; let modelId: String }
        let engine: String
        let elevenLabs: ElevenLabs
    }
    struct Skills: Decodable {
        let enabled: [String: Bool]
        let permissions: [String: String]
    }

    let assistant: Assistant
    let llm: LLM
    let tts: TTS
    let skills: Skills
}

/// The secrets the host understands (SecretName in schema.ts). Values live in the
/// Keychain and are pushed to the host with `secrets.set`.
enum Secret: String, CaseIterable, Identifiable {
    case gateway = "AI_GATEWAY_API_KEY"
    case openai = "OPENAI_API_KEY"
    case anthropic = "ANTHROPIC_API_KEY"
    case xai = "XAI_API_KEY"
    case elevenlabs = "ELEVENLABS_API_KEY"
    case tavily = "TAVILY_API_KEY"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gateway: return "Vercel AI Gateway"
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .xai: return "xAI"
        case .elevenlabs: return "ElevenLabs (voice)"
        case .tavily: return "Tavily (web search)"
        }
    }
}

/// Chat providers the host can route (LlmProvider in schema.ts). Apple's
/// on-device model is not offered here yet: the host's Apple path is a native
/// Node module; the Swift app will call Foundation Models directly instead.
enum Provider: String, CaseIterable, Identifiable {
    case gateway, openai, anthropic, xai

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gateway: return "Vercel AI Gateway (any model, one key)"
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .xai: return "xAI"
        }
    }

    var secret: Secret {
        switch self {
        case .gateway: return .gateway
        case .openai: return .openai
        case .anthropic: return .anthropic
        case .xai: return .xai
        }
    }

    var modelHint: String {
        switch self {
        case .gateway: return "e.g. anthropic/claude-sonnet-4-6"
        case .openai: return "e.g. gpt-5"
        case .anthropic: return "e.g. claude-sonnet-4-6"
        case .xai: return "e.g. grok-4"
        }
    }
}

/// One line in the visible conversation.
struct TranscriptLine: Identifiable, Equatable {
    enum Role { case user, assistant, tool, error }
    let id = UUID()
    let role: Role
    var text: String
}

/// A sensitive-tool prompt waiting for the user (PermissionRequestPayload).
struct PermissionPrompt: Identifiable {
    let id: String
    let skillId: String
    let label: String
    let detail: String
}

/// PermissionDecision in channels.ts.
enum PermissionDecision: String {
    case allowOnce = "allow_once"
    case always
    case deny
    case never
}
