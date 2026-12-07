# Polestar (third-party levelling guide addon)

What it is, what we rely on, and the contract we read in its source. Read-only reference: **no Polestar code is copied into this repo**; our addons call it at run time when the player has it installed.

Source read: `fitzforge/polestar`, branch `next`, commit 33225d7, addon version 0.4.4.2, 2026-12-07 [SRC]. Re-verify after a Polestar release; its changelog lists breaking API changes under "For guide authors".

## What it is [SRC]
- A levelling-guide addon for WoW: Forever: step-by-step guides, an arrow and travel planner, quest tracking, bag marks, gear advice, Lookup ("where does X come from"), dungeon helpers. Author: "Polestar" / fitzforge; website `github.com/fitzforge/polestar`.
- TOC: `## Interface: 16001`, `## Version: 0.4.4.2`, `## X-License: GPL-3.0-only` (`addon/Polestar/Polestar.toc`). Forever-only; satellite addons (`Polestar_Guides`, `Polestar_Nav`, `Polestar_ItemDB`, locale packs, ...) are mostly `## LoadOnDemand: 1`. Its quest database is the load-on-demand `Polestar_QuestDB`.
- Distribution: the GitHub repo and a CurseForge page (README links) [SRC]; installed by the player. We never bundle it.

## Licence [SRC: LICENSE, LICENSE-EXCEPTION.md, THIRD_PARTY.md]
- GPL-3.0 (Copyright (c) 2026 The Polestar authors) plus two section 7 permissions: distributing guide packs produced by its compiler, and skin addons that only use the documented `Polestar.Theme` API. Neither concerns us.
- Our addons are GPL-3.0 too, and only **call** its documented API at run time (`Polestar.API.*`), copying nothing; there is no licence conflict and no attribution duty beyond naming it in our docs. Do not paste its code, guide text, data or art into this repo.
- THIRD_PARTY.md shows Polestar itself bundles others' data (pfQuest MIT, Questie data with maintainers' agreement, Blizzard data tables as facts, fonts under OFL). That is their obligation, not ours: another reason not to vendor any of it.
- Its own precedent for optional integration: `## OptionalDeps: ForeverLevelingBiS`, calls guarded by version checks.

## Private snapshot (owner, 2026-12-07) [INFER]
- Augur has an optional fallback, `Data/Origin.lua`, built on the owner's Mac from the installed Codex (analysis D-031). It is gitignored and never ships: part of the Codex is QuestieDB's, which the maintainers ask be treated as all rights reserved. Keep it out of every tracked file and release (`tools/luatest/private_data_test.py`).

## Loading [SRC]
- Polestar's global is the addon namespace table itself: `Polestar = ns` (`Core/Init.lua:11`). Its documented API lives under `Polestar.API`, `Polestar.Lookup`, `Polestar.Compat`, `Polestar.Nav.API`, `Polestar.On/Off`. Everything else on the table is internal.
- docs/API.md: load after Polestar with `## Dependencies: Polestar`, or `## OptionalDeps: Polestar` when the addon also works without it. **We use `## OptionalDeps: Polestar`** (Appraiser, Wuwei; Athanor as its own spec decides). OptionalDeps only orders load; check the table at call time (it can be absent, or load-on-demand parts missing).
- Version gate (verbatim contract): `Polestar and Polestar.API and Polestar.API.version == 1`. A higher version means a caller-breaking change: ignore it, do not guess.

## The API surface we rely on [SRC: addon/Polestar/Core/API.lua, Quests/BagMarks.lua, docs/API.md]
| Call | Contract | Notes |
|---|---|---|
| `Polestar.API.version` | integer, 1 | gate everything on `== 1` |
| `Polestar.API.IsItemNeeded(itemID) -> boolean` | a quest in the log, or one ahead in the running guide, still asks for the item | returns `false` for non-numbers and when `ns.QuestDB` is missing; always a boolean. **`false` means "not known to be needed", never "safe to sell"** |
| `Polestar.API.PaintBagButton(button, bag, slot, link)` | paints Polestar's bag marks on another addon's item button | ignores non-table `button`; texture corners top-right (quest mark), top-left, bottom-left; bottom-right left free. Polestar already marks the game's own bags itself |
| `Polestar.On(message, handler) -> handle`, `Polestar.Off(handle)` | message bus; handler errors are reported, do not stop others | messages promised: `GUIDE_CHANGED(guideId\|nil)`, `STEP_CHANGED(index\|nil)`, `TABS_CHANGED(tabs, activeIndex)` |
| `Polestar.Compat.IsOnQuest / IsQuestCompleted / IsQuestReadyForTurnIn(questID)` | booleans, never nil, read the game directly | no data addon needed |
| `Polestar.Lookup.BuildGuide(kind, id) -> guide \| nil, reason` | builds a guide table; registers and opens nothing | reasons: `unknown`, `noguide`, `nosource`, or the planner's own |
| `Polestar.RegisterGuide(guide) -> true \| false, reason`, `Polestar.Engine.SetGuide(guideId)` | register, then open the guide | `ReplaceSteps` refuses (`false,"busy"`) from inside a message handler |

### Where the source differs from, or adds to, docs/API.md
1. **`IsItemNeeded` is only true while Polestar's quest tracker is running.** `Q.IsItemNeeded` is `Q.IsRunning() and (ObjectivesForItem(id) ~= nil or IsItemNeededAhead(id))` (`Quests/BagMarks.lua:43`); `Q.Start()` returns without starting when `Q.IsEnabled()` is false (`Quests/Tracker.lua:1416`). The docs only mention the load-on-demand DB. A player who switched Polestar's quest tracking off gets `false` for everything [SRC]; whether that is reachable by default is [TODO-INGAME].
2. The "ahead in the guide" half depends on the guide the player is running: with no guide open, only quests already in the log count [INFER from `Quests/Tooltips.lua:134`, `questsAhead()`; the cache is cleared on `STEP_CHANGED`, `GUIDE_CHANGED`, `QUESTDB_UPDATED`].
3. `IsItemNeeded` has no count: it says needed, not how many. A stack bigger than the quest needs (`n` in `ItemAheadList`) is not distinguishable through the public API. We therefore keep the whole stack.
4. The bag marks setting `qol.questBagMarks` hides only visuals; `IsItemNeeded` ignores it (comment in `BagMarks.lua`), so it is safe to ask even when the player hid the marks.
5. Polestar fires no message when quest *log* contents change. Its own bag marks repaint on game events; we re-ask on `BAG_UPDATE_DELAYED` / `QUEST_LOG_UPDATE` (docs) and, as a cheap extra, on its `GUIDE_CHANGED` / `STEP_CHANGED`.

## Nav API [SRC: docs/ARCHITECTURE.md "Nav API", Nav/Journey.lua]
Versioned separately: `Polestar.Nav.API.version == 1` (minor 1 adds `Target` and `Follow`). Points are `uiMapID, x, y` as 0-1 fractions (as `C_Map`/TomTom).
- `Estimate(fromMap, fromX, fromY, toMap, toX, toY) -> seconds | nil, "invalid"|"unknown"|"busy"` (travel-planner estimate; may be budget-limited: ask again next frame on `"busy"`)
- `Navigate(owner, map, x, y, title) -> boolean` (owner: non-empty string), `Cancel(owner)`, `Active() -> active, owner`
- `Target() -> t | nil` (a fresh table: `map, x, y, title, kind, quest, area, search, handedOff, next`), `Follow(owner, fn, {pin, shows})`, `Unfollow(owner)`, `Dismiss(owner)`
[TODO-INGAME] none of the Nav calls is used by us yet.

## Lookup kinds [SRC: Lookup/Sources.lua header, Lookup/Guide.lua, docs/API.md]
`Polestar.Lookup.BuildGuide(kind, id[, ranked])` for Polestar's own kinds builds the guide to **get** the entity from its best (or `ranked`) source; `Lookup.Guide(kind, id[, index])` registers and opens it (needs `lookup.enabled` and the load-on-demand `Polestar_Codex`; `"disabled"`, `"missing"` and Codex load reasons otherwise). A built guide has id `lookup/<kind>/<id>`, pack `lookup`, category `Lookup`.

| Kind | `id` is | One line |
|---|---|---|
| `item` | item ID | where the item comes from (vendor, drop, object, quest reward, craft) |
| `mount`, `pet`, `tabard` | item ID of the teaching/collectible item | same, for those item groups (a curated mount guide may exist; plain mount builds are refused: `"mount"`) |
| `recipe` | **item ID of the recipe item** (the pattern/formula/plan that teaches it), not the spell ID | how to obtain the recipe; Codex `recipe` group is item IDs (`Sources.lua` header: `"recipe"` ... "(item IDs)"). A recipe taught by a trainer has `row.recipeTrainer` instead of an item |
| `spell` | spell ID | `Lookup.Guide` maps it to the spell's teaching item and re-dispatches as that item's kind; `BuildGuide` does not |
| `npc`, `rare` | NPC ID | go to / find that NPC |
| `object`, `treasure` | game object ID | go to that spawn |
| `quest` | quest ID | the quest's guide (curated, else built) |
| `instance` | instance key (string) | go to the dungeon entrance |
| `zone` | zone key | its flight masters and inns, else its middle |
| `pickup`, `handin`, `attune` | Dungeons module keys | dungeon quest pick-up / hand-in / attunement helpers (registered planners) |

Planner kinds from other addons: `Lookup.RegisterPlanner(kind, build)`; `kind` letters only; `build(id) -> {title, steps}` or `nil, reason`. `BuildGuide` of a planner kind returns what the planner builds.
**For Athanor** ("how do I get this recipe"): `Lookup.BuildGuide("recipe", recipeItemID)` returns `nil, "unknown"` when the item is not in Polestar's Codex, `nil, "nosource"`/`"noguide"` when no guideable source exists, and `nil, "unknown"` also while `Polestar_Codex` is not loaded (`Codex()` nil) [SRC `Lookup/Guide.lua:1583`]. `BuildGuide` calls `Lookup.Sources`, which loads the Codex itself when it isn't loaded (`if not C.IsLoaded() and not C.Load()`), so it works before any Lookup window is opened [SRC `Lookup/Sources.lua:1066-1069`, commit 33225d7; in game still [TODO-INGAME]]. Trainer-only recipes have no item ID, so there is nothing to pass [INFER].

## Lookup.Sources for tooltips (Augur origin block, Augur D-007) [SRC: Lookup/Sources.lua, Lookup/Spotter.lua, commit 33225d7; in game [TODO-INGAME]]
- **Semi-internal.** `Polestar.Lookup.Sources(kind, id[, direct]) -> list, entity` is documented only in the `Sources.lua` header (ARCHITECTURE.md "Lookup"), not in docs/API.md. Gate: `Polestar.API.version == 1`, `type(Polestar.Lookup.Sources) == "function"`, `pcall`. It can change in any release; re-verify then. Confidence: [SRC] for the shape below, [INFER] that it stays.
- We call `Sources("item", itemID, true)`. `direct = true` is "tooltips": straight-line travel, no route planner. `kind` only picks the cache key and dispatch: `item`, `mount`, `pet`, `recipe`, `tabard` all take the same item path (`ITEM_KINDS`), so `"item"` suffices (Polestar's own tooltip passes the Codex record's `kind`). It loads the Codex itself (`C.Load()`) if needed (Spotter skips that in combat; we do too), caches a ranking 5 s (`CACHE_SECONDS`) keyed by kind, id and direct, and returns `{}` for unknown items.
- Row fields per type (`builders.*`): `type`, `label`, `detail` (Polestar's localised "Kind · zone" text), `zone` (place name of the nearest spawn; nil when unlocated), `chance` (percent as stored, may be nil), `available` (boolean), `why`/`whyText` (why blocked: faction, level, reputation, profession, class, `retired` = "No longer obtainable"), `price` (vendor cost in copper), `effort`/`travel`/`cost` (seconds, ranking), `guideable`, `map/x/y/f`.
  | type | `label` | `detail` | `zone` | `chance` |
  |---|---|---|---|---|
  | `vendor` | NPC name | `Vendor · <zone>` | nearest spawn zone | none (`price` = cost) |
  | `drop` | mob name | `Drop · <zone>`, or `Drop · <instance name>` for dungeon mobs | spawn zone; **nil for an instance drop** | drop % (0-100) |
  | `object` | object name | `Object` / `Treasure` · zone | spawn zone | % |
  | `quest` | quest title | `Quest reward [choice] · <zone of the giver>` | giver's zone | none |
  | `world` | `World drop` | `World drop · Level a-b` when known | none | none |
  | `craft` | `<Profession> <skill>` | `Crafted` | none | none |
  | `container`, `gift`, `rep`, `pvp` | item/NPC/faction name | kind text | usually none | % for containers |
  `list` is ranked: available rows first, then travel + effort, so a **common item can have dozens of drop rows**: cap what you print.
- Retired items: the rows exist with `why == "retired"`. Polestar's own tooltip checks the Codex record's `status` instead and prints "No longer obtainable".
- Polestar's own tooltip lines (`From <label>` + detail, one per source type, at most 2) are behind its setting `lookup.tooltip`. We never touch Polestar's settings or SavedVariables; the owner turns the duplicate off there.

## Not used / decided against
- `PaintBagButton` for Appraiser: Appraiser draws its own top-right verdict tag on Blizzard's own bag buttons, which Polestar already marks itself with a top-right quest mark. Calling it would stack two marks in one corner [INFER]; skipped (Appraiser D-013).
