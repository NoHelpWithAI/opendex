// Optional scripted-input hook for headless boxes, CI and demos. When the
// OPENDEX_COMMAND_INBOX env var names a file, each new line appended to it is
// submitted to the main window exactly as if it had been typed into the text
// composer (same renderer path: transcript, agent turn, TTS, tool activity).
// Off unless the env var is set, so normal installs are unaffected.
//
//   OPENDEX_COMMAND_INBOX=/tmp/opendex-inbox.txt pnpm dev
//   echo "create hello.txt" >> /tmp/opendex-inbox.txt

import { closeSync, existsSync, openSync, readSync, statSync, watchFile, writeFileSync } from "node:fs";
import type { BrowserWindow } from "electron";
import { IPC, type ViewCommand } from "../ipc/channels";

export function startCommandInbox(getWindow: () => BrowserWindow | null): void {
  const path = process.env.OPENDEX_COMMAND_INBOX?.trim();
  if (!path) return;
  if (!existsSync(path)) writeFileSync(path, "");
  let offset = statSync(path).size; // only lines appended after launch
  let pending = "";
  console.log("[opendex inbox] watching", path);

  const drain = () => {
    const size = statSync(path).size;
    if (size < offset) offset = 0; // truncated
    if (size === offset) return;
    const fd = openSync(path, "r");
    const buf = Buffer.alloc(size - offset);
    readSync(fd, buf, 0, buf.length, offset);
    closeSync(fd);
    offset = size;
    pending += buf.toString("utf8");
    const lines = pending.split("\n");
    pending = lines.pop() ?? "";
    for (const raw of lines) {
      const text = raw.trim();
      if (!text) continue;
      const win = getWindow();
      if (!win || win.isDestroyed()) continue;
      const cmd: ViewCommand =
        text === "/new" ? { type: "newConversation" } : { type: "submitText", text };
      console.log("[opendex inbox] submit", cmd.type);
      if (!win.isVisible()) win.show();
      win.webContents.send(IPC.remoteCommand, cmd);
    }
  };
  watchFile(path, { interval: 500 }, drain);
}
