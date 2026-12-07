# Athanor: spec (0.4.0, 2026-12-07)

> The athanor is the alchemist's furnace: even, patient heat, fed cheaply, that carries the work to completion. Athanor feeds a profession the cheapest fuel that still raises it.

## Problem
Levelling a profession on Forever means guessing:
- which recipe to craft at each skill point;
- how many crafts the next points will take as recipes go yellow and green;
- whether to buy materials or disenchant fodder;
- which house sells them cheaper.

Levelling guides list one route with fixed shopping lists, priced for some other server's economy. The owner is levelling Enchanting now, buying cheap AH greens as disenchant fodder, by feel.

We already hold what a guide lacks:
- **Live prices at both houses:** the AH archive (`wowf-ah-analysis`).
- **Forever's own game tables:** every recipe with its reagents and skill thresholds (DB2 via wago.tools).
- **An exit-value model:** for any item, the best of disenchant, AH resale and vendor (Wuwei D-052, `transform.Valuer`).

**Athanor** turns these into a **cheapest expected-cost route** from your current skill to your current cap. It shows the route beside the profession window: what to craft, how many times, what to buy and where, and what it will cost.

## Scope
- **In (v0.1):**
  - **Crafting professions:** Enchanting (first), Tailoring, Alchemy, Blacksmithing, Leatherworking, Engineering.
  - **Mining:** smelting is a craft and raises Mining.
  - **Secondaries:** Cooking and First Aid.
  - **Owner choices (2026-11-20):** buy at both houses; value outputs at their best exit (disenchant, AH net of cut with a flooding haircut, or vendor); show the route in a panel docked to the profession window.
- **In (v0.2):**
  - **Profit view:** known recipes whose output sells for more than its reagents, skill-ups ignored, ranked by profit per day (D-006).
  - **Cooldowns view:** each of your characters' cooldown recipes, when it is ready, and what one craft is worth today (D-009).
  - **Shopping list for Wuwei:** the route's purchases in `AthanorDB.shopping` (D-010).
- **In (v0.4):**
  - **Options per step:** the three cheapest recipes for each step's skill band, with their cost per point (D-014).
  - **Cost per point first:** the decision number leads every step and the header (D-015).
  - **Exit paths:** for what a step makes, every exit (vendor, disenchant, each house's AH net and how much it takes) and the one the plan assumes (D-016).
  - **Exit switches:** turn the auction house, disenchanting or vendoring off; the route, profits and cooldown values follow (D-017).
  - **Missing recipes:** unlearned recipes in the route or its options are marked, with how to get them: trainer (learn skill and cost), recipe item (its AH price at each house), the game's own source text (D-018).
  - **Polestar (optional):** "Guide me" to a missing recipe, where it comes from as text, and the route as a Polestar guide (D-019, D-020).
- **Out:**
  - Gathering (Herbalism, Skinning, Mining by node) and Fishing: they level by routes, not by gold.
  - Auto-crafting, crafting queues and any protected call: crafting stays your click in Blizzard's UI.
  - An AH shopping panel and tooltip lines (owner chose the profession panel only; Wuwei's tooltip already shows prices).
  - Trainer gold costs: the game tables don't carry them; they're a known constant per tier.

## Design principles
1. **The pipeline prices, the addon plans.** Pricing (AH depth, vendor reagents, disenchant fodder, exit values) needs the archive, so it lives in the pipeline. The *route* depends on your current skill and which recipes you know, which only the client knows. So the addon runs one small, deterministic planner over pipeline numbers (D-001). Wuwei's "no in-game modelling" rule is relaxed here, and only this far.
2. **Expected cost, not a script.** Each skill point costs (net cost of one craft) / (chance that craft gives a point). The route is whichever recipe minimises that at each point, so it follows prices as they move instead of a guide's fixed list.
3. **Show what the number is.** Every figure shows its house and how old its prices are. A guess (yellow and green chances, thin AH depth) is labelled as one.
4. **Quiet.** Athanor appears only with the profession window. No chat spam, no sounds.

## Secret-value viability (build 1.60.1.70959, tools/wowapi.py)
None of the needed data is secret. Professions are a "crafting" archetype: ✅ High in reference/secret-values.md.

| Data needed | API | Secrecy flags | Display-only OK? | Mitigation |
|---|---|---|---|---|
| Professions you have | `GetProfessions()`, `GetProfessionInfo(index)` (C globals, in GlobalAPI.lua; the Camelot ProfessionsFrame calls `GetProfessions` itself) | none documented | n/a | `C_TradeSkillUI.GetProfessionInfoBySkillLineID` as the documented path |
| Skill and cap of the open profession | `C_TradeSkillUI.GetBaseProfessionInfo()`, `GetChildProfessionInfo()` → `ProfessionInfo.skillLevel`, `maxSkillLevel`, `skillModifier` | none (no SecretReturns) | n/a | — |
| Recipes known | `C_TradeSkillUI.GetAllRecipeIDs()` (undocumented, in GlobalAPI.lua, P-009); `GetRecipeInfo(id)` → `learned`, `relativeDifficulty`, `maxTrivialLevel`, `numSkillUps`, `canSkillUp` | SecretArguments=AllowedWhenUntainted (default) | n/a | Blizzard's own list uses `GetFilteredRecipeIDs` (Blizzard_Professions.lua:847); fall back to it if `GetAllRecipeIDs` is missing [TODO-INGAME] |
| Reagents per recipe | `C_TradeSkillUI.GetRecipeSchematic(id, false)` | default | n/a | The pipeline ladder carries reagents too; the client is a cross-check |
| Bag and bank counts | `C_Item.GetItemCount(id, true)` | default | n/a | — |
| Open a recipe in the window | `C_TradeSkillUI.OpenRecipe(id)` | default, no HasRestrictions | n/a | — |
| Trainer learn levels and costs | `GetNumTrainerServices`, `GetTrainerServiceInfo(i)`, `GetTrainerServiceSkillReq(i)`, `GetTrainerServiceCost(i)`; events `TRAINER_SHOW`, `TRAINER_UPDATE` | none | n/a | — |
| What vendors really sell | `GetMerchantNumItems`, `GetMerchantItemID(i)`, `C_MerchantFrame.GetItemInfo(i)` → `price`, `stackCount`, `numAvailable`, `hasExtendedCost`; events `MERCHANT_SHOW`, `MERCHANT_UPDATE` | none | n/a | limited stock and extended-cost items are ignored |
| Craft outcomes (skill-up rate fit; cooldown casts, D-009) | `TRADE_SKILL_CRAFT_BEGIN(recipeSpellID)`; `UNIT_SPELLCAST_SUCCEEDED(unit, castGUID, spellID)` via `RegisterUnitEvent(…, "player")` | UNIT_SPELLCAST_SUCCEEDED: **SecretWhenUnitSpellCastRestricted** | logged and used for cooldown times, never displayed raw | `issecretvalue(unit)`/`(spellID)` tested before any comparison (P-017); a secret cast is dropped |
| Recipe cooldowns (D-009) | `C_TradeSkillUI.GetRecipeCooldown(recipeID)` → `cooldown` (seconds left, nil when ready), `isDayCooldown`, `charges`, `maxCharges`: **undocumented** (P-009; signature from `Blizzard_ProfessionsTemplates/Blizzard_Professions.lua:1571` and `…RecipeSchematicForm.lua:568`, no Camelot override touches it) | **unknown** | n/a (logic) | `pcall`; every return tested with `issecretvalue` before any comparison (P-017); a secret or failed read changes nothing. Casts (above) set the time from the DB2 cooldown as a fallback |
| Which character this is (D-009, D-010 `char`) | `UnitName("player")`, `GetNormalizedRealmName()` | UnitName: **SecretWhenUnitNameIdentityRestricted**; realm: none | n/a | both `pcall`ed and tested with `issecretvalue` first; a secret or missing name or realm gives no key and records nothing |
| Someone else's recipes on screen (D-012) | `C_TradeSkillUI.IsTradeSkillLinked()`, `IsTradeSkillGuild()`, `IsTradeSkillGuildMember()` (undocumented, P-009; called by `Blizzard_ProfessionsTemplates/Blizzard_Professions.lua:281,378`); `IsNPCCrafting()` → bool (documented) | unknown / none | n/a | each feature-detected, `pcall`ed, secret-tested; only a plain `true` counts |
| Profession data loaded (D-009) | `C_TradeSkillUI.IsTradeSkillReady()` (undocumented, P-009; `Blizzard_Professions.lua:285`) | unknown | n/a | `pcall` + `issecretvalue`; gates whether a bare "ready" read may shorten a stored cooldown |
| Server clock | `GetServerTime()` | none | n/a | cooldown ready times and the shopping list's `at` are server time |
| Where an unlearned recipe comes from (D-018) | `C_TradeSkillUI.GetRecipeSourceText(recipeID)` → string: **undocumented** (P-009; `in_GlobalAPI` true). Blizzard's own schematic form calls it for an unlearned recipe and shows it in the "unlearned recipe" tooltip (`Blizzard_ProfessionsTemplates/Blizzard_ProfessionsRecipeSchematicForm.lua:640-664`; the shared XML's `RecipeSourceButton` loads on Forever, the Camelot override only resizes) [SRC] | **unknown** | yes (display only) | feature-detected, `pcall`ed, `issecretvalue` first, then `type == "string"`; a secret, error or nil shows nothing. Cached per recipe for the session |
| Zone name of a Polestar goal's map (D-019) | `C_Map.GetMapInfo(uiMapID)` → `UiMapDetails.name` | SecretArguments=AllowedWhenUntainted, MayReturnNothing | yes | `pcall`, `issecretvalue` + type test on the name |
| Polestar (optional, D-019/D-020) | `Polestar.API.version == 1`, `Polestar.Lookup.BuildGuide`, `.RegisterPlanner`, `Polestar.RegisterGuide`, `Polestar.Engine.SetGuide`, `Polestar.API.ReplaceSteps` (another addon's Lua: docs/API.md, reference/polestar.md) | none (plain Lua tables) | n/a | checked at call time, every call `pcall`ed, every field type-checked before use; version ≠ 1 = absent |
| Profession window open/close and updates | events `TRADE_SKILL_SHOW`, `TRADE_SKILL_CLOSE`, `TRADE_SKILL_LIST_UPDATE` (UniqueEvent), `SKILL_LINES_CHANGED`; `ProfessionsFrame` OnShow/OnHide hooks | none | n/a | `Blizzard_Professions` is LoadOnDemand: hook via `EventUtil.ContinueOnAddOnLoaded("Blizzard_Professions", …)` |

## Forever-specific considerations (reference/forever-vs-mainline.md)
- The profession window is the Mainline `ProfessionsFrame` with a Camelot override:
  - `Blizzard_Professions/Camelot/Blizzard_ProfessionsFrame.lua` sets `professionsFrameWidthOverride = 750`;
  - it builds the right-hand tabs from `GetProfessions()`;
  - the Camelot XML replaces the family XML (`ExcludeLoadGameType camelot`).
- There is no `ProfessionsBookFrame`.
- Athanor anchors its panel to `ProfessionsFrame`'s right edge and writes no Blizzard frame state (no taint into the crafting page).
- Recipe colours come from DB2 `SkillLineAbility` thresholds (reference/professions.md). The yellow/green skill-up chance is the classic prior (grey − s)/(grey − yellow) until the craft log calibrates it (D-004) [TODO-INGAME].

## UX
A panel docked to the right of `ProfessionsFrame`, shown while it is open, for the profession on screen:

```
 Athanor · Enchanting 112 / 150                     [Route][Profit][Cooldowns][Polestar]
 To 150: ~41 crafts · ~1g 85s · 4s 87c/pt                    (exits: AH, DE, vendor)
 prices Horde 3h · Blackwater 1h
 ───────────────────────────────────────────────────────────────────────────────
 ■ 112→125  9s/pt  Enchant Bracer - Minor Stamina ×16                     [?][Open]
            buy 16 Strange Dust 7s (Horde) · have 4
            or: Enchant Cloak - Minor Agility 11s/pt · Enchant Boots - … 14s/pt (recipe)
 ■ 125→140  12s/pt  Lesser Mystic Wand ×19                                 [?][Open]
            buy 19 Lesser Magic Essence 21s (Blackwater) · …
            sells: Horde 6 × 1s 2c, vendor 13 × 20c · or: Runed Silver Rod 15s/pt
 ■ 140→150  15s/pt  Enchant Bracer - Lesser Stamina ×12 · learn at trainer (140, 1g)
 ───────────────────────────────────────────────────────────────────────────────
 Step 125→140 · Lesser Mystic Wand · 12s/pt (expected cost per skill point)
 Makes Lesser Mystic Wand ×19 · exits: Horde 1s 2c (≤6) · Blackwater 90c (≤3) · disenchant: no · vendor 20c
 Plan sells: Horde 6, vendor 13 → ~49c each
 Options for 125→140 (cost per point):
  1. Lesser Mystic Wand  12s/pt  (planned)
  2. Runed Silver Rod  15s/pt  from 130
  3. Enchant Boots - Minor Stamina  18s/pt · missing: Formula: Enchant Boots - Minor Stamina
 Formula: Enchant Boots - Minor Stamina · Horde 1g 20s (2 listed) · Blackwater none
    from: Vendor: <NPC> · Zone: <zone>   (the game's text)                      [Guide me]
    Polestar: vendor <NPC> (<zone>)
```

- **Steps:** consecutive skill points with the same best recipe, merged. Each step is three lines:
  1. its colour and range, **the expected cost per skill point** (gold; green with a `+` when the step earns, D-015), the recipe and the expected crafts, and a learn marker when the recipe isn't known (D-018);
  2. the shopping line: reagents short of your bags, with the cheapest source and house;
  3. the options line (D-014): the other two of the three cheapest recipes for the band, with their cost per point and `(learn)`/`(recipe)` when missing; for a step that makes an item, first what the plan sells it for (D-016).
- **Buttons:** **Open** selects the recipe in Blizzard's window (`OpenRecipe`). An unlearned trainer recipe says **Learn** (visit a trainer) and is planned only when `includeTrainer` is on (default on). **?** selects the step for the detail pane (again: closes it).
- **Detail pane** (route view, under the steps; D-014, D-016, D-018, D-019): for the selected step, every exit of what it makes (each house's AH net and how many it takes, disenchant, vendor; `(off)` for a switched-off exit), what the plan sells where, the three options with their cost per point, and for each missing recipe among them how to get it: trainer learn skill and cost, or the recipe item with its AH price at each house (and a vendor price once a merchant scan saw it), the game's source text and Polestar's source. **Guide me** (with Polestar) builds Polestar's guide to the first missing recipe item and opens it with the arrow.
- **Polestar** (header button, with Polestar only): shows the route as a Polestar guide (D-020).
- **Slash:**
  - `/athanor`: toggle the panel;
  - `/athanor target N`: plan to skill N instead of the cap;
  - `/athanor house both|horde|blackwater`: which houses to buy from;
  - `/athanor trainer on|off`: plan with unlearned trainer recipes;
  - `/athanor exit ah|de|vendor on|off`: which exits products may take (D-017); `/athanor exit` prints them;
  - `/athanor view route|profit|cooldowns`: switch the panel's view;
  - `/athanor polestar`: show the route as a Polestar guide (D-020);
  - `/athanor cd`: print your characters' cooldowns to chat (all of them);
  - `/athanor cd forget NAME`: drop a character's cooldown records (name or Name-Realm);
  - `/athanor debug`: prints the route's first 12 steps to chat.
- **Learn markers:** `learn at trainer` when a trainer visit recorded the learn skill (with it and the cost: `learn at trainer (140, 1g)`); `learn at trainer (~level)` when it is estimated (D-003).
- **Disenchant steps** name a cheap fodder item to buy instead of a reagent line.
- **View switch (D-007):** three buttons under the header: **Route** (above), **Profit**, **Cooldowns**. `/athanor view route|profit|cooldowns` does the same; the choice is saved.

Profit and Cooldowns (illustrative numbers):
```
 Profit: 3 known recipes beat their reagents (per day: one day of AH sales)
 ■ Transmute: Arcanite  +17s/craft · ~8s 50c/day (0.5 crafts)                [Open]
      sell: Horde · cooldown 2d 0h · Thorium Bar (Horde), Arcane Crystal (Blackwater)
 ■ Bound Elixir  +6c/craft · ~6s/day (100+ crafts) · no AH demand             [Open]
      sell: vendor (BoP) · Empty Vial (vendor)
 ■ Minor Healing Potion  +7c/craft · ~85c/day (12.5 crafts)                  [Open]
      sell: Horde, Blackwater · Peacebloom (Horde), Silverleaf (Horde), Empty Vial (vendor)
 ─────────
 Cooldowns: 1 ready of 3, across your characters
 ■ Alt  Mooncloth  ready
      today +12s (Horde)
 ■ Me  Transmute: Arcanite (+1 sharing it)  in 2h 0m                          [Open]
      today +17s (Horde)
```
- **Profit rows:** profit per craft and per day (with the crafts per day; `100+` when the daily clamp applies), every exit that takes a share (houses best first, then vendor or disenchant), `(BoP)` for bind-on-pickup outputs, the cooldown if any, each reagent's cheapest source. "No AH demand" marks an output that only sells to a vendor or as disenchant materials. The header says `top 9` when more recipes qualify.
- **Cooldown rows:** one per character and cooldown (a shared category such as the transmutes is one row: `(+N sharing it)`), `ready` / `in 5h 12m` / `unreadable: a craft sets it`, and the best value today among the recipes of that cooldown. **Open** appears only for this character's recipes of the profession on screen. The panel shows 9 and says `+N more: /athanor cd`; `/athanor cd` prints every row in chat, with the window closed too.

## Data contract: `Data/Ladder.lua` (generated by `wowf-analysis export-addon`, gitignored)
Flat arrays keep the file small (~650 KB; cap 1.5 MB in cli.py) and fast to load.
```lua
ns.LADDER = {
  generated = "…Z", build = "1.60.1.70959", houses = { 114, 117 }, demandDays = 3,  -- days of sales c<h> covers
  prices = { [114] = "…Z", [117] = "…Z" },                -- snapshot time per house
  professions = { [333] = "Enchanting", … },
  de = { [114] = { cum, net, item, skill, … }, … },        -- Disenchant: cumulative fodder count, net copper per cast, item, DE skill
  recipes = {
    [7418] = { p = 333, n = "Enchant Bracer - Inferior Stamina", y = 20, g = 22, gr = 25,  -- yellow / green / grey
               s = "auto" | "trainer" | "item", l = 1,     -- source; l = learn skill when known (item recipes: RequiredSkillRank)
               pi = 6375,                                  -- item recipes only: the recipe item that teaches it (D-018, pipeline D-029)
               o = itemID, q = 1,                          -- output and quantity; nil for enchants
               r = { item, qty, item, qty, … },            -- reagents
               t = { "Runed Copper Rod" },                 -- tools
               cd = 82800, cc = 310 },                     -- cooldown seconds; shared category (D-009); both absent if none
  },
  items = {
    [10940] = { n = "Strange Dust", v = 0,                 -- v: vendor buy price (vendor items are never priced from the AH)
                vs = 0,                                    -- vendor sell price
                [114] = { cum, price, … },                 -- AH depth ladder (cumulative units, unit price)
                f114 = { cum, effPrice, fodderItem, skill, … },  -- buy-and-disenchant ladder
                a114 = 0, c114 = 0,                        -- AH exit (D-011): net of cut and lost deposits; you can move c units (your share of demandDays of sales)
                d114 = 0,                                  -- disenchant value per unit; absent for no-disenchant items
                b = 1,                                     -- output binds on pickup: never an AH exit (D-008)
                y = { mat, hundredths, … } },              -- fodder items only: expected units of each mat per disenchant (D-010)
    [6375] = { n = "Formula: …", vs = 0, [114] = { cum, price, … } },  -- recipe items (D-029): name, AH depth ladder per house when listed
  },
}
```
All money is integer copper. A missing key means not available there. Since 0.4.0 (pipeline D-029) item-taught recipes carry `pi` and the recipe items are in `items` with their AH depth ladders; an older ladder without them still loads (the recipe-item line then says the recipe's name only).

## Data model (SavedVariables `AthanorDB`)
`{ version = 1, shown, includeTrainer, house = "both"|114|117, exits = { ah = bool, de = bool, vendor = bool } (D-017; all true by default), target = { [prof] = N }, trainer = { [spell] = { skill, cost, level, at } }, trainerSeen = { [prof] = skill }, vendor = { [item] = copper }, log = { "time spell skillBefore skillAfter", … }, view = "route"|"profit"|"cooldowns", chars = { ["Name-Realm"] = { name, realm, cd = { [spell] = readyAt } } }, shopping = { … } }` (log capped at 5000 lines). `readyAt` is server time; -1 = known, not read yet. SavedVariables are account-wide, so `chars` spans your characters.

### Shopping-list contract (D-010; read by Wuwei, keep this shape)
```lua
AthanorDB.shopping = { at = GetServerTime(), prof = 333, name = "Enchanting", char = "Name-Realm",
  items = { { id = itemID, qty = unitsToBuy, house = 114 | 117 | nil, src = "ah" | "de" | "vendor", via = fodderItemID | nil }, … } }
```

## Open questions / in-game verification
- [ ] [TODO-INGAME] The panel appears beside the profession window, follows tab switches (Enchanting ↔ Tailoring), and hides with it.
- [ ] [TODO-INGAME] `GetAllRecipeIDs()` returns the open profession's recipes (learned and unlearned); `learned` is right.
- [ ] [TODO-INGAME] Enchanting's skill reads from the child line (2940) or the base (333); the header matches the window.
- [ ] [TODO-INGAME] Colours in the panel match the recipe list's colours at your skill (DB2 thresholds hold on Forever).
- [ ] [TODO-INGAME] A trainer visit fills `AthanorDB.trainer` (`/dump AthanorDB.trainerSeen`) and the markers switch from `~level` to exact.
- [ ] [TODO-INGAME] A reagent vendor visit fills `AthanorDB.vendor` with the reagents it sells.
- [ ] [TODO-INGAME] Crafting appends one log line per craft; Create All logs each craft.
- [ ] [TODO-INGAME] Disenchant at skill < 20 gives points (orange) and the DE skill gate on fodder (DB2 says 0; classic bands applied).
- [ ] [TODO-RESEARCH] Fit the yellow/green rate from the craft log after ~200 crafts (D-004).
- [ ] [TODO-INGAME] The Route / Profit / Cooldowns buttons switch the view; the choice survives `/reload`.
- [ ] [TODO-INGAME] `GetRecipeCooldown` on Forever: with Alchemy open after a transmute, `/dump C_TradeSkillUI.GetRecipeCooldown(17187)` returns seconds left (not nil) and the Cooldowns view says `in …` matching the recipe page's "Cooldown remaining". `/dump issecretvalue(C_TradeSkillUI.GetRecipeCooldown(17187))` is false out of combat.
- [ ] [TODO-INGAME] DB2 cooldowns hold on the server: transmutes share one cooldown (category 310: a transmute puts the others on cooldown too), Mooncloth ~4 days (DB2 says 95 h).
- [ ] [TODO-INGAME] A second character's cooldowns appear after you open its profession window once (`/dump AthanorDB.chars`). `/athanor cd forget NAME` removes one.
- [ ] [TODO-INGAME] `/dump C_TradeSkillUI.IsTradeSkillReady()` is true with your profession open. Right after a transmute, the Cooldowns row says `in 23h …`/`in 1d 22h`, not `ready`, also after `/reload`.
- [ ] [TODO-INGAME] Linking another player's profession (or a guild/NPC crafting list) writes nothing: `AthanorDB.shopping.at` and `AthanorDB.chars` don't change, no craft-log line.
- [ ] [TODO-INGAME] `/dump AthanorDB.shopping` after opening a profession lists the route's purchases with houses, sources and `char`; buying a reagent with the window closed lowers its `qty` (bag update). Wuwei's Shop tab reads it.
- [ ] [TODO-INGAME] A Profit row's Open selects the recipe; a bind-on-pickup product is labelled `(BoP)` and sells at vendor or disenchant.
- [ ] [TODO-INGAME] (0.4.0) Each step shows its cost per point first and an options line; `?` opens the detail pane with the exits, the three options and, for a missing recipe, the recipe item's AH prices. Clicking `?` again closes it.
- [ ] [TODO-INGAME] (0.4.0) `/run print(C_TradeSkillUI.GetRecipeSourceText(SPELL))` with the profession open, for an unlearned recipe of it (SPELL = a recipe spell ID from `/athanor debug` or the ladder): prints the same text as Blizzard's "unlearned recipe" tooltip (vendor/zone or drop). Then for a recipe of another profession: nil or text? And `/dump issecretvalue(C_TradeSkillUI.GetRecipeSourceText(SPELL))` is false.
- [ ] [TODO-INGAME] (0.4.0) Forever hides unlearned recipes in the list (`SetShowUnlearned(false)`, Camelot override). `/dump #C_TradeSkillUI.GetAllRecipeIDs()` still counts the unlearned ones, and `GetRecipeInfo(id).learned` is false for them (else every item recipe reads as missing, which is still right, and the trainer markers too).
- [ ] [TODO-INGAME] (0.4.0) `/athanor exit ah off`: the route changes where an AH exit made a step cheap (e.g. a wand step), the Profit view drops AH sales, the header says `exits: DE, vendor`; `/reload` keeps it; the Orrery rows show the same state.
- [ ] [TODO-INGAME] (0.4.0) With Polestar 0.4.4.x: the detail pane's `Polestar:` line names a vendor or drop for a missing recipe item; **Guide me** opens a Polestar tab for the recipe item with the arrow. Without Polestar (disabled): no Polestar button, no `Polestar:` line, no errors.
- [ ] [TODO-INGAME] (0.4.0) **Polestar** (header) opens an `Athanor: <profession>` guide whose steps are the route's (buy, learn, craft until skill N); crafting to the step's skill ticks its craft goal; buying a reagent re-sends the steps without losing the tab's place.

## Decisions
- D-001 (2026-11-20): **Planner in the addon, prices in the pipeline.** The route depends on your skill and known recipes, which only the client knows, and changes at every skill-up. Exporting your recipe list to the pipeline and back would make the plan a /reload behind. The planner is a per-skill-point argmin over at most a few hundred recipes: deterministic, testable offline, cheap. All pricing judgement (depth, vendor reagents, fodder, exit haircuts) stays in the pipeline.
- D-002 (2026-11-20): **Score and route.** For each skill point the planner picks the eligible recipe minimising expected cost per point: cost / P for a cost, the cost itself for a profit (a profit is earned per craft, not per point, so it isn't divided by P), ties to the higher P. Consecutive points with the same winner merge into one step. P = 1 at orange, (grey − s)/(grey − yellow) at yellow/green, 0 at grey. Reagent prices depend on the quantity bought, so the planner runs twice: the second pass prices each reagent at the quantity the first pass planned. Buying walks one combined order book, cheapest first: each house's AH listings plus, for an enchanter, buy-and-disenchant fodder whose DE skill gate you meet. Vendor-sold reagents are always priced at the vendor (a listed Copper Rod on the AH is a trap).
- D-003 (2026-11-20): **Learn levels.** DB2 doesn't carry trainer learn levels, and recipes with no teaching item can't be told apart from quest or drop recipes. A trainer visit records each service's learn skill and cost (exact: `learn`). Until then, the estimate is yellow − (grey − yellow), floored at 1 (`learn~`). A scanned trainer that listed recipes up to skill S and didn't list a recipe estimated ≤ S rules that recipe out. Without a visit, high-end routes may name drop patterns (e.g. late Tailoring); visit a trainer once per tier.
- D-004 (2026-11-20): **Craft log.** One line per successful craft: time, spell, skill before and after. It is never shown in game; the pipeline fits the real yellow/green skill-up rate from it later. The cast event can carry secrets, so it is tested with issecretvalue first.
- D-005 (2026-11-20; exit price and volume superseded by D-011): **Exits are demand-capped.** A levelling run makes far more of an output than the AH buys. Each house's AH exit (net of cut × 0.85) covers at most three days of that item's sales. The rest is valued at the floor: disenchant (enchanters only; no-disenchant items such as the enchanting wands have none, ItemSparse Flags_0 & 0x8000) or vendor. Before this, levelling routes showed impossible profits from flooding thin markets.
- D-006 (2026-11-20, revised after review): **Profit view: the best daily quantity, not the whole day or nothing.** Known recipes only (learned, or learned with the profession), any colour: skill-ups are ignored. Enchants are excluded: they make no item, and whether an enchant scroll can be made and sold is unverified. For n crafts a day, profit(n) = revenue(n) − n × reagent cost(n). Revenue fills the AH houses whose net price (a<h>) beats the floor, best first, each up to one day of what you can move there (c<h> / demandDays), and sends the rest to the floor (vendor, or disenchant for an enchanter). Reagents are bought cheapest first for n crafts (the route's order book). Revenue is concave and cost convex in n, so the best n is at a breakpoint: 1, each house's cumulative capacity ÷ q, each reagent book step ÷ qty, or the cap. The cap is the smallest of DAY_CRAFTS (100: past that the row says `100+ crafts`), the cooldown (86400 / cd) and the crafts the reagents listed now can supply (never below one). Ties go to fewer crafts. Per craft = profit(n) / n; rows rank by profit per day, then per craft. Why: the first version priced a whole day of demand or nothing, so a recipe profitable at 5 crafts vanished when 12 weren't, and a profitable vendor or disenchant floor was ignored once any house counted. Selling past the demand only lowers the price (D-005/D-011), which the house capacities encode.
- D-007 (2026-11-20): **One panel, three views.** Route, Profit and Cooldowns share the docked panel and its rows; buttons under the header switch them and the choice is saved (`view`). The route is computed on every refresh whatever the view, because the shopping list (D-010) follows the route, not what's on screen. No new frames hooked; still only `OpenRecipe`.
- D-008 (2026-11-20): **Bind-on-pickup outputs never get an AH exit.** ItemSparse `Bonding` = 1. Before 0.2.0 the pipeline was right only by accident: a BoP item has no listings, so no price, so no exit. Now `skillup.ah_exit` refuses one for a BoP output and `ladder_lua` drops any a/c it is handed for one (tested both ways), and the item carries `b = 1` so the Profit view can say `(BoP)`. Vendor and disenchant values stay: BoP items can be vendored and disenchanted.
- D-009 (2026-11-20, revised after review): **Cooldowns: DB2 for the length, the client for the state, per character.** The pipeline exports each recipe's cooldown (`cd`, seconds: the longer of SpellCooldowns `RecoveryTime` and `CategoryRecoveryTime`) and shared category (`cc`: SpellCategories `Category`, only when a category time applies). In game, on every `TRADE_SKILL_LIST_UPDATE` of your own profession (D-012), each known cooldown recipe is read with `C_TradeSkillUI.GetRecipeCooldown` (what Blizzard's own crafting page uses; undocumented, so pcalled and every return secret-tested, P-009/P-017): ready = now + seconds left, ready now when a charge is left. A bare nil ("ready") is weaker evidence: it may move a stored future time earlier only after the API has returned a running cooldown this session or while `IsTradeSkillReady()` is true, and never within 10 s of a cast; otherwise a missing answer would erase the cast's record. A craft's `UNIT_SPELLCAST_SUCCEEDED` (secret-tested) sets now + cd for the spell and every known spell of its category. Records of the open profession's recipes missing from a non-empty known list are pruned; `/athanor cd forget NAME` drops a character. Records live in account-wide `AthanorDB.chars["Name-Realm"]` (your own characters, local only); a secret or missing name or realm records nothing. The view shows one row per character and category (or lone spell): the category's latest ready time, its best value today (one craft at its best exit minus reagents, losses shown), and the header counts cooldowns, not recipes. Not `C_Spell.GetSpellCooldown`: it is SecretWhenCooldownsRestricted (secret in any combat) and unverified for trade spells. A character's cooldowns are known only after its profession window has been opened once (or a craft seen).
- D-010 (2026-11-20, revised after review): **Shopping list for Wuwei.** `AthanorDB.shopping` (shape above; contract shared with Wuwei: additive changes only) is rewritten on every panel refresh with your own profession on screen (any view), and on every bag change after the window closes, from the last own profession seen, so buying at the AH shrinks it. `char` = `UnitName("player") .. "-" .. GetNormalizedRealmName()` (both secret-tested) lets Wuwei show it only to the character it was planned for. Items: per reagent, the units the route's visible steps (the first 9) need beyond your bags and bank (`GetItemCount(id, true)`, consumed step by step as the route text does), summed over the steps, then bought in one cheapest-first walk of the combined book (`Planner.Fills`), one entry per (id, src, house, via). `qty` is always what you buy: for `src = "de"` it counts the fodder items `via` to buy at `house` and disenchant for `id` (units of `id` ÷ the expected yield per disenchant, rounded up). A "de" fill whose fodder yield is unknown can't be counted in fodder items, so its units are listed as `"ah"` with no house (buy `id` anywhere). Vendor entries have no house; an item nothing sells is `"ah"` with no house. Disenchant steps add nothing (their fodder is a choice among items, not a reagent). An empty route writes an empty list. A harness test feeds the list through Wuwei's `Shop.Read`/`Shop.Build`.
- D-011 (2026-11-20): **One exit model for every addon: the share you can sell, net of deposits.** `a<h>` and `c<h>` now come from the pipeline's shared `demand.py` (also used by Appraiser) instead of a local 0.85 haircut over three days of sales. `c<h> = demand.cap(perDay10)`: DEMAND_SHARE (0.25) of DEMAND_DAYS (3) days of inferred sales, at least one unit when any sale was seen. `a<h> = demand.ah_net(price, vendor, house)`: the sale price net of the cut, minus the deposits expected to be lost to expiries before a sale (`deposit_cost_per_sale` at the realised sell-through), 0 when that isn't positive (P-014). `demandDays` is exported from `demand.DEMAND_DAYS`. Why: inferred demand counts vanished listings, which still include cancels, reposts and expiries; one seller gets a share of the market, not all of it; and on Blackwater the deposit can eat the margin, so it is part of the exit price. DEMAND_SHARE is speculative until Wuwei's ledger calibrates sell-through. The BoP guard (D-008) stays. Since 2026-11-20 the sell-through in `ah_net` is per house, calibrated from the owner's mail invoices on every export (`demand.calibrate`, Appraiser D-010); the Ladder format is unchanged.
- D-012 (2026-11-20): **Someone else's recipes write nothing.** A linked profession, a guild's list or an NPC's crafting (`IsTradeSkillLinked`, `IsTradeSkillGuild`, `IsTradeSkillGuildMember`, `IsNPCCrafting`; feature-detected, pcalled, secret-tested, only a plain `true` counts) still shows a plan, but writes no cooldowns, shopping list or craft-log line, and doesn't replace the remembered own profession. Why: those lists aren't this character's known recipes, so cooldowns would be attributed to the wrong character and the shopping list would plan someone else's route.
- D-013 (2026-11-24): **Settings in the Orrery menu (repo ADR 0003).** The slash handler became `Do(cmd, arg)`; `/athanor` and every Orrery row call it, so the menu prints the same lines and refreshes the panel the same way. Rows: Panel (the bare command toggles, so the row calls it only when the state differs), View (route/profit/cooldowns), Buying at (both/horde/blackwater), Plan with trainer recipes, Plan to your skill cap (`target cap`), Print cooldowns (`cd`). Left on the slash command only: `target N` and `cd forget NAME` (free text and numbers), `debug`. "Open" is the bare command (toggle the panel). The load callback moved to the end of Core.lua so `ns.RegisterOrrery` exists when it runs. `## OptionalDeps: Orrery`; without Orrery the registration reaches no one.
- D-014 (2026-12-07, owner: "alternatives, not just the best pick"): **Three options per step, ranked by cost per point over the step's band.** For a route step [from, to) a candidate is any recipe of the profession that is craftable at some point of the band (D-002's `Eligible`) or missing but learnable there (D-018: an item recipe whose recipe item's skill `l` ≤ s, or a trainer recipe while `includeTrainer` is off). Its covered points are the band's points where it is so and not grey; it is priced once, at the crafts it would take for them (Σ 1/P, the quantity D-002's second pass would buy), and its cost per point is Σ (cost / P) ÷ covered points: the expected money per point, the number the route shows. Options rank by cost per point, then more covered points, then spell; the three cheapest are kept, and the planned recipe is always one of them (it shows the route's own figure, st.cost ÷ points, so the step's numbers agree). An option that covers only part of the band says `from N` / `to N`. A missing item recipe's cost per point leaves the recipe item's price out and the pane shows that price beside it: amortising it would need the points it wins across the whole route, which the per-point argmin can't know (D-002's fixed-cost caveat). The route itself still plans only what D-002 allowed (unlearned item recipes are never planned): options inform, they don't re-plan. Computed only for the visible steps (9), on each refresh. **Layout:** each row gains a third line (options, and for an item step its planned exit first, D-016); a `?` button per row selects the step for a detail pane under the rows (route view only; the selection is per session and clears on a profession switch). **What breaks:** two options that are each cheapest on half the band rank by their average, so the second may read dearer than its best half; the detail pane shows `from`/`to` for that reason. Hundreds of recipes per profession make this a few hundred cost calls per refresh: fine at the profession window's pace, not inside a tight loop.
- D-015 (2026-12-07, owner: "emphasise cost per skill point"): **Cost per point leads.** A step's first line puts the expected cost per skill point (st.cost ÷ points, D-002) right after its range, in gold; a step that earns shows it in green with a `+`. The header adds the route's average (total cost ÷ points reached). Options (D-014) and the detail pane use the same unit. Nothing else changes in the maths.
- D-016 (2026-12-07, owner: "show the exits per crafted step item and which one the plan assumes"): **Exit paths of a step's product.** For a step whose recipe makes an item (not enchants, not Disenchant): every exit, each with its value per unit: each buying house's AH net (`a<h>`, D-011) with how many it takes (`c<h>`, `≤N`), disenchant (the best `d<h>`, enchanters only: `disenchant: no` for a no-disenchant item, `disenchant: enchanters` when you aren't one), vendor (`vs`); `(BoP)` when it can't be listed (D-008); `(off)` on a switched-off exit (D-017). Then the allocation the plan assumes for the step's crafts × output quantity, from the same walk as `Planner.Exit` (best AH house first while its net beats the floor, up to its cap; the rest at the floor), as `Plan sells: Horde 6, vendor 13 → ~49c each`. The row's third line carries the short form (`sells: Horde 6 × 1s 2c, vendor 13 × 20c`). `Planner.ExitPlan` returns the allocation and `Planner.Exit` is now its average, so display and maths can't drift apart.
- D-017 (2026-12-07, owner: "toggle exit paths on/off, e.g. I don't want the hassle of AHing, just vendor"): **Exit switches change the valuation everywhere.** `AthanorDB.exits = { ah, de, vendor }` (all on by default; a missing key reads as on), set by `/athanor exit ah|de|vendor on|off` and three Orrery toggles (D-013 pattern: the menu calls the same `Do`). The planner context carries them (`ctx.exits`) and only two functions read them, so every figure follows: `AHExits` returns none when `ah` is off; `Floor` counts the vendor price only when `vendor` is on and disenchanting only when `de` is on (and you are an enchanter); with both off the floor is 0 (`how = "none"`: the product is kept or destroyed, worth nothing to the plan). Effects: **D-002/D-005/D-011** route costs (CraftCost subtracts the new `Exit`), so a step that was cheap because its wand sold at the AH can lose to another recipe; **D-006** profit (revenue fills only the switched-on exits; a recipe that profited only through the AH drops out); **D-009** a cooldown craft's value today; the shopping list (D-010) follows the route. Not affected: buying (AH listings and disenchant fodder stay sources of reagents: the switches are about selling) and the Disenchant skill-up recipe, whose net cost the pipeline already credits with its materials at their buy price (you use or sell them; exporting its gross price to undo that is a pipeline change for later). The header shows the switched-on exits when any is off; the Profit view says `nowhere` for units with no exit. **What breaks:** an all-off setting makes every product worthless: routes then prefer cheap enchants and the Profit view empties; that is what was asked for, and the header says so.
- D-018 (2026-12-07, owner: "mark recipes the plan uses (or alternatives) that aren't learned, and how/where to get them"): **Missing recipes and their sources.** `Planner.Missing(ctx, spell, r)` is nil for a known recipe (learned, `auto`, Disenchant for an enchanter); otherwise `{ kind = "trainer" | "item" | "other", learn, exact, cost, item }`: trainer recipes take the trainer scan's learn skill and cost (exact) or D-003's estimate (`~`), and become `other` (a quest or drop the trainer doesn't teach) when a scanned trainer ruled them out; item recipes take the recipe item `pi` and its learn skill `l` from the ladder (pipeline D-029). Display: the step line keeps D-003's learn markers, adding learn skill and cost when scanned; options say `(learn)` or `(recipe)`; the detail pane gives each missing recipe among the step's options one line: trainer: `learn at trainer: skill 140, 1g` / `~110 (estimated)`; recipe item: its name, its AH price (cheapest unit, D-002 book) and listings at each buying house (`none` when unlisted), the vendor price once a merchant scan saw it sold (the merchant scan now also records recipe items, since they are in the ladder's items). Then where it comes from, in the client's words: `C_TradeSkillUI.GetRecipeSourceText(spell)` (undocumented; what Blizzard's own "unlearned recipe" tooltip shows; pcalled, secret-tested, cached per recipe per session, `|n` folded to ` · `), and Polestar's source (D-019). **Never from the pipeline's supply data:** `data/supply.csv` is QuestieDB-derived and private (analysis SPEC D-026); the ladder carries only DB2 facts (the teaching item) and our own AH prices. **What breaks:** a recipe item with several teaching items (rare) shows the lowest ID; `GetRecipeSourceText` may answer only for the open profession's recipes and may be nil for recipes Forever hides [TODO-INGAME]; Classic-style limited-stock recipe vendors are skipped by the merchant scan (stock ≥ 0), so their price shows only through Polestar or the source text.
- D-019 (2026-12-07, owner: Polestar "very valuable, even if just as a data store"): **Polestar for missing recipes: Guide me, and its source as text.** Optional (`## OptionalDeps: Orrery, Polestar`); everything is in `PolestarLink.lua` (`ns.Star`) and goes through the documented API only (docs/API.md, reference/polestar.md): `Star.API()` returns the Polestar table when `Polestar.API.version == 1` (read in a pcall at each use; any other version is absent), and every call is pcalled with its returns type-checked. **Guide me** (detail pane, for the first missing recipe item among the step's options): `Lookup.BuildGuide("recipe", recipeItemID)` (the `recipe` kind takes the recipe **item** ID [SRC Lookup/Sources.lua header]; `Lookup.Sources` loads the Codex pack itself when needed [SRC Lookup/Sources.lua:1066-1069], so BuildGuide works before any Lookup window), `Polestar.RegisterGuide(guide)`, `Polestar.Engine.SetGuide(guide.id)`; a failure prints Polestar's reason (`unknown`: not in its Codex; `nosource`/`noguide`). **As a data store:** the same BuildGuide result (built once per recipe item per session, on first display) is read for its source, through the guide-table format Polestar documents (ARCHITECTURE "Guide data", the table every guide shares): from the last step that has one, a `buy` goal → `vendor <npcName>`, `kill` → `drop <target>` with the step's note (Polestar writes the drop chance there), `accept`/`turnin` → `quest <title>`, `talk` → `from <npcName>`, `craft` → `crafted`, `auction` → `auction house`; the zone from the goal's `map` via `C_Map.GetMapInfo`. Trainer recipes have no item to look up: no Guide me (D-003's trainer marker stands). Without Polestar or with another API version: no button, no `Polestar:` line, identical behaviour otherwise (tested). **What breaks:** the summary reads guide fields that Polestar documents for guide packs, not the `BuildGuide` return specifically; if a release changes the built guide's step shape without bumping `API.version`, the line goes blank (type checks), it doesn't error. Polestar's ranking is position-dependent ("best source for this character now"); the session cache keeps the first answer.
- D-020 (2026-12-07): **The route as a Polestar guide** (the optional part of the owner's ask; small enough to do). At load, with Polestar, Athanor registers a planner kind `athanor` (`Lookup.RegisterPlanner("athanor", build)`); `build(profID)` turns the last own route of that profession (Panel's remembered state, D-010) into steps; with no route it returns `nil, "open your profession window"`. `/athanor polestar` (and the header button, and an Orrery action) builds it with `BuildGuide("athanor", prof)`, registers it and opens it (`lookup/athanor/<prof>`). Per route step (the visible 9): `buy` goals for what to buy (item, count = what the step needs; optional, never holding the step), a `learn` goal for an unlearned trainer recipe, and a `craft` goal (spell, item, count = expected crafts, `untilSkill` = the step's end): Polestar ticks it when the skill reaches the end. While that guide is open this session, each panel refresh whose route changed (a signature of spell, range and buys) sends the new steps with `Polestar.API.ReplaceSteps` (never from inside a Polestar message handler: we call from our own events); `unknown guide` forgets it. After a `/reload` Polestar may rebuild the saved tab before a profession window was opened: the planner then returns nil and the tab closes; `/athanor polestar` opens it again. **What breaks:** Polestar's `craft` goal reads the skill of the spell's profession; Forever's child skill line (2940 under Enchanting) is [TODO-INGAME] for it. Expected crafts are an average, so the craft count is a guide, the `untilSkill` the real check.
