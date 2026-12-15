import { tool, type ToolSet } from "ai";
import type { OpenDexConfig } from "../contracts/schema";
import type { DesktopActions, PermissionRequester, Skill, SkillContext, SkillMeta } from "./types";

// The skills SDK: turns a list of skills into the agent's tool set. It owns no
// skill list itself — the host app passes the skills it ships (see
// src/main/skills.ts), so third-party / MCP skills plug in the same way.

/** Whether a skill is active for this config (opt-in skills default OFF). */
export function isSkillEnabled(skill: SkillMeta, config: OpenDexConfig): boolean {
  return skill.optIn
    ? config.skills.enabled[skill.id] === true
    : config.skills.enabled[skill.id] !== false;
}

/** Operating-instruction addenda contributed by the enabled skills, appended to
 *  the system prompt on non-briefing turns (e.g. the computer-use manual). */
export function skillSystemPrompts(skills: readonly Skill[], config: OpenDexConfig): string[] {
  return skills
    .filter((s) => isSkillEnabled(s, config))
    .map((s) => s.systemPrompt)
    .filter((p): p is string => Boolean(p));
}

/**
 * Assemble the tool set for a chat turn: every enabled skill's tools. Sensitive
 * skills' tools are wrapped so each call passes through the permission gate
 * first. `include` narrows the set further (realtime sessions pass only their
 * direct, non-image skills). Every call receives a `SkillContext` for this turn.
 */
export function buildToolSet({
  skills,
  config,
  desktop,
  requestPermission,
  include,
}: {
  skills: readonly Skill[];
  config: OpenDexConfig;
  desktop: DesktopActions;
  requestPermission: PermissionRequester;
  include?: (skill: Skill) => boolean;
}): ToolSet {
  const set: ToolSet = {};
  const ctx: SkillContext = { config, desktop };

  for (const skill of skills) {
    if (!isSkillEnabled(skill, config)) continue;
    if (include && !include(skill)) continue;
    for (const t of skill.tools) {
      set[t.name] = tool({
        description: t.description,
        inputSchema: t.inputSchema,
        toModelOutput: t.toModelOutput,
        execute: skill.sensitive
          ? async (input: unknown) => {
              const detail = t.summarize ? t.summarize(input) : t.name;
              const allowed = await requestPermission(skill.id, skill.label, detail);
              if (!allowed) return { error: "Permission denied by the user." };
              return t.execute(input as never, ctx);
            }
          : async (input: unknown) => t.execute(input as never, ctx),
      });
    }
  }

  return set;
}
