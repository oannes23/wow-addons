# Repose: spec

## Problem
The XP bar shows rested XP as a dark-blue fill, and on Forever that fill stops at the bar's right edge. On Forever's
Camelot build `ShouldRestedXpBarDisplayWhenOverflowing()` is true and the fill is clamped to the bar
(Blizzard_StatusTrackingBar/Camelot/StatusTrackingBarConstants.lua, Shared/ExpBar.lua `UpdateTickPosition`). Once the
pool runs past the current level, it gives no clue how close it is to the rested cap. Blizzard's tooltip names the
state ("Rested", 200%), not the amount. The owner (2026-12-10) wants:
- a precise reading: how full the rested pool is, as a share of the cap;
- an estimate of how long until it's full when logged out at an inn;
- both counting the Legacy perk **Well Rested**, which raises both the accumulation rate and the cap.

## Scope
- **In:**
  - a short text on the XP bar (`Rested 62% · full in 3d 4h`);
  - extra lines in Blizzard's own XP bar tooltip: the pool in levels and XP, the cap, the Well Rested rank, time to full at an inn and outside one, and whether the rate is the model or measured;
  - a per-character calibration from logout/login samples;
  - `/repose` to print the same;
  - Orrery options (ADR 0003).
- **Out (v0.1):**
  - an alt overview (projected rested % of every character, from their last logout). The samples needed are stored, so it can come later.
  - Changing Blizzard's bar fill or tick. We only read it.
  - Pet XP.

## Secret-value viability (required; see reference/secret-values.md)
| Data needed | API | Secrecy flags (tools/wowapi.py) | Display-only OK? | Mitigation |
|---|---|---|---|---|
| Rested pool (XP units) | `GetXPExhaustion()` → number? | none | n/a: not secret, we branch on it | nil/0 = no pool |
| XP this level, XP to level | `UnitXP("player")`, `UnitXPMax("player")` | SecretArguments=AllowedWhenUntainted (argument side; "player" is a constant) | n/a | none needed |
| In a rest area | `IsResting()` → bool | none | n/a | |
| Rest state / XP factor | `GetRestState()` → id, name, factor (MayReturnNothing) | none | n/a | nil-safe |
| XP off / max level | `IsXPUserDisabled()`, `GameRulesUtil.IsPlayerAtEffectiveMaxLevel()` (Blizzard util, feature-detected) | none | n/a | hide when either is true |
| Well Rested rank | `C_Traits.GetConfigIDByTreeID(Constants.LegacyConsts.LEGACY_TREE_ADVENTURE_ID)`, `C_Traits.GetNodeInfo(cfg, 110301)` (`activeRank` / `ranksPurchased`), check `C_Traits.GetEntryInfo(cfg, 136855).definitionID` → `C_Traits.GetDefinitionInfo(def).spellID == 1225478` | SecretArguments=AllowedWhenUntainted only | n/a | any failure → rank unknown (shown), modelled as 0 |
| Time | `GetServerTime()` | none | n/a | |
| Events | `PLAYER_XP_UPDATE`, `UPDATE_EXHAUSTION`, `PLAYER_UPDATE_RESTING`, `PLAYER_LEVEL_UP`, `TRAIT_CONFIG_UPDATED`, `PLAYER_LOGOUT`, `PLAYER_ENTERING_WORLD` | SynchronousEvent | | |

None of this is combat, unit-aura or cooldown data, so there's no instance problem. The text updates on events, not
`OnUpdate`.

## Forever-specific considerations (reference/forever-vs-mainline.md)
- **Rested rules.** The figures below come from research on 2026-12-10, with the full report summarised in Decisions D-001.
  - Base rate: 5% of the current level's XP per 8 h in a rest area, 1/4 of that outside one. [WIKI] Guides only; Blizzard publishes no number.
  - Base cap: 150% of a level (1.5 × `UnitXPMax`). [WIKI]
- **Well Rested** (Legacy, Adventure tree 1188, node 110301, entry 136855, definition 141618, spell 1225478): 5 ranks. Each rank adds 4% to the rate and 4% to the cap: +20% at rank 5. [SRC] DB2 build 1.60.1.71346: TraitDefinitionEffectPoints curves 97562/99769/121614. Tooltip: "Your rested experience accumulates $s1% faster and your rested experience cap is increased by $s2%."
  - The cap bonus could combine two ways. Multiplicative gives 1.5 × 1.2 = 180% at 5/5, which the guides use. Additive gives 170%. Neither is documented: [INFER] until measured.
- Frames touched:
  - the XP bar instance inside `MainStatusTrackingBarContainer.bars`, found by `isExpBar` and an `ExhaustionTick` child;
  - its `ExhaustionTick:ExhaustionToolTipText`, post-hooked with `hooksecurefunc` on the instance;
  - one child frame of ours, holding a FontString.
  - No Blizzard function is replaced and no Blizzard value is written. Camelot overrides only the constants file and PetExpBar: checked, Shared/ExpBar.lua applies.

## UX
- **Bar text** (on by default): a FontString at the right end of the XP bar, above the fill.
  - With a pool: `Rested 62% · full in 3d 4h`. At the cap: `Rested 100%`. With no pool: `Rested 0% · full in 10d`. Hidden at max level and when XP is off.
  - Modes: always, on mouse-over (with Blizzard's own text), or off.
- **Tooltip lines**, added after Blizzard's rested line:
  - `Rested pool: 1.27 levels (38,100 XP) of 1.80 (54,000)`, or `of 1.80?` while the cap model is unconfirmed;
  - `Well Rested: rank 5 (+20% rate, +20% cap)`, or `rank ?`;
  - `Full in 3d 4h at an inn · 12d 16h outside` (`now resting` / `not resting`);
  - `rate: model` or `rate: measured from 4 logouts`.
- **`/repose`** prints the tooltip lines. `/repose bar always|hover|off` sets the bar text. `/repose samples` lists this character's calibration samples. `/repose reset` clears them.
- **Orrery:**
  - a choice for the bar text (always / hover / off);
  - an action "Print rested status";
  - an action "Reset calibration".

## Data model (SavedVariables)
`ReposeDB` (account-wide):
- `version = 1`;
- `bar = "always" | "hover" | "off"`;
- `chars[guid]` = `{ last = sample, rate = { inn = {...}, out = {...} }, capSeen = n }`.
  - **Sample:** `{ t, pool, max, level, resting, rank }`, written at `PLAYER_LOGOUT`.
  - **rate lists:** at most 20 normalised rates each: share of a level per 8 h, divided by `(1 + 0.04·rank)`.
  - **capSeen:** the highest plateau seen, as a multiple of `UnitXPMax`.
  - Keyed by GUID; no names are stored.

## Open questions / in-game verification
- [ ] `GetXPExhaustion()` is right at `PLAYER_ENTERING_WORLD` after a long logout. Else the first `UPDATE_EXHAUSTION` gives the login value: the code takes the later of the two within 10 s.
- [ ] The measured inn rate is ≈ 0.05 × (1 + 0.04·rank) of a level per 8 h, and outside ≈ ¼ of it (`/repose samples` after a few logouts).
- [ ] The cap: an alt left more than 10 days in an inn plateaus at 1.5 × (1 + 0.04·rank) × UnitXPMax (multiplicative) or at (1.5 + 0.04·rank) × UnitXPMax (additive).
- [ ] `C_Traits.GetNodeInfo(cfg, 110301).activeRank` gives the account's Well Rested rank on every character, including one that hasn't opened the Legacy pane this session.
- [ ] The bar text doesn't overlap Blizzard's centred XP text; it fades with the bar container.
- [ ] Rested accrues while logged in and resting. If the pool rises online, the tooltip's time-to-full holds then too.

## Decisions
- D-001 (2026-12-10, owner request; research report the same day): **Model plus calibration, never a hard-coded truth.**
  - No API exposes the rested rate or cap (they are server-side), so Repose shows a model with its source and replaces it with what it measures.
  - **The model:**
    - cap = `CAP_BASE (1.5) × (1 + 0.04·rank)` levels, multiplicative as in the guides' 180%;
    - inn rate = `RATE_BASE (0.05) × (1 + 0.04·rank)` levels per 8 h;
    - outside rate = inn rate × `OUTSIDE (0.25)`.
  - **Measurement:**
    - **When it runs:** each login after a logout of at least 1 h at the same level, with the pool below 95% of the model cap at both ends.
    - **What it records:** a normalised rate in the list for that resting state.
    - **What it replaces:** with 3 or more rates, the median replaces the model's base for that state, and the tooltip says `measured from N logouts`.
    - **The cap:** a logout of at least 8 h in a rest area that gains less than 10% of the expected amount, with the pool at 90% or more of the model cap, records a plateau (`capSeen`). From then on the cap is the plateau.
  - All constants are in `Rested.lua`, so a confirmed number is a one-line change.
- D-002 (2026-12-10): **Hook the instance, add a child.**
  - The tooltip lines come from a `hooksecurefunc` post-hook on the XP bar's own `ExhaustionTick` instance. The mixin was copied into it at creation, so hooking `ExhaustionTickMixin` would change nothing.
  - The bar text is a FontString in a child frame of the XP bar, so it shows, hides and fades with it.
  - The bar is found once, at `PLAYER_ENTERING_WORLD`, and again on `UPDATE_EXHAUSTION` if it wasn't there yet.
  - Player state written: none (no CVars, bindings, bars or macros). Repose writes only `ReposeDB`.
