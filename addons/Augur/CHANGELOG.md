# Augur changelog

## 0.1.0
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
