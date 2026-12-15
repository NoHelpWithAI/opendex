import { registerToolView } from "../tool-registry";
import type { ToolViewProps } from "../tool-view";

// Renderer view for activity coming from the opencode agent backend (see
// src/main/agent/opencode/backend.ts). Every opencode tool call arrives as the
// single tool name "opencode" with { tool, summary, title } as input, and
// { status, output } as the result.

interface OpencodeInput {
  tool?: string;
  summary?: string;
  title?: string;
}
interface OpencodeOutput {
  status?: string;
  output?: string;
}

const ICONS: Record<string, string> = {
  write: "📝",
  edit: "✏️",
  patch: "✏️",
  apply_patch: "✏️",
  read: "📖",
  shell: "💻",
  bash: "💻",
  grep: "🔎",
  glob: "🔎",
  list: "📂",
  webfetch: "🌐",
  todowrite: "✅",
  task: "🧩",
};

const VERBS: Record<string, string> = {
  write: "Write",
  edit: "Edit",
  patch: "Patch",
  apply_patch: "Patch",
  read: "Read",
  shell: "Run",
  bash: "Run",
  grep: "Search",
  glob: "Find",
  list: "List",
  webfetch: "Fetch",
};

function label(input: unknown) {
  const i = (input ?? {}) as OpencodeInput;
  const tool = i.tool ?? "tool";
  const verb = VERBS[tool] ?? tool;
  const what = i.summary && i.summary !== tool ? " " + i.summary : "";
  return { icon: ICONS[tool] ?? "🛠️", label: ("opencode · " + verb + what).slice(0, 120) };
}

function OpencodeCard({ input, result, status, surface }: ToolViewProps) {
  const { icon, label: text } = label(input);
  const out = (result ?? null) as OpencodeOutput | null;
  const failed = status === "error" || out?.status === "error";
  if (surface !== "main") {
    return (
      <div className="flex items-center gap-1.5 text-xs text-foreground/80">
        <span aria-hidden>{icon}</span>
        <span className="truncate">{text}</span>
      </div>
    );
  }
  return (
    <div className="w-full max-w-md rounded-xl border border-border bg-card/80 p-3 text-card-foreground shadow-sm backdrop-blur">
      <div className="mb-1 flex items-center gap-2 text-sm font-medium">
        <span aria-hidden>{icon}</span>
        <span className="truncate font-mono text-xs">{text}</span>
        <span className={"ml-auto text-xs " + (failed ? "text-destructive" : "text-muted-foreground")}>
          {status === "running" ? "running…" : failed ? "failed" : "done"}
        </span>
      </div>
      {out?.output ? (
        <pre className="max-h-40 overflow-auto whitespace-pre-wrap break-words rounded-lg bg-muted/50 p-2 text-[11px] leading-relaxed text-muted-foreground">
          {out.output}
        </pre>
      ) : null}
    </div>
  );
}

registerToolView({ name: "opencode", label, Card: OpencodeCard });
