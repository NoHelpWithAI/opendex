// Wire contract between a native app shell (the Swift macOS app in apple/) and
// the headless agent host (src/host). One JSON object per line over the host's
// stdin/stdout; stderr is free-form logging. Both sides can send requests, so
// the host can ask the app for a permission decision or an OS action mid-turn.
//
// The Swift mirror of these types lives in apple/Sources/OpenDex/HostProtocol.swift.
// Change both together and bump HOST_PROTOCOL_VERSION.

import type { ChatMessage, PermissionDecision, PermissionRequestPayload } from "./channels";
import type { DeepPartial, OpenDexConfig, SecretName, SecretsPresence } from "./schema";
import type { SkillMeta } from "../skills/types";

export const HOST_PROTOCOL_VERSION = 1;

/** Ask the other side to do something; it answers with a HostResponse. */
export interface HostRequest {
  type: "request";
  id: string;
  method: string;
  params?: unknown;
}

export interface HostResponse {
  type: "response";
  id: string;
  result?: unknown;
  error?: { message: string };
}

/** Fire-and-forget notification (host → app only). */
export interface HostEvent {
  type: "event";
  event: string;
  data: unknown;
}

export type HostMessage = HostRequest | HostResponse | HostEvent;

// ── app → host requests ─────────────────────────────────────────────────────

export interface HostMethods {
  /** Handshake. The app checks `protocol` and reads the installed skills. */
  hello: { params: undefined; result: { protocol: number; version: string; skills: SkillMeta[] } };
  "config.get": { params: undefined; result: HostConfigSnapshot };
  "config.update": { params: DeepPartial<OpenDexConfig>; result: HostConfigSnapshot };
  /** Secrets live in the app's Keychain; the app pushes them at startup and on
   *  change. The host keeps them in memory only. Empty string clears one. */
  "secrets.set": { params: Partial<Record<SecretName, string>>; result: HostConfigSnapshot };
  /** Run one agent turn. Streams chat.* events tagged with `requestId`, then
   *  resolves with the new assistant/tool messages to append to history. */
  "chat.start": { params: ChatStartParams; result: { messages: ChatMessage[] } };
  "chat.cancel": { params: { requestId: string }; result: { ok: true } };
  /** ElevenLabs TTS for one sentence → base64 MP3. */
  "tts.synthesize": { params: { text: string }; result: { audio: string; mimeType: "audio/mpeg" } };
  /** Cloud STT (OpenAI) for a base64 WAV clip. */
  "stt.transcribe": { params: { wav: string }; result: { text: string } };
}

export interface ChatStartParams {
  requestId: string;
  messages: ChatMessage[];
  /** "briefing" = the greeting turn (no tools). */
  mode: "command" | "briefing";
}

export interface HostConfigSnapshot {
  config: OpenDexConfig;
  secrets: SecretsPresence;
}

// ── host → app requests ─────────────────────────────────────────────────────

export interface AppMethods {
  /** Show a sensitive-tool prompt; resolve with the user's decision. The host
   *  auto-denies after 120s. */
  "permission.request": { params: PermissionRequestPayload; result: { decision: PermissionDecision } };
  /** NSWorkspace.open for a URL. */
  "desktop.openExternal": { params: { url: string }; result: { ok: true } };
  /** NSWorkspace.open for a path; `error` is "" on success. */
  "desktop.openPath": { params: { path: string }; result: { error: string } };
}

// ── host → app events ───────────────────────────────────────────────────────

export interface HostEvents {
  /** The host is up and ready for `hello`. */
  ready: { protocol: number };
  "chat.delta": { requestId: string; text: string };
  "chat.tool": { requestId: string; toolCallId: string; toolName: string; input: unknown };
  "chat.toolResult": { requestId: string; toolCallId: string; toolName: string; output: unknown };
  /** Something the user may want to see (logged to stderr too). */
  log: { level: "info" | "warn" | "error"; message: string };
}
