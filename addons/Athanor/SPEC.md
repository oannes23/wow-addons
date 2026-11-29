# Athanor: spec (0.2.0, 2026-11-20)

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
 Athanor · Enchanting 112 / 150                         prices 3h old
 To 150: ~41 crafts · ~1g 85s expected                     (both houses)
 ───────────────────────────────────────────────────────────────────────
 ■ 112→125  Enchant Bracer - Minor Stamina   ×16  9s/pt   [Open]
            buy 16 Strange Dust (Horde 7s)  · have 4
 ■ 125→140  Lesser Mystic Wand               ×19  12s/pt  [Open]
            buy 19 Lesser Magic Essence (BW 21s) · or DE 9 greens …
 ■ 140→150  Enchant Bracer - Lesser Stamina  ×12  15s/pt  [Learn]
 ───────────────────────────────────────────────────────────────────────
 Next trainer tier at 150 (Expert, level 35)
```

- **Steps:** consecutive skill points with the same best recipe, merged. Each step shows:
  - its colour (orange, yellow, green);
  - the expected crafts;
  - the expected cost per skill point;
  - the shopping line: reagents short of your bags, with the cheapest source and house.
- **Buttons:** **Open** selects the recipe in Blizzard's window (`OpenRecipe`). An unlearned trainer recipe says **Learn** (visit a trainer) and is planned only when `includeTrainer` is on (default on).
- **Slash:**
  - `/athanor`: toggle the panel;
  - `/athanor target N`: plan to skill N instead of the cap;
  - `/athanor house both|horde|blackwater`: which houses to buy from;
  - `/athanor trainer on|off`: plan with unlearned trainer recipes;
  - `/athanor view route|profit|cooldowns`: switch the panel's view;
  - `/athanor cd`: print your characters' cooldowns to chat (all of them);
  - `/athanor cd forget NAME`: drop a character's cooldown records (name or Name-Realm);
  - `/athanor debug`: prints the route's first 12 steps to chat.
- **Learn markers:** `learn at trainer` when a trainer visit recorded the learn skill; `learn at trainer (~level)` when it is estimated (D-003).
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
  },
}
```
All money is integer copper. A missing key means not available there.

## Data model (SavedVariables `AthanorDB`)
`{ version = 1, shown, includeTrainer, house = "both"|114|117, target = { [prof] = N }, trainer = { [spell] = { skill, cost, level, at } }, trainerSeen = { [prof] = skill }, vendor = { [item] = copper }, log = { "time spell skillBefore skillAfter", … }, view = "route"|"profit"|"cooldowns", chars = { ["Name-Realm"] = { name, realm, cd = { [spell] = readyAt } } }, shopping = { … } }` (log capped at 5000 lines). `readyAt` is server time; -1 = known, not read yet. SavedVariables are account-wide, so `chars` spans your characters.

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
