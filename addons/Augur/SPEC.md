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
| Item origin (D-007) | optional `Polestar.Lookup.Sources("item", id, true)` (third-party addon Lua, `reference/polestar.md`), gate `Polestar.API.version == 1` | not a Blizzard API: no secrecy flags; the argument is the plain item id (secret ids are nil by Augur) | n/a | feature-detected, `pcall`, only plain strings/numbers taken; absent, other version, error, empty or in combat = no block, no chat line; absent, other version or error also tries the private `ns.ORIGIN` snapshot if present (D-009) |
| Icon ID | `C_Item.GetItemInfoInstant(id)` | AllowedWhenUntainted | n/a | n/a |

Nothing here branches on combat, unit or aura data except `issecretvalue`, which is what it is for.

Item level line (D-006): when `data.lines[i].leftText` (secret-guarded) already matches Blizzard's `ITEM_LEVEL` format, our row is skipped.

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
- [ ] 7. (D-006/D-007) Hover a sword, then Linen Cloth, then a vendor-bought reagent, with Polestar installed. Sword: one
  `Item level N` line (not two; if two, Forever prints one itself and the dedupe misses: note the exact text via
  `/dump GameTooltip:GetTooltipData().lines[2].leftText`). Linen Cloth: `Item level 1`, `You have N`, `Shift: more`. Shift: a
  `Source` block with World drop / Drop lines (chance in %) / Vendor / Quest reward lines, capped at 5 per type with
  `+N more`. First Shift hover may hitch once (Polestar loads its Codex). Polestar's own `From ...` lines also show;
  turn them off in Polestar's settings if the duplicate bothers. Disable Polestar and `/reload`: no `Source` block and no Lua errors.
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
- D-006 (2026-12-07, owner: every item tooltip shows its item level; the rest is Shift info): **Item level is a depth-0 row.**
  `Builtins.ItemRows` shows `Item level N` at depth 0 whenever `C_Item.GetItemInfo` returns a number > 0 (0 or nil, e.g.
  not yet cached: no row; level 1 is shown, the owner asked for "always"). It is skipped when Blizzard's own tooltip
  already has an `ITEM_LEVEL` line (gear), so it is never doubled [INFER: whether Forever prints that line is
  TODO-INGAME 7]. `Requires level N` (only when > 1) and `Stacks to N` stay one dim depth-1 row. The facts provider's
  depth-0 budget (2) is now ilvl + "You have".
- D-007 (2026-12-07, same request): **Origin block from Polestar, at runtime only, depth 1.** `Origin.lua` is an optional
  adapter over `Polestar.Lookup.Sources("item", id, true)` (`direct` = straight-line travel, no route planner; the
  same call Polestar's own tooltip makes; it loads Polestar's Codex on first use and caches 5 s itself; never in combat).
  Provider `origin`, order 70: after Wuwei's prices (50), before Wuwei's Used-in (75) and IDs (90). Layout: header `Source` (gold), then per Polestar row type in the order world, drop, vendor, object,
  container, quest, gift, craft, rep, pvp, others: `World drop` · `Drop: <mob> (<chance>%) · <zone>` (an instance drop
  has no zone field: the instance is taken from the text after ` · ` in `detail`) · `Vendor: <npc> · <zone>` ·
  `Quest reward: <quest> · <zone>` · `Object: ...` · `Crafted: <profession skill>`. Within a type the best drop
  chance first. **Cap: 5 rows per type, then `+N more`.** Rows Polestar marks unavailable (level, faction, reputation)
  stay, dim, with its reason in brackets; an item whose every row is retired reads `No longer obtainable`. At depth 0
  the provider returns only the header as a hidden depth-1 row, so Augur's `Shift: more` hint is true; no Polestar =
  no row. Row fields used (verified in Polestar source, `Lookup/Sources.lua` builders): `type`, `label` (NPC, quest
  title, object name, `Tailoring 150` for crafts), `zone`, `detail` (Polestar's own localised text), `chance`
  (percent, 0-100, optional), `available`, `why`, `whyText`. Nothing from Polestar is stored in the repo (the private Mac-only snapshot fallback is D-008/D-009).
  - **Coupling risk:** `Lookup.Sources` is documented only in the source header, not in `docs/API.md`. A Polestar
    release can rename it or change the row shape; the adapter then shows nothing (guarded), but wrongly shaped
    rows would show wrong text. Re-verify after each Polestar release (reference/polestar.md).
  - **Duplicate line:** Polestar draws its own always-visible `From <source>` lines (setting `lookup.tooltip`).
    Augur does not change Polestar's settings; the owner can turn that line off in Polestar's settings, since Shift now
    shows the fuller block.
  - Player state written: none.
- D-008 (2026-12-07; restated 2026-12-07, owner via analysis D-026: "yes, snapshot Polestar and relax D-026"): **No Polestar or
  QuestieDB data in the public repo.** The origin block reads Polestar's answer at run time. Nothing from Polestar or its
  Codex is copied into anything tracked or shipped: no drop table, vendor list or quest data in the repo, a release zip,
  bob's output or the flow export. One private exception, allowed by analysis D-026 as amended: a **Mac-only, gitignored
  snapshot**, `Data/Origin.lua`, which the owner's pipeline (`wowf-analysis export-codex`, analysis D-031) writes from a
  private copy of the installed Polestar Codex. Part of that Codex is QuestieDB's (maintainers ask that it be treated as
  all rights reserved; Polestar has their agreement, we do not), hence personal use only. `.gitignore` holds the path,
  `scripts/release-addon.sh` packs `git archive` (tracked files only), and `tools/luatest/private_data_test.py` fails if
  the file or its data is ever tracked.
- D-009 (2026-12-07, same request): **Snapshot fallback for the origin block.** `Origin.lua` asks live Polestar first
  (unchanged: version gate, `pcall`, combat, secret id). Only when Polestar is absent, another API version, or its call
  errors does it read `ns.ORIGIN[itemId]` from the optional `Data/Origin.lua` (TOC entry; a missing file is fine, the table
  is nil and nothing shows). An empty live answer is still the answer: no fallback. Fallback rows go through the same
  `Format` (cap 5 per type, best chance first, `+N more`) and the header reads `Source (snapshot)` with the suffix dim, so
  the owner knows it may be stale (Codex build date is in `ns.ORIGIN_META`). Row string per item: rows joined by newline,
  `t|label|where|chance`; `where` indexes `ns.ORIGIN_PLACES` (base 36); `x` = retired; `+t|N` = N rows of type t the file
  omitted (counted in `+N more`, never drawn); decoded lazily for the hovered item only. Types: world, drop, vendor, object,
  craft, quest, gift, rep, pvp, container; `where` for a drop is the instance name or the mob's first spawn zone (Polestar
  picks the nearest spawn, so the zone can differ). Size 1.83 MB at Polestar 0.4.4.2 (19,393 items).
  - Player state written: none. Secret values: none (an item id only, plain strings from the file).
  - **What breaks:** the snapshot is a point in time, so it goes stale after a Polestar update (re-run `codex-snapshot`
    then `export-codex`); another install of Augur has no file and no fallback; the Lua file is parsed at login (~1.8 MB, a
    one-off cost of the same order as Wuwei's price table).
