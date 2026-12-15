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

## Run it in Xcode

You need Xcode 15+ (macOS 14 Sonoma or later) and Node.js (`brew install node`).

1. Open `apple/OpenDex.xcodeproj` (double-click it, or `pnpm mac` from the repo).
2. Press **Run** (⌘R).

That's it. The first build installs the JavaScript dependencies and builds the
agent host for you (the "Build agent host" step); later builds are quick. No
Apple developer account is needed: the app is signed to run locally.

If the build says Node.js wasn't found, install it and press Run again.

### Other ways to build

- Signed, self-contained `.app` with its own Node runtime (to copy to another
  Mac): `apple/scripts/build-app.sh` → `apple/build/OpenDex.app`. Set
  `SIGN_IDENTITY` to sign with a Developer ID.
- Command line, text only (a bare binary has no Info.plist, so macOS blocks the
  microphone): `pnpm build:host`, then `cd apple && swift run`.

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
