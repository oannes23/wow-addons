# ADR 0005: Local-time stamps on our chat lines

- Status: accepted (2026-12-07)
- Context: the owner reads our info lines in the chat log and wants them timestamped in local (Pacific) time, not
  server time. The server clock is two hours off local and does not follow the player's DST or machine.

## Decision
1. Every line one of our addons prints to chat starts with `[HH:MM] ` (24 h, local time), then the addon's existing
   prefix: `[13:05] |cff00ccffWuwei|r ...`. Scope: `print`, `DEFAULT_CHAT_FRAME:AddMessage` and each addon's Say/Print
   helper. Not tooltips, panels, UIErrors or Blizzard's own chat lines.
2. The time comes from `date("%H:%M")`. The client's `date` is the machine's local clock (Blizzard's own UI code
   upvalues it: `local date = date;` in `Blizzard_Calendar/Mainline/Blizzard_Calendar.lua`). Never compute it as server
   time minus an offset: that breaks on DST and on other players' machines.
3. Feature-detected and contained: no stamp (an empty string) when `date` is not a function, errors (`pcall`) or
   returns a non-string. Output never fails because of the stamp.
4. We do **not** touch Blizzard's chat-timestamp CVar (`showTimestamps`): it is player state (rule 10) and would stamp
   every addon's lines, not just ours.
5. Each addon keeps its own small `Stamp()` helper, with `date` upvalued at the top of the file (rule 6: no shared
   library). Wuwei defines `ns.Stamp()` once in `Plan.lua` for its many files; QuestTrackerSort routes through
   `ns.Chat(...)`. Lines go through the helper, never a bare `print`.
6. `tools/luatest/chat_timestamp_test.py` extracts every addon's `Stamp` from source (fixed, missing, throwing and
   non-string `date`), scans for bare `print(`/`AddMessage(`, and boots Wuwei for a stamped and an unstamped line.

## Implications
- The text of a chat line now has a prefix: anything that matches a printed line must allow it (tests strip it or use
  substring checks; the harness mocks have no `date`, so they see unstamped lines).
- Multi-line output (e.g. StraightHook's info dump) stamps every line.
- A new addon must copy the helper from the template-less pattern above; the static test fails on a bare `print(`.
