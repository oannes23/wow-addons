# WoW: Forever: platform ground truth

Last verified: **2026-11-06** against source build **1.60.1.70790** (wow-ui-source `forever` branch, commit dated 2026-11-04). In-game checks 2026-11-06 on the live US client: `GetBuildInfo()` → `1.60.1`, `70790`, `Nov 3 2026`, `16001`, the **same build as the source mirror** (no lag).
Mirror re-synced **2026-11-24 (patch day)** to **1.60.1.71091**; the installed client `.build.info` still reported 71037 at sync time (launcher not yet patched) [TODO-INGAME `/dump GetBuildInfo()` after patching]. 9 files, **no API documentation file changed** (index 6624 functions, 1816 events), no `Camelot/` change outside glue: `Camelot/CharacterCopy.lua` (region IDs 91–95, surname-aware names), AccountReactivate (glue), CatalogShop product cards, `PVPReadyDialog` gains gamepad-UI hold-to-accept bindings (`PVPReadyDialogMixin`, FocusFramesInterfaceTemplate), `SendMailFrame_Update` now auto-fills the subject from the attached item even when COD is disabled (before 71091 the subject fill sat inside the `C_Mail.IsCODEnabled()` branch; inbox APIs unchanged), and `ProfessionsRecipeList` fixes a callback leak (OnHide re-registered `RefreshCraftableCount` instead of unregistering; `SetCraftableCount` guards a missing `GetElementData`). None touch AH, bags, tooltips, action bars, bindings or the inbox; all addon `C_*` references resolve except Athanor's five known undocumented TradeSkill calls (P-009). BlizzardInterfaceResources still at 70938. [SRC] Before that, re-synced **2026-11-20** to **1.60.1.71037** (installed client `.build.info` reports the same build; TOC still `16001`). 8 files, additive API only: `C_BattleNet.IsGameAccountOnSameRealm(gameAccountID)` (SecretArguments=AllowedWhenUntainted) and a non-nilable `hasRealmInfo` field on BNet game-account info, which Blizzard now uses instead of `realmID ~= 0` / realm-name compares (FriendsFrame `Camelot/` override, UnitPopupSharedUtils). Also TargetFrame `Camelot/` hides the level text under the high-level skull, and gamepad SmartNavigation fixes. Flags histogram: one more SecretArguments=AllowedWhenUntainted, nothing tightened. No AH, mail, bags, trade skill, quest, merchant or tooltip file touched; all addon `C_*` references resolve except Athanor's five known undocumented TradeSkill calls (P-009, unchanged). BlizzardInterfaceResources still lags at 70938. [SRC] Before that, re-synced **2026-11-17 (post-maintenance)** to **1.60.1.70959** (17 files, additive API only: `C_Mail.IsCODEnabled()` lets the server switch off cash-on-delivery mail, and the COD send button shows `COD_DISABLED`. `EncodingDeserializeSizeLimit` = 100 MiB. Tutorials gained a `Camelot/` override. Inbox APIs unchanged). Before that, re-synced **2026-11-17** to **1.60.1.70938** (live TACT `wowf` build that day; 29 files, additive API only, e.g. `C_TradeSkillUI.HasNoReagentCost`). Earlier: re-synced **2026-11-09** to source build **1.60.1.70862** (the build the live client reported that day, per auction-house.md): 9 files changed, `tools/wowapi.py flags` histogram identical to 70790, no `Camelot/`, AH or objective-tracker file touched. [SRC] line numbers cited before this date refer to 70790.
Confidence key: **[SRC]** read directly in the local Blizzard source · **[WIKI]** warcraft.wiki.gg · **[NEWS]** secondary press/fan sites · **[INFER]** our inference · **[TODO-INGAME]** must be confirmed in the client.

## Identity

| Fact | Value | Confidence |
|---|---|---|
| Product | *World of Warcraft: Forever*, the third branch alongside Midnight (Standard) and Classic. Launched 2026-11-04. Level 1–60, a re-imagined Vanilla-era Azeroth in its own continuity. | [NEWS] |
| Internal codename | **Camelot** | [SRC] |
| `WOW_PROJECT_ID` | `18` (= `WOW_PROJECT_CAMELOT`) | [SRC] `Blizzard_ProjectConstants/Camelot/ProjectConstants.lua` + [INGAME 2026-11-06] `/dump WOW_PROJECT_ID` → 18 |
| `WOW_PROJECT_MAINLINE` | `1`. **Not** Forever. Some fan guides wrongly say Forever is 1. | [SRC] |
| Client version | `1.60.1` | [SRC] `version.txt` |
| TOC `## Interface:` | **`16001`** | [INGAME 2026-11-06] `/dump select(4, GetBuildInfo())` → `16001` (the trailing `localizedVersion`/`buildInfo` returns print as `" "`; harmless). Version encoding: 1.60.1 → `1*10000+60*100+1`. |
| TOC filename suffix | `_Forever.toc` or `_Camelot.toc` (aliases). `_Mainline.toc` is a *family* suffix that also loads on Forever. | [WIKI] |
| `AllowLoadGameType` token | `camelot` (used 236× in FrameXML). Wiki says `forever` is an alias. Family token: `mainline`. | [SRC] + [WIKI] |
| Codebase lineage | Forked from **Mainline 12.1.5 (Midnight)**. Shares its UI architecture and "the vast majority of APIs". Forever-specific behavior lives in `Camelot/` override subfolders (61 Blizzard addons have one). | [SRC] + [NEWS] (Blizzard statement via the WoW UI Discord, 2026-09-16) |
| Addon restrictions | **Midnight's addon disarmament is active: secret values, restricted CLEU, combat lockdown on information.** See [secret-values.md](secret-values.md). | [SRC] + [NEWS] |
| Built-in replacements | Blizzard Damage Meter (`Blizzard_DamageMeter`, `C_DamageMeter`) and Cooldown Manager (`Blizzard_CooldownViewer`) ship in Forever. | [SRC] |
| Forever-only API | `ForeverExperiencePreset` enum (`Classic`=0, `Enhanced`=1) with `Get/SetForeverExperiencePreset*` in the GameRules system. `TraitConfigType.CamelotCombat`. `LootConsts_Camelot`, `PetConsts_Camelot`, `LevelConstsExposed_Camelot`. | [SRC] |
| Local install | `/Applications/World of Warcraft/_forever_/` (AddOns at `Interface/AddOns`, SavedVariables at `WTF/Account/<ACCT>/SavedVariables`) | [SRC] (filesystem) |

## What this means (the frame to hold)

**Forever = Mainline engine + Midnight restrictions + Vanilla-era content and art + Camelot overrides.**

| If you are tempted to… | Instead |
|---|---|
| Use a Classic Era API or pattern (`UnitAura` index loops, old `GetSpellInfo` multi-return, CLEU damage parsing) | Look it up with `tools/wowapi.py`. The Mainline `C_*` namespace form is almost always the one that exists. |
| Copy Retail/Midnight addon code verbatim | Mostly fine at the API level, **but** check `Camelot/` overrides: some frames don't exist (e.g. no `ProfessionsBookFrame`; the micro button toggles `ProfessionsFrame`) or behave differently. |
| Read combat data and compute on it in Lua | You can't. Under secret values you **display**, you don't **decide**. See secret-values.md. |
| Branch on `WOW_PROJECT_ID == WOW_PROJECT_MAINLINE` | Forever is `18`. Use `WOW_PROJECT_ID == WOW_PROJECT_CAMELOT`, or better, feature-detect (`if C_Foo and C_Foo.Bar then`). |

## Open questions (update as resolved)

- ~~Exact interface number on live realms~~ → 16001 [INGAME 2026-11-06]. Still open: hotfix cadence for TOC bumps.
- ~~In-game build vs source~~ → both 70790 [INGAME 2026-11-06].
- [TODO-INGAME] Whether `_Forever.toc` is preferred over `_Camelot.toc` long-term. The wiki notes Camelot "may be changed to Forever". **Policy: ship `_Forever.toc` only.**
- [TODO-INGAME] The precise runtime trigger for each `SecretWhen*Restricted` flag (combat? instance? encounter?). The source declares the flags but not the predicate. Results so far [INGAME 2026-11-06]: open-world **combat** turns on aura and cooldown secrecy (`C_Secrets.ShouldAurasBeSecret/ShouldCooldownsBeSecret` → true). `UnitHealthMax` is readable for `"player"` and secret for any NPC (friendly or hostile), even out of combat. Test matrix: open world idle ✅ → open-world combat ✅ → dungeon → dungeon boss. **The dungeon rows are deferred until the user's character is high enough level (as of 2026-11-06).**
- Hardcore realms (winter 2026): may add further restrictions. Re-verify then.

## Sources

- Local: `reference/upstream/wow-ui-source` (Gethe, branch `forever`), `reference/upstream/BlizzardInterfaceResources` (Ketho, branch `forever`; lagged at build 70532 when last checked)
- https://warcraft.wiki.gg/wiki/TOC_format
- https://en.wikipedia.org/wiki/World_of_Warcraft:_Forever
- https://wowclassicforever.info/news/addons-api/ (aggregates the Blizzard UI Discord statement, 2026-09-16)

## Fishing
| Fact | Value | Confidence |
|---|---|---|
| Bite signal | **None visible to addons.** `RegisterAllEvents` over 10 caught casts (Orgrimmar, 1.60.1) shows nothing consistent in the seconds before the player's click; the bite is only a sound and a bobber animation. A "bite ping" can only amplify the game's own splash (CVar sound focus); it can't be timed. | [INGAME 2026-11-17] StraightHook SPEC D-002/D-005 |
| Bobber | The soft-interact target while fishing is a GameObject GUID with entry **35591** (`PLAYER_SOFT_INTERACT_CHANGED`). | [INGAME 2026-11-17] |
| Click sequence | `PLAYER_SOFT_TARGET_INTERACTION` at the press → `UNIT_SPELLCAST_CHANNEL_STOP` + `LOOT_READY` about 0.2 s later → `LOOT_OPENED` about 0.47 s; `IsFishingLoot()` true. | [INGAME 2026-11-17] |
| Loot tables | Orgrimmar (Valley of Honor) matches the vanilla table within noise after 78 catches. Classic priors live in `reference/fishing/`. | [INGAME] |


## Gamepad on the normal UI (Helm)
| Fact | Detail | Confidence |
|---|---|---|
| Ctrl emulation on RT | `GamePadEmulateCtrl = PADRTRIGGER` as a temp CVar works on the normal UI, even with `GamePadCursorLeftClick` on the same trigger while the pad cursor is off. Shift on LT and Alt on LB likewise. Override bindings `CTRL-PAD1` etc. fire. | [INGAME 2026-11-24, 71091] |
| Cursor auto-on | Opening a UI panel turns the gamepad cursor on (`ShowUIPanel` → `SetGamePadCursorControl(true)`, `UIParentPanelManager.lua:878`; also LootFrame, ContainerFrame). Escape with no target to clear does too (`Blizzard_Game/Shared/Game.lua:16-21`). `CloseAllWindows` and the world Esc fallback turn it off. | [SRC] |
| RT lost after Interact | After Interact (Square) loots or skins, RT stops acting as Ctrl until `/reload`. Checked in game: `GamePadEmulateCtrl` still reads `PADRTRIGGER` and the pad cursor is off. The CVar isn't clobbered; the client's internal emulation state is lost, probably because cursor mode takes RT for `GamePadCursorLeftClick` and doesn't hand it back. Setting the CVar again is the candidate fix (Helm D-016). | [INGAME 2026-11-24; cause INFER] |
| Own-action override bindings | `SetOverrideBindingSpell` by spell **name** casts the highest learned rank; `SetOverrideBindingItem(owner, false, key, "item:<id>")` uses the item. | [INGAME 2026-11-24] |
