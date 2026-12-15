import { randomUUID } from "node:crypto";
import type { PermissionDecision } from "../contracts/channels";
import type { PermissionRequester } from "../skills/types";
import type { RpcPeer } from "./rpc";
import { getConfig, updateConfig } from "./store";

// Same semantics as the Electron gate (src/main/agent/permissions.ts): standing
// always/never decisions short-circuit; "Allow once" covers the rest of this
// command's tool loop; an unanswered prompt auto-denies so a loop can't hang.
const PERMISSION_TIMEOUT_MS = 120_000;

export function makePermissionRequester(peer: RpcPeer): PermissionRequester {
  const sessionAllow = new Set<string>();
  return async (skillId, label, detail) => {
    const standing = getConfig().skills.permissions[skillId];
    if (standing === "always") return true;
    if (standing === "never") return false;
    if (sessionAllow.has(skillId)) return true;

    let decision: PermissionDecision = "deny";
    try {
      const answer = await Promise.race([
        peer.request<{ decision: PermissionDecision }>("permission.request", {
          id: randomUUID(),
          skillId,
          label,
          detail,
        }),
        new Promise<never>((_, reject) =>
          setTimeout(() => reject(new Error("timeout")), PERMISSION_TIMEOUT_MS),
        ),
      ]);
      decision = answer.decision;
    } catch (err) {
      console.warn(`[host] permission prompt for "${skillId}" denied: ${(err as Error).message}`);
    }

    if (decision === "always" || decision === "never") {
      updateConfig({ skills: { permissions: { ...getConfig().skills.permissions, [skillId]: decision } } });
    }
    const allowed = decision === "allow_once" || decision === "always";
    if (allowed) sessionAllow.add(skillId);
    return allowed;
  };
}
