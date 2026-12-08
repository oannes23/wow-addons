# Augur changelog

## 0.1.0
- **Item level always shows** (SPEC D-006). Every item tooltip with a known item level has an `Item level N` line without holding anything (skipped where Blizzard's tooltip already prints one). `Requires level N` and the stack size stay on Shift.
- **Where it comes from, on Shift** (SPEC D-007). With the Polestar addon installed, Shift adds a `Source` block: world drop, the mobs that drop it with their drop chance and zone (`Drop: Defias Pillager (12.3%) · Westfall`), vendors with their zone, the quest that rewards it, objects, crafts, up to 5 per kind and `+N more`. Without Polestar, or when it has no answer, nothing shows. Polestar draws its own always-visible `From ...` line too; turn that off in Polestar's settings if you want only ours.
- **Where it comes from, without Polestar** (SPEC D-009). If you have a private `Data/Origin.lua` (the owner's Mac-only snapshot of Polestar's data, never in the repo or a release), the `Source` block falls back to it when Polestar is absent or errors, and the header reads `Source (snapshot)` since it may be stale. Live Polestar always wins; with no file, nothing changes.
- **Drops roll up per zone** (SPEC D-007 amendment). Mobs in one zone or instance that drop an item at similar chances (within x2 of the zone's median, at least 3) become one row, `Drop: 0.3% · The Barrens mobs (14)` (or a range, `0.2–0.4%`); unusual chances stay on their own rows above it. The 5-row cap counts a rollup as one.
- **Shift while already hovering refreshes the tooltip** (SPEC D-005 amendment). The rebuild now follows Blizzard's own order (the hovered frame's `UpdateTooltip`, the tooltip's own, then `RefreshData`) and re-measures the tooltip. `/augur debug on|off` prints one line per Shift/Alt event (tooltip, owner, path taken) to diagnose a tooltip that does not update.
- **Chat lines carry a local timestamp** (repo ADR 0005): every line this addon prints starts with `[HH:MM] `, your computer's local time (no stamp if the client has no clock).
- First version: the default tooltip follows the cursor (everywhere, world units only, or off).
- Depth on demand: a glance by default (at most two rows per source), Shift for the full detail, Alt for IDs. Holding
  or releasing Shift/Alt rebuilds the tooltip you are hovering (out of combat). A dim `Shift: more` line appears only
  when something is hidden.
- Built-in rows: what you own (bags and bank), item level / required level / stack size on Shift, the unit's target
  when readable, and IDs (item and icon, spell, NPC, object, mount, currency, quest) on Alt.
- Other addons feed their rows through one contract (repo ADR 0004); Wuwei 0.13.0 is the first. Without Augur they
  keep their own tooltip lines.
- `/augur`, and the same settings in the Orrery menu.
