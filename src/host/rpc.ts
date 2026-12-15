import { randomUUID } from "node:crypto";
import { createInterface } from "node:readline";
import type { HostMessage, HostRequest } from "../contracts/host-protocol";

type Handler = (params: unknown) => Promise<unknown> | unknown;

/**
 * Newline-delimited JSON peer over stdin/stdout. Both directions may issue
 * requests; responses are matched by id. stdout carries protocol frames ONLY —
 * index.ts reroutes console output to stderr before anything logs.
 */
export class RpcPeer {
  private handlers = new Map<string, Handler>();
  private pending = new Map<string, { resolve: (v: unknown) => void; reject: (e: Error) => void }>();
  private closed = false;

  constructor(
    private input: NodeJS.ReadableStream = process.stdin,
    private output: NodeJS.WritableStream = process.stdout,
  ) {
    const rl = createInterface({ input: this.input, crlfDelay: Infinity });
    rl.on("line", (line) => this.onLine(line));
    rl.on("close", () => {
      this.closed = true;
      for (const p of this.pending.values()) p.reject(new Error("App disconnected."));
      this.pending.clear();
      this.onClose?.();
    });
  }

  /** Called when the app closes stdin (it quit or restarted the host). */
  onClose?: () => void;

  handle(method: string, handler: Handler) {
    this.handlers.set(method, handler);
  }

  emit(event: string, data: unknown) {
    this.send({ type: "event", event, data });
  }

  /** Ask the app to do something (permission prompt, open a URL, …). */
  request<T = unknown>(method: string, params?: unknown): Promise<T> {
    if (this.closed) return Promise.reject(new Error("App disconnected."));
    const id = randomUUID();
    return new Promise<T>((resolve, reject) => {
      this.pending.set(id, { resolve: resolve as (v: unknown) => void, reject });
      this.send({ type: "request", id, method, params });
    });
  }

  private send(msg: HostMessage) {
    if (this.closed) return;
    this.output.write(JSON.stringify(msg) + "\n");
  }

  private onLine(line: string) {
    const trimmed = line.trim();
    if (!trimmed) return;
    let msg: HostMessage;
    try {
      msg = JSON.parse(trimmed) as HostMessage;
    } catch {
      console.error("[host] dropped a non-JSON line from the app");
      return;
    }
    if (msg.type === "response") {
      const p = this.pending.get(msg.id);
      if (!p) return;
      this.pending.delete(msg.id);
      if (msg.error) p.reject(new Error(msg.error.message));
      else p.resolve(msg.result);
    } else if (msg.type === "request") {
      void this.dispatch(msg);
    }
  }

  private async dispatch(req: HostRequest) {
    const handler = this.handlers.get(req.method);
    if (!handler) {
      this.send({ type: "response", id: req.id, error: { message: `Unknown method "${req.method}".` } });
      return;
    }
    try {
      const result = await handler(req.params);
      this.send({ type: "response", id: req.id, result: result ?? null });
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      this.send({ type: "response", id: req.id, error: { message } });
    }
  }
}
