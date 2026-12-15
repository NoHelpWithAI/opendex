# OpenDex for macOS (native Swift)

A native SwiftUI/AppKit shell for OpenDex. The agent itself (model routing,
skills, permission gate, ElevenLabs TTS, OpenAI STT) still runs in TypeScript, as
a headless **agent host** the app launches as a child process and talks to over
stdio. Native code owns everything the user touches: windows, menu bar, global
hotkeys, microphone, speech recognition, speech playback, Keychain, opening
URLs and files.

```
┌──────────── OpenDex.app (Swift) ────────────┐        ┌──── agent host (Node) ────┐
│ SwiftUI windows · menu bar · ⌘⇧Space / ⌘Esc │  JSON  │ streamText loop · skills   │
│ Apple Speech (STT) · AVSpeech / AVAudio     │ ◀────▶ │ permission gate · TTS/STT  │
│ Keychain secrets · NSWorkspace              │ stdio  │ config.json                │
└─────────────────────────────────────────────┘        └────────────────────────────┘
```

The wire protocol is `src/contracts/host-protocol.ts`; its Swift mirror is
`Sources/OpenDex/HostModels.swift` + `AgentHost.swift`.

## Requirements

- macOS 14 Sonoma or later
- Xcode 15+ (or the Command Line Tools with Swift 5.9+)
- Node 20+ and pnpm, for building the agent host

## Run it

From the repo root:

```bash
pnpm install
```

```bash
pnpm build:host
```

Text-only development run (no microphone):

```bash
cd apple && swift run
```

Full app with voice input. A bare `swift run` binary has no Info.plist, so macOS
refuses microphone and speech-recognition access; the bundled app has the
usage strings:

```bash
apple/scripts/build-app.sh
```

```bash
open apple/build/OpenDex.app
```

The bundle script downloads an official Node build once (Homebrew's `node` isn't
portable), signs ad-hoc, and puts the result in `apple/build/`. Set
`SIGN_IDENTITY` to sign with a Developer ID.

Open Xcode on `apple/Package.swift` if you prefer an IDE.

## First launch

1. Settings (⌘,) → API keys: add the key for your model provider. Keys go to the
   login Keychain under `io.opendex.mac.secrets`.
2. Settings → Model: pick the provider and model id.
3. Press ⌘⇧Space (anywhere) or click the orb, and speak. ⌘Esc stops a reply.

Preferences are shared with the Electron app (`~/Library/Application
Support/OpenDex/config.json`). API keys are not: Electron's are encrypted by
Electron's `safeStorage`, so enter them again once.

## What is ported

| Area | Native app | Notes |
|---|---|---|
| Agent turns, tool calls, skills | ✅ via agent host | clock, weather, web search, open |
| Permission prompts | ✅ sheet | Allow once / Always / Deny / Never, saved to config |
| Speech input | ✅ Apple Speech | push-to-talk; replaces Web Speech / Vosk / Whisper |
| Speech output | ✅ | System voice or ElevenLabs, streamed sentence by sentence |
| Hotkeys | ✅ | ⌘⇧Space talk, ⌘Esc stop |
| Menu bar, hide-to-menu-bar | ✅ | |
| Keychain secrets | ✅ | |
| Wake word, barge-in | ⏳ | next: SFSpeechRecognizer keyword spotting |
| Computer use (screen + input) | ⏳ | ScreenCaptureKit + CGEvent, exposed to the host like `desktop.*` |
| Realtime voice mode | ⏳ | WebSocket stays in the host; audio over the pipe |
| Notch bar, overlay HUD | ⏳ | NSPanel; much simpler natively than in Electron |
| Themes, onboarding | ⏳ | |
| Apple on-device model | ⏳ | Foundation Models framework, called from Swift |

Until those land, the Electron app in `src/` remains the full-featured build.
