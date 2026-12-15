import { clockSkill } from "../skills/clock/skill";
import { weatherSkill } from "../skills/weather/skill";
import { webSearchSkill } from "../skills/web-search/skill";
import { openSkill } from "../skills/open/skill";
import type { Skill } from "../skills/types";

// Skills the headless host runs. Same as the Electron list (src/main/skills.ts)
// minus `computer`, whose screen capture + input injection are Electron/nut-js
// today; in the Swift app they move native (ScreenCaptureKit + CGEvent) and get
// exposed back to the agent as host-requested actions, like DesktopActions.
export const HOST_SKILLS: readonly Skill[] = [clockSkill, weatherSkill, webSearchSkill, openSkill];
