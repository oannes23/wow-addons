# Changelog

## 1.1.0
- **Chat lines carry a local timestamp** (repo ADR 0005): every line this addon prints starts with `[HH:MM] `, your computer's local time (no stamp if the client has no clock).
- Settings in the **Orrery** minimap menu (SPEC D-010): Sort by (Distance/Level), Re-check distance every (30s/1m/2m/5m), Re-sort now, Print status. Each runs the same code as the matching `/qts` command, so the combat lock and chat lines are identical. Without Orrery nothing changes.

## 1.0.0
- First release for WoW: Forever (Interface 16001).
- Sorts the Quests tracker by **distance** (closest first, level tiebreak) or **level** (lowest first, distance tiebreak).
- Header buttons: Dist/Lvl toggle (locked in combat) and ⟳ refresh.
- Distance mode re-checks every 60s (configurable) and on zone change, quest accept, or tracking change. It only rewrites when the order changed.
- No sorting during combat; queued sorts run when combat ends.
- Checks its own work: detects how the client inserts watches, and pauses with a warning if the client re-orders the list by itself.
