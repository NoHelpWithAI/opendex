// opencode agent backend. When the "opencode" LLM provider is selected,
// OpenDex hands each spoken/typed request to a local opencode coding agent
// (https://opencode.ai) instead of running its own AI SDK tool loop. opencode
// owns the model, its credentials, its tools (file edits, shell, search) and
// its session memory; OpenDex owns voice in/out and the UI.
//
// Transport: the official CLI, 'opencode run --format json'. It connects to the
// background opencode service (auto-started by the CLI), to an explicit server
// URL ('--server'), or to a private one-off server ('--standalone'), and it
// handles the server's authentication itself, so OpenDex never reads or stores
// opencode credentials. Each line of stdout is one JSON event:
//   { type: "step_start" | "text" | "tool_use" | "step_finish" | "error", sessionID, part }
//
// This module is dependency-free (node built-ins + types only) so it runs both
// inside Electron's main process and under tsx (scripts/smoke-opencode.ts).

import { spawn, type ChildProcessByStdio } from "node:child_process";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import type { Readable } from "node:stream";
import type { ModelMessage } from "ai";
import type { OpenDexConfig } from "../../config/schema";

/** Tool name used for every opencode tool event surfaced to the renderer. The
 *  concrete opencode tool (write, edit, shell, read...) is in input.tool. */
export const OPENCODE_TOOL = "opencode";

export interface OpencodeToolInput {
  /** opencode's tool id, e.g. "write", "edit", "shell", "read", "grep". */
  tool: string;
  /** Short human summary (a path, a command, a pattern). */
  summary: string;
  /** opencode's own title for the call, when it gives one. */
  title?: string;
}

export interface OpencodeToolOutput {
  status: string;
  /** Tool output, truncated for the UI. */
  output: string;
}

export interface OpencodeTurnOptions {
  messages: ModelMessage[];
  config: OpenDexConfig;
  signal?: AbortSignal;
  onDelta: (text: string) => void;
  onToolCall?: (call: { toolCallId: string; toolName: string; input: OpencodeToolInput }) => void;
  onToolResult?: (result: { toolCallId: string; toolName: string; output: OpencodeToolOutput }) => void;
  /** Called once opencode reports the session id for this turn. */
  onSession?: (sessionId: string) => void;
}

const VOICE_HINT =
  "(This request was spoken to OpenDex, a voice assistant, and your final reply will be read aloud. " +
  "Do the work, then answer in one to three short plain sentences: no markdown, no code blocks, no file listings.)";

// One opencode session per OpenDex conversation. OpenDex resends the whole
// history each turn; a history with a single user message is a fresh
// conversation, anything longer continues the last session.
let currentSessionId: string | null = null;

export function resetOpencodeSession(): void {
  currentSessionId = null;
}

export function getOpencodeSessionId(): string | null {
  return currentSessionId;
}

function expandHome(p: string): string {
  if (p === "~") return homedir();
  if (p.startsWith("~/")) return join(homedir(), p.slice(2));
  return p;
}

/** Resolve the opencode binary: config, then $OPENCODE_BIN, then ~/.opencode/bin, then PATH. */
export function resolveOpencodeBinary(config: OpenDexConfig): string {
  const configured = config.opencode.binary.trim();
  if (configured) return expandHome(configured);
  if (process.env.OPENCODE_BIN) return process.env.OPENCODE_BIN;
  const installed = join(homedir(), ".opencode", "bin", process.platform === "win32" ? "opencode.exe" : "opencode");
  if (existsSync(installed)) return installed;
  return "opencode";
}

/** Working directory (project) opencode runs in. Empty = the user's home. */
export function resolveOpencodeDirectory(config: OpenDexConfig): string {
  const dir = config.opencode.directory.trim();
  return dir ? resolve(expandHome(dir)) : homedir();
}

function textOf(content: ModelMessage["content"]): string {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content
    .map((part) => (part && typeof part === "object" && "text" in part && typeof part.text === "string" ? part.text : ""))
    .filter(Boolean)
    .join("\n");
}

/** Build the CLI arguments for one turn (exported for tests/smoke). */
export function buildOpencodeArgs(config: OpenDexConfig, prompt: string, sessionId: string | null): string[] {
  const oc = config.opencode;
  const args = ["run", "--format", "json"];
  if (oc.serverMode === "url" && oc.serverUrl.trim()) args.push("--server", oc.serverUrl.trim());
  else if (oc.serverMode === "standalone") args.push("--standalone");
  if (sessionId) args.push("--session", sessionId);
  else args.push("--title", "OpenDex: " + prompt.replace(/\s+/g, " ").slice(0, 60));
  const model = config.llm.model.trim();
  if (model) args.push("--model", model);
  if (oc.agent.trim()) args.push("--agent", oc.agent.trim());
  if (oc.autoApprove) args.push("--auto");
  args.push(oc.voiceHint ? VOICE_HINT + "\n\n" + prompt : prompt);
  return args;
}

function summarise(tool: string, input: Record<string, unknown>): string {
  const pick = (...keys: string[]) => {
    for (const k of keys) {
      const v = input[k];
      if (typeof v === "string" && v.trim()) return v.trim();
    }
    return "";
  };
  const s = pick("command") || pick("path", "filePath", "file_path", "filepath") || pick("pattern", "query", "url", "description");
  return (s || tool).replace(/\s+/g, " ").slice(0, 140);
}

function clip(value: unknown, max = 2000): string {
  const s = typeof value === "string" ? value : value == null ? "" : JSON.stringify(value);
  return s.length > max ? s.slice(0, max) + "...[" + s.length + " chars]" : s;
}

function sanitiseError(raw: string): string {
  const noAnsi = raw.replace(/\u001b\[[0-9;]*m/g, "").trim();
  const line = noAnsi.split(/\n/).map((l) => l.trim()).filter(Boolean).pop() || "opencode failed";
  return line.replace(/\.$/, "").slice(0, 240) + ".";
}

type EventLine = { type?: string; sessionID?: string; part?: Record<string, unknown>; error?: unknown; message?: unknown };
type ToolState = { status?: string; input?: Record<string, unknown>; output?: unknown; error?: unknown; title?: string };

/**
 * Run one OpenDex turn through opencode. Streams the reply text via onDelta,
 * surfaces opencode tool calls/results, and resolves with the assistant
 * message to append to OpenDex's history. Errors become a spoken apology.
 */
export async function streamOpencode({
  messages,
  config,
  signal,
  onDelta,
  onToolCall,
  onToolResult,
  onSession,
}: OpencodeTurnOptions): Promise<ModelMessage[]> {
  const lastUser = [...messages].reverse().find((m) => m.role === "user");
  const prompt = lastUser ? textOf(lastUser.content).trim() : "";
  if (!prompt) return [];

  const userTurns = messages.filter((m) => m.role === "user").length;
  if (userTurns <= 1) currentSessionId = null;

  const bin = resolveOpencodeBinary(config);
  const cwd = resolveOpencodeDirectory(config);
  const args = buildOpencodeArgs(config, prompt, currentSessionId);
  console.log("[opendex opencode] -> run", { bin, cwd, session: currentSessionId, model: config.llm.model || "(opencode default)" });

  let fullText = "";
  let stderr = "";
  let eventError = "";

  const handleLine = (line: string) => {
    if (!line.trim()) return;
    let ev: EventLine;
    try {
      ev = JSON.parse(line) as EventLine;
    } catch {
      return; // non-JSON noise
    }
    if (ev.sessionID && ev.sessionID !== currentSessionId) {
      currentSessionId = ev.sessionID;
      onSession?.(ev.sessionID);
    }
    const part = ev.part ?? {};
    if (ev.type === "text" && typeof part.text === "string" && part.text) {
      const chunk = (fullText && !/\s$/.test(fullText) ? " " : "") + part.text;
      fullText += chunk;
      onDelta(chunk);
    } else if (ev.type === "tool_use") {
      const tool = String(part.tool ?? "tool");
      const state = (part.state ?? {}) as ToolState;
      const id = String(part.id ?? part.partID ?? tool + ":" + Date.now());
      const input: OpencodeToolInput = { tool, summary: summarise(tool, state.input ?? {}), title: state.title };
      onToolCall?.({ toolCallId: id, toolName: OPENCODE_TOOL, input });
      if (state.status === "completed" || state.status === "error") {
        onToolResult?.({
          toolCallId: id,
          toolName: OPENCODE_TOOL,
          output: { status: state.status, output: clip(state.status === "error" ? state.error : state.output) },
        });
      }
    } else if (ev.type === "error") {
      eventError = clip(ev.error ?? ev.message ?? part, 400);
    }
  };

  const exitCode = await new Promise<number | null>((resolveExit) => {
    let child: ChildProcessByStdio<null, Readable, Readable>;
    try {
      child = spawn(bin, args, { cwd, env: process.env, stdio: ["ignore", "pipe", "pipe"] });
    } catch (err) {
      stderr += String(err);
      resolveExit(-1);
      return;
    }
    const onAbort = () => child.kill("SIGTERM");
    signal?.addEventListener("abort", onAbort, { once: true });

    let buf = "";
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (d: string) => {
      buf += d;
      let nl: number;
      while ((nl = buf.indexOf("\n")) >= 0) {
        handleLine(buf.slice(0, nl));
        buf = buf.slice(nl + 1);
      }
    });
    child.stderr.setEncoding("utf8");
    child.stderr.on("data", (d: string) => {
      stderr = (stderr + d).slice(-8000);
    });
    child.on("error", (err) => {
      stderr += "\n" + err.message;
    });
    child.on("close", (code) => {
      if (buf.trim()) handleLine(buf);
      signal?.removeEventListener("abort", onAbort);
      resolveExit(code);
    });
  });

  console.log("[opendex opencode] <- done", { exitCode, session: currentSessionId, chars: fullText.length, error: eventError || undefined });

  if (signal?.aborted) return [];

  if (!fullText) {
    const reason =
      eventError ||
      (exitCode === 0 ? "opencode finished without a reply" : stderr ? stderr : "opencode exited with code " + exitCode);
    const apology = /ENOENT/.test(stderr)
      ? "Apologies — I couldn't find the opencode command. Install it or set its path in Settings."
      : "Apologies — opencode couldn't complete that: " + sanitiseError(reason);
    onDelta(apology);
    return [{ role: "assistant", content: apology }];
  }

  return [{ role: "assistant", content: fullText }];
}

export interface OpencodeStatus {
  available: boolean;
  version?: string;
  binary: string;
  directory: string;
  reason?: string;
}

/** Probe the opencode CLI for the settings UI: version + resolved paths. Never throws. */
export async function checkOpencode(config: OpenDexConfig): Promise<OpencodeStatus> {
  const binary = resolveOpencodeBinary(config);
  const directory = resolveOpencodeDirectory(config);
  return new Promise((done) => {
    try {
      const child = spawn(binary, ["--version"], { stdio: ["ignore", "pipe", "pipe"] });
      let out = "";
      child.stdout.on("data", (d) => (out += String(d)));
      child.on("error", (err) => done({ available: false, binary, directory, reason: err.message }));
      child.on("close", (code) =>
        done(
          code === 0
            ? { available: true, version: out.trim(), binary, directory }
            : { available: false, binary, directory, reason: "exit " + code },
        ),
      );
    } catch (err) {
      done({ available: false, binary, directory, reason: String(err) });
    }
  });
}
