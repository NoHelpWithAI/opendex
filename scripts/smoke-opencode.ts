// Standalone smoke test for the opencode agent backend. Runs streamOpencode
// (the same code path the Electron chat handler uses) without Electron.
//
// Usage:
//   pnpm smoke:opencode                       # "say hello" round trip
//   pnpm smoke:opencode "create notes.txt"    # custom prompt
// Env: OPENDEX_OPENCODE_DIR (project dir, default cwd), OPENDEX_OPENCODE_MODEL
// (provider/model, default = opencode's configured model).
import { streamOpencode, getOpencodeSessionId } from "../src/main/agent/opencode/backend";
import { DEFAULT_CONFIG, mergeConfig } from "../src/main/config/schema";

async function main() {
  const prompt = process.argv.slice(2).join(" ").trim() || "Reply with one short friendly sentence saying hello from opencode.";
  const config = mergeConfig(DEFAULT_CONFIG, {
    llm: { provider: "opencode", model: process.env.OPENDEX_OPENCODE_MODEL ?? "" },
    opencode: { directory: process.env.OPENDEX_OPENCODE_DIR ?? process.cwd() },
  });

  let chars = 0;
  let tools = 0;
  process.stdout.write("\n[smoke:opencode] dir=" + config.opencode.directory + " model=" + (config.llm.model || "(opencode default)") + "\n[smoke:opencode] prompt: " + prompt + "\n---\n");
  const started = Date.now();
  const result = await streamOpencode({
    messages: [{ role: "user", content: prompt }],
    config,
    onDelta: (d) => {
      process.stdout.write(d);
      chars += d.length;
    },
    onToolCall: (c) => {
      tools++;
      process.stdout.write("\n[tool] " + c.input.tool + ": " + c.input.summary + "\n");
    },
    onToolResult: (r) => {
      process.stdout.write("[tool result] " + r.output.status + ": " + r.output.output.replace(/\s+/g, " ").slice(0, 120) + "\n");
    },
  });
  const ms = Date.now() - started;
  process.stdout.write("\n---\n[smoke:opencode] " + chars + " chars, " + tools + " tool calls, session " + getOpencodeSessionId() + ", " + ms + " ms\n");
  const text = String(result[0]?.content ?? "");
  if (chars === 0 || text.startsWith("Apologies")) {
    console.error("[smoke:opencode] FAIL");
    process.exit(1);
  }
  console.log("[smoke:opencode] PASS");
}

main().catch((err) => {
  console.error("[smoke:opencode] error", err);
  process.exit(1);
});
