import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            ModelSettings().tabItem { Label("Model", systemImage: "cpu") }
            VoiceSettings().tabItem { Label("Voice", systemImage: "waveform") }
            SkillSettings().tabItem { Label("Skills", systemImage: "puzzlepiece.extension") }
            KeySettings().tabItem { Label("API keys", systemImage: "key") }
        }
        .frame(width: 520, height: 380)
    }
}

private struct ModelSettings: View {
    @Environment(AssistantSession.self) private var session
    @State private var model = ""

    var body: some View {
        Form {
            Picker("Provider", selection: Binding(
                get: { session.config?.llm.provider ?? Provider.gateway.rawValue },
                set: { session.updateConfig(["llm": ["provider": $0]]) }
            )) {
                ForEach(Provider.allCases) { Text($0.label).tag($0.rawValue) }
            }
            TextField("Model", text: $model, prompt: Text(currentProvider.modelHint))
                .onSubmit { session.updateConfig(["llm": ["model": model]]) }
            Text("Press Return to save. Uses the \(currentProvider.secret.label) key.")
                .font(.footnote).foregroundStyle(.secondary)
            TextField("Assistant name", text: Binding(
                get: { session.config?.assistant.name ?? "" },
                set: { session.updateConfig(["assistant": ["name": $0]]) }
            ))
        }
        .formStyle(.grouped)
        .onAppear { model = session.config?.llm.model ?? "" }
        .onChange(of: session.config?.llm.model) { model = session.config?.llm.model ?? "" }
    }

    private var currentProvider: Provider {
        Provider(rawValue: session.config?.llm.provider ?? "") ?? .gateway
    }
}

private struct VoiceSettings: View {
    @Environment(AssistantSession.self) private var session

    var body: some View {
        Form {
            Picker("Speech output", selection: Binding(
                get: { session.config?.tts.engine ?? "system" },
                set: { session.updateConfig(["tts": ["engine": $0]]) }
            )) {
                Text("System voice (free, offline)").tag("system")
                Text("ElevenLabs (needs key)").tag("elevenlabs")
            }
            LabeledContent("Speech input", value: "Apple Speech, on-device when available")
            LabeledContent("Push to talk", value: "⌘⇧Space")
            LabeledContent("Stop", value: "⌘Esc")
        }
        .formStyle(.grouped)
    }
}

private struct SkillSettings: View {
    @Environment(AssistantSession.self) private var session

    var body: some View {
        Form {
            ForEach(session.skills) { skill in
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: Binding(
                        get: { session.isSkillEnabled(skill) },
                        set: { session.setSkill(skill, enabled: $0) }
                    )) {
                        VStack(alignment: .leading) {
                            Text(skill.label)
                            Text(skill.description).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if skill.sensitive {
                        Picker("Permission", selection: Binding(
                            get: { session.config?.skills.permissions[skill.id] ?? "ask" },
                            set: { session.setPermission(skill, $0) }
                        )) {
                            Text("Ask").tag("ask")
                            Text("Always").tag("always")
                            Text("Never").tag("never")
                        }
                        .pickerStyle(.segmented)
                    }
                }
            }
            if session.skills.isEmpty {
                Text("Skills appear once the agent host is running.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct KeySettings: View {
    @Environment(AssistantSession.self) private var session
    @State private var drafts: [Secret: String] = [:]

    var body: some View {
        Form {
            ForEach(Secret.allCases) { secret in
                HStack {
                    SecureField(secret.label, text: Binding(
                        get: { drafts[secret] ?? "" },
                        set: { drafts[secret] = $0 }
                    ), prompt: Text(session.secretsPresent[secret.rawValue] == true ? "Saved — paste to replace" : "Not set"))
                    Button("Save") {
                        session.saveSecret(secret, drafts[secret] ?? "")
                        drafts[secret] = ""
                    }
                    .disabled((drafts[secret] ?? "").isEmpty)
                    if session.secretsPresent[secret.rawValue] == true {
                        Button("Remove", role: .destructive) { session.saveSecret(secret, "") }
                    }
                }
            }
            Text("Keys are stored in your login Keychain and handed to the agent in memory only.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}
