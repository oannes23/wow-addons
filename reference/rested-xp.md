# Rested XP on Forever

Researched 2026-12-10 for Repose (`addons/Repose/SPEC.md`). Confidence tags as in forever-platform.md.

## Base rules
| Fact | Value | Conf |
|---|---|---|
| Rate in a rest area (inn, capital), logged out | 5% of the current level's XP per 8 h | [WIKI] third-party guides only; Blizzard publishes no number |
| Rate outside a rest area | 1/4 of the inn rate | [WIKI] weak |
| Cap | 1.5 levels of XP (150% of `UnitXPMax`, "30 bubbles"): about 10 days at an inn | [WIKI] |
| Accrual while logged in and resting | assumed by the guides, never stated | [TODO-INGAME] |
| Camp Tent | "+5% of a level, no effect if rested already exceeds that" | [NEWS] Blizzard article 24301516 |
| Cozy Sleeping Bag | its "Well-Rested" buff (spell 429959) is +1% XP per stack, not the Legacy perk | [SRC] DB2 |
| Bar overflow | Camelot's `ShouldRestedXpBarDisplayWhenOverflowing()` is true: rested past the level end is clamped to the bar's edge, so the bar can't show how close the pool is to the cap | [SRC] Blizzard_StatusTrackingBar/Camelot/StatusTrackingBarConstants.lua, Shared/ExpBar.lua `UpdateTickPosition` |

## Well Rested (Legacy perk)
| Fact | Value | Conf |
|---|---|---|
| Tree | Adventure (TraitTreeID 1188, `Constants.LegacyConsts.LEGACY_TREE_ADVENTURE_ID`) | [SRC] |
| IDs | node 110301, entry 136855, definition 141618, spell 1225478 | [SRC] DB2 1.60.1.71346 |
| Ranks | 5. Each rank adds 4% to the rate and 4% to the cap (+20% at 5/5). Curves 97562 / 99769 / 121614. | [SRC] |
| Tooltip | "Your rested experience accumulates $s1% faster and your rested experience cap is increased by $s2%." | [SRC] |
| Cap formula at 5/5 | 180% if multiplicative (the guides' figure) or 170% if additive: not documented | [INFER] [TODO-INGAME]: Repose records a plateau |
| Prerequisites | none. It is the gate for Talented (node 110298, edge type SufficientForAvailability) | [SRC] |

## API
- **Rested pool:** `GetXPExhaustion()` → number? Same scale as `UnitXP`.
- **Other reads:** `GetRestState()` → id, name, factor; `IsResting()`. None is secret.
- **Rate and cap:** no API exposes either; both are server-side.
- **`GetTimeToWellRested`:** does not exist on Forever.
- **Rank:** `C_Traits.GetConfigIDByTreeID(1188)` → `GetNodeInfo(cfg, 110301).activeRank`, after checking that entry 136855 resolves to spell 1225478. The node has no named constant.
  - [TODO-INGAME] Whether it reads the account rank on every character.
- **XP bar:** `MainStatusTrackingBarContainer.bars[StatusTrackingBarInfo.BarsEnum.Experience]`.
  - Its tooltip is `bar.ExhaustionTick:ExhaustionToolTipText()`. Hook the instance: the mixin is copied into it at creation, so hooking the mixin table does nothing.
