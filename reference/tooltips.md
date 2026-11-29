# Tooltips on Forever

| Fact | Confidence |
|---|---|
| `GameTooltip_SetDefaultAnchor(tooltip, parent)` is a global in `Blizzard_SharedXML/SharedTooltipTemplates.lua:87`. It does `SetOwner(parent, "ANCHOR_NONE")` and then a corner point. There is no Camelot override. | [SRC] |
| `ANCHOR_CURSOR_RIGHT` and `ANCHOR_CURSOR` are used by Blizzard's own code, so a post-hook can re-own at the cursor. | [SRC] |
| World mouseover units go through `GameTooltip_SetDefaultAnchor`, as TipTac relies on. | [INFER; TODO-INGAME Augur item 1] |
| `TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.X, fn)` gets `(tooltip, data)`. Addon callbacks are wrapped in `forceinsecure()` (`Blizzard_SharedXMLGame/Tooltip/TooltipDataHandler.lua:185-193`). | [SRC] |
| `Enum.TooltipDataType` values: Item 0, Spell 1, Unit 2, Corpse 3, Object 4, Currency 5, BattlePet, UnitAura, Mount, Quest, Macro, and more (`TooltipInfoSharedDocumentation.lua`). | [SRC] |
| Unit tooltips carry `data.guid`. Blizzard resolves it with `UnitTokenFromGUID` (`TooltipUtil.GetDisplayedUnit`), which is `SecretWhenUnitIdentityRestricted`. | [SRC] |
| `GameTooltip:RefreshData()` (Mainline `GameTooltip.lua:959`) rebuilds from the stored info. A tooltip built with `AddLine` only has no primary info, so the rebuild is a no-op. | [SRC] |
| `GameTooltip`'s widget methods (`AddLine`, `SetOwner`) are listed in `BlizzardInterfaceResources/WidgetAPI.lua`. Their secret-argument status is not documented, so treat them as non-sinks and skip secret values. | [SRC] list; secrecy [TODO-INGAME] |

## Addon ecosystem (survey 2026-11-24; licences read from the repos)
| Addon | Forever build | Licence | Use for us |
|---|---|---|---|
| TipTac Reborn (frozn/TipTac) | yes (26.11.11) | GPL-3.0 | code reuse OK; conflicts with Augur's anchoring if both are installed |
| idTip (silverwind/idTip) | yes | BSD-2-Clause | pattern reuse with attribution |
| Questie / QuestieDB | yes (QuestieDB Forever about 8.5 MB) | mixed; "when in doubt all rights reserved" | coexist; runtime bridge only, don't embed |
| AtlasLoot Classic Forever | yes (1.4.9) | GPL-2 per CurseForge, no repo | install; check headers before reuse |
| Atlas Forever (paulvilla/Atlas-Forever) | yes (3.18.6) | GPL-2 ("or later" unconfirmed) | install; tweakable `Data/*.lua` |
| Dungeon Quest Atlas | yes | all rights reserved | install only, no modification |
| Pawn, Leatrix Plus, Auctionator, "TipTac Forever" (Pallyblaze) | yes | NC-ND or all rights reserved | don't copy |
