import "./stdio-guard";
import { homedir } from "node:os";
import { join } from "node:path";
import { HOST_PROTOCOL_VERSION, type ChatStartParams } from "../contracts/host-protocol";
import type { DeepPartial, OpenDexConfig, SecretName } from "../contracts/schema";
import { streamChat } from "../main/agent/chat";
import { resolveModel } from "../main/agent/llm/resolve-model";
import { buildSystemPrompt } from "../main/agent/system-prompt";
import { transcribe } from "../main/stt";
import { synthesizeSpeech } from "../main/tts/elevenlabs";
import { buildToolSet, skillSystemPrompts } from "../skills/registry";
import type { DesktopActions } from "../skills/types";
import { makePermissionRequester } from "./permissions";
import { RpcPeer } from "./rpc";
import { HOST_SKILLS } from "./skills";
import { getConfig, initStore, setSecrets, snapshot, updateConfig } from "./store";

// Headless OpenDex agent host: the agent loop, skills, permission gate, TTS and
// cloud STT, driven by a native app over stdio (see contracts/host-protocol.ts).
// Usage: node host.mjs [--data-dir <dir>]

const VERSION = process.env.OPENDEX_HOST_VERSION ?? "dev";

function argValue(flag: string): string | undefined {
  const i = process.argv.indexOf(flag);
  return i >= 0 ? process.argv[i + 1] : undefined;
}

function defaultDataDir(): string {
  if (process.platform === "darwin") return join(homedir(), "Library", "Application Support", "OpenDex");
  if (process.platform === "win32") return join(process.env.APPDATA ?? homedir(), "OpenDex");
  return join(process.env.XDG_CONFIG_HOME ?? join(homedir(), ".config"), "OpenDex");
}

/** Tool results go to the app for activity UI only — never ship screenshots. */
function stripImageOutput(output: unknown): unknown {
  const o = output as { type?: string; value?: Array<{ type?: string }> } | null;
  if (o && o.type === "content" && Array.isArray(o.value) && o.value.some((c) => c.type === "media" || c.type === "file-data")) {
    return { type: "content", value: [{ type: "text", value: "[screenshot]" }] };
  }
  return output;
}

initStore(argValue("--data-dir") ?? defaultDataDir());
const peer = new RpcPeer();
const inFlight = new Map<string, AbortController>();

const desktop: DesktopActions = {
  openExternal: async (url) => {
    await peer.request("desktop.openExternal", { url });
  },
  openPath: async (path) => (await peer.request<{ error: string }>("desktop.openPath", { path })).error,
};

peer.handle("hello", () => ({
  protocol: HOST_PROTOCOL_VERSION,
  version: VERSION,
  skills: HOST_SKILLS.map(({ id, label, description, sensitive, optIn, imageResults }) => ({
    id, label, description, sensitive, optIn, imageResults,
  })),
}));

peer.handle("config.get", () => snapshot());
peer.handle("config.update", (patch) => updateConfig(patch as DeepPartial<OpenDexConfig>));
peer.handle("secrets.set", (values) => setSecrets(values as Partial<Record<SecretName, string>>));

peer.handle("chat.start", async (raw) => {
  const { requestId, messages, mode } = raw as ChatStartParams;
  const ac = new AbortController();
  inFlight.set(requestId, ac);
  const config = getConfig();
  const briefing = mode === "briefing";
  const live = () => !ac.signal.aborted;
  try {
    const model = await resolveModel(config);
    const out = await streamChat({
      messages,
      system: buildSystemPrompt({
        config,
        briefing,
        skillPrompts: briefing ? [] : skillSystemPrompts(HOST_SKILLS, config),
      }),
      model,
      tools: buildToolSet({
        skills: HOST_SKILLS,
        config,
        desktop,
        requestPermission: makePermissionRequester(peer),
      }),
      briefing,
      signal: ac.signal,
      onDelta: (text) => live() && peer.emit("chat.delta", { requestId, text }),
      onToolCall: (call) => live() && peer.emit("chat.tool", { requestId, ...call }),
      onToolResult: (res) =>
        live() && peer.emit("chat.toolResult", { requestId, ...res, output: stripImageOutput(res.output) }),
    });
    return { messages: out };
  } finally {
    inFlight.delete(requestId);
  }
});

peer.handle("chat.cancel", (raw) => {
  const { requestId } = raw as { requestId: string };
  inFlight.get(requestId)?.abort();
  inFlight.delete(requestId);
  return { ok: true };
});

peer.handle("tts.synthesize", async (raw) => {
  const audio = await synthesizeSpeech((raw as { text: string }).text);
  return { audio: audio.toString("base64"), mimeType: "audio/mpeg" };
});

peer.handle("stt.transcribe", async (raw) => {
  const wav = Buffer.from((raw as { wav: string }).wav, "base64");
  return { text: await transcribe("openai", wav) };
});

// The app owns our lifetime: when it closes stdin, finish up and exit.
peer.onClose = () => {
  for (const ac of inFlight.values()) ac.abort();
  process.exit(0);
};

peer.emit("ready", { protocol: HOST_PROTOCOL_VERSION });
console.error(`[host] OpenDex agent host ${VERSION} ready (protocol ${HOST_PROTOCOL_VERSION})`);
