// Smoke-test the bundled agent host over its stdio protocol, without the Swift
// app: handshake, config round-trip, in-memory secrets, error paths, and that
// stdout carries only protocol frames. No API key needed.
// Usage: pnpm smoke:host
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";

const dataDir = mkdtempSync(join(tmpdir(), "opendex-host-"));
const child = spawn(process.execPath, ["out/host/host.mjs", "--data-dir", dataDir], {
  stdio: ["pipe", "pipe", "pipe"],
  env: { ...process.env, AI_GATEWAY_API_KEY: "", OPENAI_API_KEY: "", ELEVENLABS_API_KEY: "" },
});
let stderr = "";
child.stderr.on("data", (d) => (stderr += d));

const pending = new Map();
const events = [];
let nonJson = 0;
let ready;
const readyP = new Promise((r) => (ready = r));
createInterface({ input: child.stdout }).on("line", (line) => {
  let msg;
  try { msg = JSON.parse(line); } catch { nonJson++; return; }
  if (msg.type === "response") pending.get(msg.id)?.(msg);
  else if (msg.type === "event") { events.push(msg); if (msg.event === "ready") ready(); }
});

let n = 0;
function call(method, params) {
  const id = `t${++n}`;
  return new Promise((resolve) => {
    pending.set(id, resolve);
    child.stdin.write(JSON.stringify({ type: "request", id, method, params }) + "\n");
  });
}

const results = [];
function check(name, ok, detail = "") {
  results.push(ok);
  console.log(`${ok ? "PASS" : "FAIL"}  ${name}${detail ? "  — " + detail : ""}`);
}

const timeout = setTimeout(() => { console.log("FAIL  timed out"); child.kill(); process.exit(1); }, 20000);
await readyP;
check("ready event", true);

const hello = await call("hello");
check("hello", hello.result?.protocol === 1 && Array.isArray(hello.result.skills),
  `skills: ${hello.result?.skills.map((s) => s.id).join(", ")}`);

const cfg = await call("config.get");
check("config.get", !!cfg.result?.config?.llm && cfg.result.secrets.AI_GATEWAY_API_KEY === false);

const upd = await call("config.update", { llm: { model: "openai/gpt-5-mini" } });
const onDisk = JSON.parse(readFileSync(join(dataDir, "config.json"), "utf8"));
check("config.update persists", upd.result?.config.llm.model === "openai/gpt-5-mini" && onDisk.llm.model === "openai/gpt-5-mini");

const sec = await call("secrets.set", { TAVILY_API_KEY: "tvly-test" });
const secretOnDisk = readFileSync(join(dataDir, "config.json"), "utf8").includes("tvly-test");
check("secrets.set in memory only", sec.result?.secrets.TAVILY_API_KEY === true && !secretOnDisk);

const cleared = await call("secrets.set", { TAVILY_API_KEY: "" });
check("secrets.set clears", cleared.result?.secrets.TAVILY_API_KEY === false);

await call("config.update", { llm: { provider: "gateway" } });
const chat = await call("chat.start", {
  requestId: "r1", mode: "command", messages: [{ role: "user", content: "hi" }],
});
const chatErr = chat.error?.message ?? JSON.stringify(chat.result);
check("chat.start without key reports a reason", !!chat.error || /apolog/i.test(chatErr), chatErr.slice(0, 90));

const tts = await call("tts.synthesize", { text: "hello" });
check("tts.synthesize without key errors", /ELEVENLABS_API_KEY/.test(tts.error?.message ?? ""));

const bad = await call("no.such.method");
check("unknown method errors", /Unknown method/.test(bad.error?.message ?? ""));

check("stdout carried only JSON frames", nonJson === 0, `${nonJson} non-JSON lines`);

child.stdin.end();
const code = await new Promise((r) => child.on("exit", r));
check("exits when app closes stdin", code === 0, `exit ${code}`);

clearTimeout(timeout);
rmSync(dataDir, { recursive: true, force: true });
if (results.includes(false)) { console.log("\nhost stderr:\n" + stderr); process.exit(1); }
console.log(`\nall ${results.length} checks passed`);
