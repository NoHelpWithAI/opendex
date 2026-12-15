import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import {
  DEFAULT_CONFIG,
  SECRET_NAMES,
  mergeConfig,
  type DeepPartial,
  type OpenDexConfig,
  type SecretName,
  type SecretsPresence,
} from "../contracts/schema";
import type { HostConfigSnapshot } from "../contracts/host-protocol";

// Config store for the headless host. Prefs persist to <dataDir>/config.json —
// the same file and shape the Electron app writes, so settings carry over when
// both point at ~/Library/Application Support/OpenDex. Secrets are NOT stored
// here: the native app keeps them in the Keychain and pushes them over the wire;
// the host holds them in memory and exposes them to the agent via process.env.

let configPath = "";
let cached: OpenDexConfig = structuredClone(DEFAULT_CONFIG);
const secrets: Partial<Record<SecretName, string>> = {};

export function initStore(dataDir: string) {
  mkdirSync(dataDir, { recursive: true });
  configPath = join(dataDir, "config.json");
  if (existsSync(configPath)) {
    try {
      const raw = JSON.parse(readFileSync(configPath, "utf8")) as DeepPartial<OpenDexConfig>;
      cached = mergeConfig(DEFAULT_CONFIG, raw);
    } catch (err) {
      console.error("[host config] failed to read config.json, using defaults", err);
    }
  }
  applyToEnv();
}

export function getConfig(): OpenDexConfig {
  return cached;
}

export function updateConfig(patch: DeepPartial<OpenDexConfig>): HostConfigSnapshot {
  cached = mergeConfig(cached, patch);
  if (configPath) writeFileSync(configPath, JSON.stringify(cached, null, 2), "utf8");
  applyToEnv();
  return snapshot();
}

export function setSecrets(values: Partial<Record<SecretName, string>>): HostConfigSnapshot {
  for (const name of SECRET_NAMES) {
    if (!(name in values)) continue;
    const v = values[name]?.trim();
    if (v) {
      secrets[name] = v;
    } else {
      delete secrets[name];
      delete process.env[name];
    }
  }
  applyToEnv();
  return snapshot();
}

export function snapshot(): HostConfigSnapshot {
  const presence = Object.fromEntries(
    SECRET_NAMES.map((n) => [n, Boolean(secrets[n] || process.env[n])]),
  ) as unknown as SecretsPresence;
  return { config: cached, secrets: presence };
}

/** Mirror of the Electron store's applyToEnv: the agent/TTS/STT code reads
 *  keys and a few prefs from process.env. */
function applyToEnv() {
  process.env.OPENDEX_MODEL = cached.llm.model;
  process.env.ELEVENLABS_VOICE_ID = cached.tts.elevenLabs.voiceId;
  process.env.ELEVENLABS_MODEL_ID = cached.tts.elevenLabs.modelId;
  for (const name of SECRET_NAMES) {
    const v = secrets[name];
    if (v) process.env[name] = v;
  }
}
