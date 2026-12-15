import { clockSkill } from "../skills/clock/skill";
import { weatherSkill } from "../skills/weather/skill";
import { webSearchSkill } from "../skills/web-search/skill";
import { openSkill } from "../skills/open/skill";
import { computerSkill } from "../skills/computer/skill";
import type { Skill } from "../skills/types";

// The skills this app ships. The skills SDK (src/skills/registry.ts) takes this
// list as an argument instead of hard-coding it. To add a skill: create a folder
// under src/skills/<name>/ (meta.ts + skill.ts [+ view.tsx]) and add one line
// here. (Explicit, not glob, so `pnpm smoke:chat` runs under tsx — which doesn't
// transform import.meta.glob.) See CONTRIBUTING.md.
export const INSTALLED_SKILLS: readonly Skill[] = [
  clockSkill,
  weatherSkill,
  webSearchSkill,
  openSkill,
  computerSkill,
];
