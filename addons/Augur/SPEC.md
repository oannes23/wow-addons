# Augur: spec

## Problem
The owner wants tooltips that follow the mouse pointer and carry as much useful, context-dependent information as
we can supply: our market data first, then the rest. The display must stay simple even though the information runs
deep. Every addon hooking the tooltip on its own makes it long and inconsistent (repo ADR 0004).

## Scope
- In:
  - Anchoring: the default tooltip follows the cursor (everywhere, world units only, or off).
  - Depth on demand (ADR 0004): a glance by default, Shift for detail, Alt for IDs and provenance. The tooltip rebuilds
    live when the modifier changes.
  - The `Augur.Provide` contract: our addons feed rows, and Augur draws them in order under the depth rules.
  - Built-in rows:
    - item: what you own (bags and bank) at a glance; item level, required level and stack size on Shift; item ID and
      icon ID on Alt.
    - unit: the unit's target at a glance, when readable; NPC ID on Alt.
    - spell, aura, mount, currency, quest, object: their ID on Alt.
- Out (v0.1):
  - Restyling the tooltip (backdrop, health bars, fonts). TipTac does that and would fight us; we keep Blizzard's look.
  - Drop sources and quest data. Questie (on Forever, `Questie_Forever.toc` 16001) already draws quest objectives and
    quest items on tooltips. A bridge that reads QuestieDB at runtime for "dropped by" is v0.2, after an in-game probe
    (open question 6). Questie's data licence is murky ("when in doubt all rights reserved"), so we don't embed it.
  - Inspecting players (spec, item level): needs an inspect queue, so it's deferred.

## Prior art (survey 2026-11-24)
| Addon | Licence | What we take |
|---|---|---|
| TipTac Reborn (frozn/TipTac, has a Forever build) | GPL-3.0 | the cursor anchor with offsets, and a modifier key that reveals hidden detail |
| idTip (silverwind/idTip, Forever TOC) | BSD-2-Clause | ID coverage per tooltip type, via `AddTooltipPostCall`. Our ID rows are written fresh; no code is copied |
| Questie / QuestieDB (Forever builds) | mixed, see Out | coexist; possible runtime bridge in v0.2 |
| Pawn, Leatrix Plus, Auctionator, Dungeon Quest Atlas | NC-ND / all rights reserved | nothing (not compatible with GPL-3.0) |

## Secret-value viability (required; see reference/secret-values.md)
| Data needed | API | Secrecy flags (tools/wowapi.py) | Display-only OK? | Mitigation |
|---|---|---|---|---|
| Tooltip type and id | tooltip data from `TooltipDataProcessor.AddTooltipPostCall` (`data.id`, `data.guid`, `data.type`) | not documented; Wuwei guards with `issecretvalue` | n/a | `issecretvalue` → the id is `nil`, and id-based rows are skipped |
| Displayed unit | `UnitTokenFromGUID(guid)` (as `TooltipUtil.GetDisplayedUnit` does) | `SecretWhenUnitIdentityRestricted`, AllowedWhenTainted | n/a | skip unit rows when the guid or token is secret |
| Unit's target name | `UnitName(unit .. "target")`, `UnitExists` | `SecretWhenUnitNameIdentityRestricted` | yes | skip the row when it is secret. In open world it shows; in restricted content it goes dark |
| NPC ID | parsed from `data.guid` | as the guid | n/a | skipped when secret |
| Owned count | `C_Item.GetItemCount(id, includeBank)` | AllowedWhenUntainted (id is never secret by then) | n/a | n/a |
| Item level, stack, required level | `C_Item.GetItemInfo(id)` (may be nil before the item is cached) | AllowedWhenUntainted | n/a | rows skipped until cached |
| Icon ID | `C_Item.GetItemInfoInstant(id)` | AllowedWhenUntainted | n/a | n/a |

Nothing here branches on combat, unit or aura data except `issecretvalue`, which is what it is for.

## Forever-specific considerations
- `GameTooltip_SetDefaultAnchor` (`Blizzard_SharedXML/SharedTooltipTemplates.lua:87` [SRC]) has no Camelot override.
  A post-hook re-owns the tooltip at the cursor with `SetOwner(parent, "ANCHOR_CURSOR_RIGHT", x, y)`; Blizzard itself
  uses that anchor type ([SRC]). World units take the same path [INFER from TipTac; TODO-INGAME item 1].
- Hooks: `TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.<Kind>, fn)`; addon callbacks run insecure
  (`forceinsecure`, `TooltipDataHandler.lua` [SRC]). The enum has Item, Spell, Unit, Object, Currency, UnitAura,
  Mount, Quest and others (`TooltipInfoSharedDocumentation.lua` [SRC]).
- Live depth: `GameTooltip:RefreshData()` exists on Mainline (no Camelot override), and rebuilds from the stored tooltip
  info. Calling it from addon code during combat could spread taint to a secure tooltip owner, so the live rebuild is
  out of combat by default [TODO-INGAME item 4].
- `MODIFIER_STATE_CHANGED (key, down)` exists (KeyBindingsDocumentation [SRC]).

## UX
- Default: the tooltip sits beside the cursor (Blizzard's `ANCHOR_CURSOR_RIGHT`). At a glance each provider shows at most 2 rows (Wuwei: the
  plan line and the short price). Below, a dim hint appears only when something is hidden: `Shift: more`.
- Shift shows the full blocks; Alt shows IDs too.
- `/augur` prints status. `/augur anchor all|world|off`, `/augur hint on|off`, `/augur live on|off`.
- Orrery (ADR 0003): Follow cursor (everywhere / world units only / off), Hint line, Live Shift/Alt while hovering.

## Data model (SavedVariables)
`AugurDB = { version = 1, anchor = "all"|"world"|"off", hint = true, live = true }`.

## Open questions / in-game verification
- [ ] 1. Hover a mob in the world, then an action button and a bag item: the tooltip sits at the cursor in each case
  (bag items use their own anchor; note what happens).
- [ ] 2. Hover Silk Cloth in your bags: the glance shows Wuwei's line and "You have N"; the hint says `Shift: more`.
  Hold Shift: the full two-house block appears without re-hovering. Hold Alt: Item and Icon IDs appear.
- [ ] 3. Hover a mob that targets you or someone else: "Target: <name>". Then inside a dungeon: the row is missing,
  not broken (secret), and there are no Lua errors.
- [ ] 4. In combat, hold Shift over an action button: no "action blocked" or taint error. (Live rebuild is off in
  combat; re-hover to see depth.)
- [ ] 5. With Questie installed: its lines and ours both show, and neither duplicates the other.
- [ ] 6. Probe for v0.2: `/dump QuestieLoader and QuestieLoader.ImportModule ~= nil` (bridge feasibility).

## Decisions
- D-001 (2026-11-24): **Integrator, not a re-implementation.** Augur anchors, layers depth, and hosts providers.
  Quest and drop knowledge stay with Questie and AtlasLoot, which have Forever builds; the survey found their data
  licences unclear or GPL-2-only. Our edge is our own data (market, recipes, fishing), which no public addon has.
- D-002 (2026-11-24): **Depth tiers and budget per ADR 0004.** Glance at most 2 rows per provider; Shift detail; Alt
  provenance. The hint line appears only when depth-1 rows are hidden; Alt is learned, not advertised, so the tooltip
  isn't permanently a line longer.
- D-003 (2026-11-24): **Anchor via a post-hook on `GameTooltip_SetDefaultAnchor`, GameTooltip only.** Shopping,
  ItemRef and embedded tooltips keep Blizzard's anchors. "world" mode applies only when the owner is UIParent or the
  WorldFrame (mouseover units).
- D-004 (2026-11-24): **Depth per tooltip.** GameTooltip follows the modifiers. ItemRefTooltip (a clicked link: you
  are deliberately looking) shows depth 1 always, and Alt adds IDs. Shopping (comparison) tooltips get no rows (as
  Blizzard and Wuwei skip sell price there).
- D-005 (2026-11-24): **Live rebuild only out of combat** (setting `live`, default on). In combat the depth is read when
  the tooltip is built.
