import SwiftUI

struct MainView: View {
    @Environment(AssistantSession.self) private var session
    @State private var draft = ""
    @FocusState private var composerFocused: Bool

    var body: some View {
        @Bindable var session = session
        VStack(spacing: 0) {
            header
            Divider()
            if let error = session.hostError {
                Banner(text: error, tint: .red, action: ("Retry", session.restartHost))
            } else if session.needsKey {
                Banner(text: "Add an API key for your model provider in Settings (⌘,).", tint: .orange, action: nil)
            }
            TranscriptView(lines: session.transcript, partial: session.partialHeard)
            Divider()
            composer
        }
        .sheet(item: $session.permissionPrompt) { prompt in
            PermissionSheet(prompt: prompt) { session.answerPermission($0) }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            StatusOrb(status: session.status)
                .frame(width: 44, height: 44)
                .onTapGesture { session.pushToTalk() }
                .accessibilityLabel("Talk")
                .accessibilityAddTraits(.isButton)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.config?.assistant.name ?? "OpenDex").font(.headline)
                Text(session.activity ?? statusText).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if session.status == .thinking || session.status == .speaking {
                Button("Stop", systemImage: "stop.fill") { session.interrupt() }
                    .keyboardShortcut(.escape, modifiers: .command)
            }
            Menu {
                Button("Clear conversation") { session.clearConversation() }
                Button("Restart agent host") { session.restartHost() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .padding(16)
    }

    private var statusText: String {
        switch session.status {
        case .starting: return "Starting the agent…"
        case .idle: return "Press ⌘⇧Space or click the orb to talk"
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking…"
        case .offline: return "Agent offline"
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            TextField("Type a command…", text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($composerFocused)
                .onSubmit(send)
            Button(action: session.pushToTalk) {
                Image(systemName: session.status == .listening ? "mic.fill" : "mic")
                    .frame(width: 20, height: 20)
            }
            .help("Push to talk (⌘⇧Space)")
            .accessibilityLabel("Push to talk")
            Button("Send", action: send)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(12)
        .onAppear { composerFocused = true }
    }

    private func send() {
        session.submit(draft)
        draft = ""
    }
}

private struct Banner: View {
    let text: String
    let tint: Color
    let action: (String, () -> Void)?

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(tint)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let action { Button(action.0, action: action.1) }
        }
        .padding(10)
        .background(tint.opacity(0.12))
    }
}

struct StatusOrb: View {
    let status: AssistantSession.Status

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animated)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let pulse = animated ? 0.12 * (1 + sin(t * speed)) : 0
            Circle()
                .fill(color.gradient)
                .scaleEffect(0.82 + pulse)
                .overlay(Circle().stroke(color.opacity(0.35), lineWidth: 3))
        }
    }

    private var animated: Bool { status == .listening || status == .thinking || status == .speaking }
    private var speed: Double { status == .thinking ? 3 : 7 }

    private var color: Color {
        switch status {
        case .idle: return .blue
        case .listening: return .green
        case .thinking: return .purple
        case .speaking: return .teal
        case .starting: return .gray
        case .offline: return .red
        }
    }
}

private struct TranscriptView: View {
    let lines: [TranscriptLine]
    let partial: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(lines) { line in
                        row(line).id(line.id)
                    }
                    if !partial.isEmpty {
                        Text(partial).foregroundStyle(.secondary).italic().id("partial")
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .onChange(of: lines) {
                if let last = lines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }

    @ViewBuilder
    private func row(_ line: TranscriptLine) -> some View {
        switch line.role {
        case .user:
            Text(line.text).fontWeight(.semibold)
        case .assistant:
            Text(line.text.isEmpty ? "…" : line.text)
        case .tool:
            Text(line.text).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
        case .error:
            Label(line.text, systemImage: "exclamationmark.circle").foregroundStyle(.red)
        }
    }
}

struct PermissionSheet: View {
    let prompt: PermissionPrompt
    let answer: (PermissionDecision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("\(prompt.label) wants to act", systemImage: "hand.raised.fill").font(.title3.bold())
            Text(prompt.detail).font(.body.monospaced()).textSelection(.enabled)
            Text("“Allow once” covers the rest of this command.").font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("Never") { answer(.never) }
                Button("Deny") { answer(.deny) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Always allow") { answer(.always) }
                Button("Allow once") { answer(.allowOnce) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
