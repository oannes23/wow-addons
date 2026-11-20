# Appraiser: spec (0.1.0, 2026-11-20)

> An appraiser names what a thing is worth where it can actually be sold. Appraiser prices everything you carry at its best exit: the AH (which house), disenchanting, or the vendor.

## Problem
Every few minutes Forever asks a value question nobody answers in game:
- **Quest rewards:** which of these three greens is worth the most, and is any of them better than what I wear?
- **Bags:** which of these 40 items go to the AH, which to the vendor, which to disenchant, which do I keep?
- **Progress:** what am I worth across bags, bank, mail and auctions, and how much do I make per hour where I farm?

The private pipeline (`wowf-ah-analysis`) already prices every item at both houses with one shared exit model (`demand.py`: net of the cut and of the deposits lost before a sale, a share of a few days' sales; also Athanor's). Appraiser brings that number to the three places where you decide.

## Scope
- **In (v0.1, owner-approved 2026-11-20):**
  1. **Quest reward picker.** When a quest offers a choice, label each choice with its value, highlight the best one, and mark an item-level upgrade for you. Never selects a reward, never completes the quest.
  2. **Bag triage (labels only).** A verdict per item in your bags: **AH** (which house, about how much), **DE** (enchanters only; others see the DE value as a note; never for no-disenchant items), **vendor**, or **keep** (quest item, upgrade, consumable, pinned, nothing to sell). Small tags on bag slots and a list in the Appraiser window.
  3. **Net worth and gold per hour.** Money + bags + bank (seen at the bank) + mailbox (seen at a mailbox) + your active auctions (seen at the AH), valued at exits, per character in account-wide SavedVariables. Gold per hour per session: money changes plus the value of items gained, split by zone.
- **Out:**
  - **Any selling action.** No auto-vendor, no one-click junk selling, no sell button (owner declined). No disenchant button.
  - **Tooltip lines.** Tooltips belong to Wuwei, which shows the best exit there.
  - Trading P&L (Wuwei's ledger does it); AH, mail, bank, trade and guild-bank flows are transfers, not earnings (D-007).
  - Stat-weight upgrade logic (Pawn-style). The upgrade mark is an item-level comparison (D-004).
  - Other players' data. Only your own characters, stored locally.

## Design principles
1. **The pipeline prices, the addon decides (D-001).** Exit components come from the archive. Which exit is open depends on facts only the client has: is the item bound, are you an enchanter and at what skill, how many do you hold.
2. **Labels, never actions.** Appraiser calls no protected or state-changing API: no `UseContainerItem`, no `GetQuestReward`, no AH or merchant calls. It reads and draws.
3. **Show what the number is.** Values say their house and kind. The window shows how old the prices are and when the bank, mail and auctions were last seen.
4. **Quiet.** One optional chat line at a reward choice; nothing else in chat.

## Secret-value viability (build 1.60.1.70959, tools/wowapi.py)
None of the data is secret-flagged. Bags, bank, mail, AH and quest frames are the ✅ High archetype (reference/secret-values.md). Every number the game hands back still goes through one `Num`/`Str` helper whose first test is `issecretvalue` (P-017), and undocumented C functions are pcalled (P-009).

| Data needed | API | Secrecy flags | Display-only OK? | Mitigation |
|---|---|---|---|---|
| Quest reward choices | `GetNumQuestChoices()`, `GetQuestItemInfo("choice", i)` → name, texture, count, quality, isUsable, itemID; `GetQuestItemLink("choice", i)`; `GetQuestItemInfoLootType("choice", i)` (0 = item) | **undocumented** C globals (in GlobalAPI.lua; P-009). Call sites: Mainline `QuestInfo.lua:525,647`, `QuestFrame.lua:155` (the Mainline QuestInfo/QuestFrame load on Forever: `[Family]` lines of `Blizzard_UIPanels_Game.toc`) | n/a | pcall, type-check, `issecretvalue`; [TODO-INGAME] checklist 1 |
| Reward page shown / left / items load | hook `QuestInfo_Display(template)`: `template == QUEST_TEMPLATE_REWARD` paints, any other template clears; `QuestFrameRewardPanel:HookScript("OnHide")` clears (a named Frame in Mainline `QuestFrame.xml:71`); events `QUEST_ITEM_UPDATE`, `QUEST_FINISHED`, `GET_ITEM_INFO_RECEIVED(itemID, success)` | SynchronousEvent; none | n/a | post-hooks only (`hooksecurefunc`, `HookScript`) |
| Reward buttons to label | `QuestInfoFrame.rewardsFrame.RewardButtons[k]` with `.type == "choice"`, `.objectType == "item"`, `:GetID()` = choice index, `.Icon` (Mainline `QuestInfo.xml:423`, `QuestInfo.lua:446,779`) | n/a | n/a | Camelot overrides only `QuestFrameTemplates.lua` (an account-completed notice); the reward frame is Mainline's |
| Item facts | `C_Item.GetItemInfo(link)` (sellPrice 11th, bindType 14th), `C_Item.GetItemInfoInstant(id)` (equipLoc 4th, classID 6th, subclassID 7th), `C_Item.GetDetailedItemLevelInfo(link)`, `C_PlayerInfo.CanUseItem(id)` (gear and consumables only) | SecretArguments=AllowedWhenUntainted (default) | n/a | data file's vendor price and bind flag first; client values as fallback |
| What you wear | `ItemLocation:CreateFromEquipmentSlot(s)` (`Blizzard_ObjectAPI` `[Family]`, loads everywhere), `C_Item.DoesItemExist`, `C_Item.GetItemID`, `C_Item.GetCurrentItemLevel(loc)`; slots `INVSLOT_*` 1-19 incl. ranged 18 (`Blizzard_FrameXMLBase/Constants.lua:135`) | default | n/a | — |
| Bags | `C_Container.GetContainerNumSlots(bag)`, `GetContainerItemInfo(bag, slot)` → `ContainerItemInfo{itemID, stackCount, isBound, hasNoValue, quality, hyperlink, itemName}`, `GetContainerItemQuestInfo` → `{isQuestItem, questID}`; bags `Enum.BagIndex` Backpack 0 .. ReagentBag 5; events `BAG_UPDATE(bagID)` (SynchronousEvent; marks the scan stale), `BAG_UPDATE_DELAYED` (UniqueEvent), `PLAYER_EQUIPMENT_CHANGED`, coalesced with `C_Timer.After(0, fn)`; equipped bags: `C_Container.ContainerIDToInventoryID(bag)` (MayReturnNothing) + `GetInventoryItemID("player", invID)` (**undocumented**; called by Camelot `PaperDollFrame.lua:1809`) | default | n/a | pcall; the keyring (bag -1, see Forever considerations) is not scanned |
| Bag slot overlays | `ContainerFrameContainer.ContainerFrames[i]` and `ContainerFrameCombinedBags` (Mainline `ContainerFrame.xml:298,313`), `frame:UpdateItems()` post-hook, `frame:EnumerateValidItems()`, `itemButton:GetBagID()`/`:GetID()` | n/a | n/a | Camelot `ContainerFrame.lua` overrides only the portrait and the empty-slot icon; the item button template is a plain `ItemButton` (not secure), so a child frame on it is safe in combat |
| Bank | `BANKFRAME_OPENED`/`_CLOSED`; `C_Bank.FetchPurchasedBankTabIDs(Enum.BankType.Character / .Account)`, `C_Bank.CanViewBank(type)`; tab containers `Enum.BagIndex.CharacterBankTab_1..9` (6-14), `AccountBankTab_1..9` (15-23) | default | n/a | Camelot `BankFrame.lua` uses the same tab model; fallback: the CharacterBankTab range |
| Mailbox | `MAIL_SHOW`, `MAIL_INBOX_UPDATE` (UniqueEvent), `MAIL_CLOSED`; `GetInboxNumItems()` → shown, total; `GetInboxHeaderInfo(i)` (money 5th, COD 6th, itemCount 8th); `GetInboxItem(i, a)` → name, itemID, texture, count, quality, canUse, isCurrency (`MailFrame.lua:712`); `ATTACHMENTS_MAX_RECEIVE` (16) | **undocumented** C globals (`Blizzard_MailFrame/MailFrame.lua:340,712`) | n/a | pcall; partial inbox flagged |
| Own auctions | `OWNED_AUCTIONS_UPDATED` while the AH is open; `C_AuctionHouse.GetNumOwnedAuctions()`, `GetOwnedAuctionInfo(i)` → `OwnedAuctionInfo{itemKey, quantity, status, timeLeftSeconds?}`; `Enum.AuctionStatus.Active = 0` | default; no restrictions | n/a | read only when Blizzard's UI or Wuwei asked; Appraiser sends no query (P-018) |
| Which house is open | `C_AuctionHouse.CalculateCommodityDeposit(2318, 3, 100)` → depositCost? (client-side quote; Wuwei D-057), `C_Item.GetItemInfo` sell price; fallbacks `GetZoneText`/`GetSubZoneText` (Blackwater towns), `UnitFactionGroup("player")` | SecretArguments=AllowedWhenUntainted; none | n/a | pcall; a quote-less guess is retried at the next update |
| Money | `GetMoney()`, event `PLAYER_MONEY` | none | n/a | — |
| Transfer windows | `BANKFRAME_OPENED/CLOSED`, `MAIL_SHOW/CLOSED`, `AUCTION_HOUSE_SHOW/CLOSED`, `TRADE_SHOW/CLOSED`, `GUILDBANKFRAME_OPENED/CLOSED` (merchants are not transfers: D-007) | SynchronousEvent; none | n/a | — |
| Zone | `GetZoneText()`, `ZONE_CHANGED_NEW_AREA` | none | n/a | — |
| Enchanting skill | `GetProfessions()`, `GetProfessionInfo(i)` (rank 3rd, skill line 7th, modifier 8th; Wuwei `Exits.Ranks`) | undocumented (P-009) | n/a | pcall; skill line 333 or Forever's child 2940 |
| Character key | `UnitName("player")`, `GetRealmName()`, `UnitClass`, `UnitLevel` | UnitName: SecretWhenUnitNameIdentityRestricted; UnitClass: SecretWhenUnitIdentityRestricted | n/a | read at login; a secret name means no key and nothing is stored that session |

## Forever-specific considerations (reference/forever-vs-mainline.md)
- Quest frame: Mainline `QuestFrame`/`QuestInfo` load on Forever (`[Family]` = Mainline); the Camelot override folder replaces only `QuestFrameTemplates.lua`. Reward buttons are `LargeQuestRewardItemButtonTemplate`.
- Bags: Mainline `ContainerFrame.lua` plus Camelot `ContainerFrame.lua` (portrait and empty-slot icon only). Combined and separate bags both work; Appraiser hooks every container frame's `UpdateItems`.
- Bank: Camelot `BankFrame.lua` (tabbed bank, `C_Bank`); `C_Bank.ShouldUsePlayerBagsInBank()` changes how Blizzard lays out pages, not the container IDs. Appraiser reads containers, not the bank frame.
- Keyring: bag -1 (`Enum.BagIndex.Keyring`, Camelot `KeyRingMixin`, shown when `C_ActionBar.ShouldShowKeyring()`). Container frames can show its buttons; Appraiser doesn't scan or tag it (keys have no exit) and never compares its slots with a scan.
- Ranged slot 18 exists (Vanilla). No heirlooms, no specs: an upgrade is "usable and a higher item level".
- Character names are "Name Surname" (UnitName returns two parts on Forever); the key is `name surname - realm`.

## UX
- **Quest reward page** (choices only): each choice gets a small value line on its button (`1g 20s · AH Horde`, `45s · vendor`, `DE 30s`); the best gets a gold tint and **BEST**; an item-level upgrade gets a green **UP +N**. One chat line (on by default, `/appraiser quest off`): `Appraiser: best value [Link] 1g 20s (AH Horde) · upgrade [Link] (ilvl +4)`.
- **Bag slots:** a tag in the top-right corner: `AH` gold (Horde), `BW` orange (Blackwater), `DE` purple, `V` grey, `K` green. `/appraiser tags off` hides them.
- **Window** (`/appraiser`, addon compartment): three tabs.
  ```
   Appraiser · Bags                                   prices 3h old
   [AH] Linen Cloth ×40      Horde ~1g 12s (20 sell, rest vendor)
   [DE] Green Cloak          DE ~57s
   [V ] Grey Junk ×3         vendor 21c
   [K ] Healing Potion ×5    consumable
   ─────────────────────────────────────────────────────────────
   AH 12g 40s · DE 3g · vendor 80s · keep 9
  ```
  - **Bags:** one row per item (stacks merged), best value first.
  - **Worth:** this character's total and parts (money, bags, bank, mail, auctions, each with its age), then your other characters, then the account bank. The footer values all of it as one holding (D-006), so it can be lower than the rows added up.
  - **Session:** time, earned, gold per hour, money vs items; per zone: time, earned, g/h; the last sessions.
- **Slash:** `/appraiser` toggle · `bags|worth|session` open a tab · `tags on|off` · `quest on|off` · `keep <item link>` always keep (again: back to the rules) · `triage <item link>` never keep, e.g. surplus potions (again: back to the rules) · `newsession` · `forget <character>` drops another character's record (full key or a unique start of it, any case) · anything else prints the usage.

## Data contract: `Data/Values.lua` (generated by `wowf-analysis export-addon`, `appraise.py`; gitignored)
```lua
ns.VALUES = {
  generated = "…Z", build = "1.60.1.70959", houses = { 114, 117 },
  snap = { [114] = "…Z", [117] = "…Z" },         -- latest snapshot per house
  post = { min = 100, hours = 24, sellThrough = p, rate = { [114] = 0.025, [117] = 0.125 } }, -- D-009
  items = { [itemID] = "v,f,k|a,c,d|a,c,d" },      -- houses in `houses` order
}
```
- `v` vendor sell price per unit (ItemSparse.SellPrice); `f` flags: 1 binds on pickup, 2 quest item, 4 gear that cannot be disenchanted; `k` Enchanting skill to disenchant (present when any `d`).
- Per house: `a` AH exit per unit = `demand.ah_net(price, vendor, house)`: the sale price net of the cut, minus the deposits expected to be lost before a sale (D-002); `c` = `demand.cap(perDay10)`: the units one seller can expect to move (D-003); both absent when nothing sold there. `d` disenchant value per unit: expected materials, each at max(vendor, its `ah_net` where it sells).
- `post`: the deposit rule (`deposit.MIN_POST`, the house rates, `SELL_THROUGH`) for the small-post check (D-009). Absent in older files: the addon falls back to the same game rules and a placeholder p of 0.5.
- Empty field = absent; trailing empty fields and parts are trimmed. Only items with a vendor price or an exit are listed (about 12,500 items, ~350 KB; cap 1 MB, written atomically). All money is integer copper.

## Valuation (pure, `Value.lua`)
For `q` units of item `i` (ctx: `deSkill` = your Enchanting skill or nil, `bound`):
1. **Floor per unit** = max(vendor `v`, best `d` over houses if `deSkill >= k`).
2. **AH segments:** each house with `a > floor` (skipped when bound) offers `c` units at `a`. The best house first takes `min(left, c)`, then the next house. A segment is one post: it pays the 1s-minimum surcharge (D-009) and is skipped when that leaves it no better than the floor.
3. Everything left goes at the floor. Total = Σ.
4. The **kind** is the first unit's exit (`ah` + house, `de` + house, `vendor`), the **note** is the best DE value when you can't disenchant it.

## Data model (SavedVariables `AppraiserDB`, account-wide)
```
AppraiserDB = { version = 1, tags = true, questChat = true, tab = "bags", point = {…},
  chars = { ["Name Surname - Realm"] = {
      class, level, at, de,                              -- last seen; de = Enchanting skill (values alts' DE)
      money, bags = { [id] = { n, b } }, bagsAt,         -- b = bound units
      bank = { [id] = {n, b} }, bankAt, mail = { [id] = {n, b} }, mailMoney, mailAt, mailPartial,
      mailCODs = { { items = { [id] = {n, b} }, cod } },  -- mail with a COD charge, one entry per mail
      auctions = { [house] = { at, rows = { { id, n, expiresAt } } } },  -- live rows per auction house
      keep = { [id] = true | false },                    -- pinned keep / pinned not-keep
      session = { start, last, zone, money, items, zones = { [zone] = { t, e } } },
      sessions = { … last 10 … } } },
  account = { bank = { [id] = {n, b} }, at } }
```
Quantities are stored, never values: net worth reprices at every look, so it follows the latest export.

## Open questions / in-game verification
1. [ ] [TODO-INGAME] **Reward page.** Complete a quest with 2+ item choices (`/console scriptErrors 1`): each choice shows a value line, the best is tinted with **BEST**, the chat line names it. Nothing is selected for you (the Complete button still says choose a reward). Check `/dump GetQuestItemInfo("choice", 1)` returns name, texture, count, quality, isUsable, itemID.
2. [ ] [TODO-INGAME] **Upgrade mark.** A choice for an empty slot or a higher item level than your item in that slot shows **UP +N**; a red (unusable) choice never does; a cloth choice on a mail wearer never does.
3. [ ] [TODO-INGAME] **Layout.** The value line and tags don't cover the item name on one- and two-line names (both columns).
4. [ ] [TODO-INGAME] **Bag tags.** Open bags (combined and separate): every filled slot has a tag; a soulbound green shows `V` (or `DE` on an enchanter), a quest item `K`, a stack of cloth `AH`. `/appraiser tags off` clears them at once.
5. [ ] [TODO-INGAME] **Bank, mail, auctions.** Visit the bank, a mailbox and the AH (open the Auctions tab): the Worth tab fills each part with "just now". `/dump AppraiserDB.chars` keys look like `Name Surname - Realm`. Visit both houses: `/dump AppraiserDB.chars["<you>"].auctions` has a 114 and a 117 entry, each with your listings' expiry times; a COD mail never makes mail negative.
6. [ ] [TODO-INGAME] **Earnings.** Kill and loot a few mobs: Session shows money and items earned in this zone. Vendor junk: earnings barely move (the item's value leaves as its money arrives). Deposit an item at the bank or post it at the AH: earnings don't change.
7. [ ] [TODO-INGAME] **Reload.** `/reload` mid-session keeps the session (time and earnings continue).
8. [ ] [TODO-INGAME] **Combat.** Loot and open bags in combat (open world and a dungeon): no Lua errors, tags appear and update.
9. [ ] [TODO-INGAME] **Prices age.** The window header says how old the export is; after `wowf-analysis export-addon` and `/reload` it drops.
10. [ ] [TODO-INGAME] **Reward page clearing.** On a reward page with labels, press Back / close the quest frame / accept a different quest: no label stays on the buttons. With an uncached reward (fresh login), values appear first and BEST and the chat line follow once all choices load.
11. [ ] [TODO-INGAME] **Keyring and soulbound stacks.** With the keyring shown, open bags: no tags on keys and no lag. A stack split into a soulbound and a tradable part (e.g. quest-reward potions plus bought ones) tags each slot by its own status.
12. [ ] [TODO-INGAME] **Equip a bag.** Swap a bag from your bags into a bag slot: Session item earnings don't move. `/dump C_Container.ContainerIDToInventoryID(1)` returns a number above 19.
13. [ ] [TODO-INGAME] **Deposit probe.** At each house with the AH open: `/dump C_AuctionHouse.CalculateCommodityDeposit(2318, 3, 100)` returns about 900 (faction) or 4,500 (Blackwater), so auctions file under the right house.

## Decisions
- D-001 (2026-11-20): **The pipeline ships exit components, the addon picks the exit.** Which exit is open depends on client-only facts (bound or not, Enchanting skill, how many you hold), so the pipeline exports per house `a`, `c`, `d` and the item facts, and `Value.Exit` chooses (as Athanor D-001). No precomputed "best" letter: two places computing the same rule would drift.
- D-002 (2026-11-20, revised the same day): **The AH exit is the shared model's `demand.ah_net`.** One exit model for every addon export (`wowf_analysis/demand.py`, also Athanor's): per unit sold, the sale price net of the cut, minus the deposits expected to be lost before a sale: a 24 h listing's deposit (vendor × 2.5 %/h at a faction house, 12.5 %/h at Blackwater) × (1 − p) / p at the realised sell-through p of the owner's own listings (`deposit.SELL_THROUGH`, `deposit_cost_per_sale`; P-014). This replaces the first draft's "one lost deposit per sale", which assumed about 50 % sell-through. Disenchant materials take the same exit (max of vendor and their `ah_net` where they sell): valuing them at the raw AH price would hand an enchanter a free AH exit and tilt the verdict toward DE. What breaks: p rests on a small sample of own listings (Wuwei's ledger calibrates it); fast sellers are under-valued, slow ones still over-valued.
- D-003 (2026-11-20, revised the same day): **Demand caps value holdings: `demand.cap`.** `c` = DEMAND_SHARE (0.25, speculative) × DEMAND_DAYS (3) of inferred sales per house. The inferred demand counts vanished listings, cancels and reposts included, so one seller gets a share of it, not all of it. An item with an AH price but no recorded sales has no AH exit (the first draft gave it one unit). Holding 200 Linen Cloth values about `c` at the AH price and the rest at the floor (DE or vendor), at both houses best first, so net worth and the bag verdict don't count a market that can't absorb your stack. Same model, same numbers as Athanor.
- D-004 (2026-11-20): **Upgrade = usable and a higher item level in that slot.** No stat weights (classes value stats differently; Forever has no specs). Rules: the item must be usable (`isUsable` on the reward page, `C_PlayerInfo.CanUseItem` in bags); armor in body slots must be at least the armor type you wear there (cloth < leather < mail < plate) so a warrior isn't told to wear a cloth robe; rings and trinkets compare with your lower one; a two-hander compares with both hands (and makes no claim when a hand holds something whose item level isn't known yet); a one-hand weapon compares with the main hand, or with the weaker hand when the off hand holds a weapon (dual-wield), never with a shield or held item; an off-hand is never an upgrade while you wield a two-hander; an empty slot is an upgrade. Shirts, tabards, bags and ammo are never compared. What breaks: item level is a crude proxy at low levels (a +stam green can beat a higher-level white).
- D-005 (2026-11-20): **Bag verdict order.** (1) pinned (`/appraiser keep`); (2) quest item; (3) consumables and ammo you can use (`C_PlayerInfo.CanUseItem`) → keep; one you can't use (another class's, a profession you lack) is triaged like anything else; (4) an item-level upgrade → keep; (5) nothing to sell (no vendor price, no exit) → keep; (6) otherwise the exit: **AH** when its total for your stack beats the all-floor value by at least 50c and 10 %, else **DE** (enchanter with the skill, and DE beats vendor), else **vendor**; an item with no floor at all whose AH value is under 50c is kept as "not worth listing". A non-enchanter sees `DE value X` as a note on the row. Soulbound units never get AH: a stack that is partly soulbound gets one verdict for its tradable units and one for its soulbound units, and each bag slot is tagged by its own. What breaks: "keep" for consumables is generous (sell surplus potions yourself); pin with `/appraiser keep <link>` to override either way.
- D-006 (2026-11-20): **Net worth reprices stored quantities.** Bags are counted live; bank, mail and auctions are the last snapshot with its time. One item's units across all parts share one demand cap (the value is split by share), so parts add up to the total. Equipped gear is not net worth. A mail with a COD charge is worth its items less the charge and never less than nothing (you can leave it unpaid). Owned auctions are stored **per house** (`auctions[house] = { at, rows }`; which house is open comes from the deposit quote as in Wuwei D-057, reimplemented here); a snapshot is taken only while the AH is open, the first list of a visit is ignored when empty (Wuwei D-047: it can arrive before the server answers), each row expires at its `timeLeftSeconds` (24 h when unknown) and a snapshot older than 24 h counts for nothing. Sold rows (`status` Sold) aren't counted: their money is in your mail or purse. Active auctions are valued like bag items, not at their asking price. The account bank (if `C_Bank.CanViewBank(Account)`) is shown once, not per character. **The all-characters footer** values everything as one holding: one demand cap per item across characters, and DE at the best enchanter's skill among them (any character can be mailed the item). What breaks: an empty owned list at the first update of a visit when you really have no auctions leaves the old snapshot until its rows expire; a house guessed without a quote (no item data) can file a snapshot under the wrong house until the next update.
- D-007 (2026-11-20): **Earnings = money change + value change of what you carry and wear, outside transfers.** Every `PLAYER_MONEY` and every bag/equipment change is valued (items: the change in `Value.Exit` of the new vs old count, bound flag ignored so equipping is neutral). While a bank, mailbox, AH, trade or guild-bank window is open, changes are transfers and only move the baseline. Merchants count: selling an item converts it (its value leaves as money arrives), buying costs. Consumables used and items destroyed count as spent. Earnings are attributed to the zone you are in (`GetZoneText`); time per zone is the wall time spent there. A session continues across logouts shorter than 15 minutes (so `/reload` keeps it); the last 10 sessions are kept. For 5 seconds after login bag and money changes only set the baseline (both fill in after login; without this the whole inventory could count as loot). Carried items include the equipped bags (`C_Container.ContainerIDToInventoryID`), so equipping a bag is neutral. A session with no played time is not kept in the history; `/appraiser newsession` counts the time up to now before it starts a new one. One bag scan per burst of bag and equipment events (`C_Timer.After(0)`) feeds the earnings, the tags and the window. What breaks: an item's value moves with each export, so the same session reads differently after a new export; AH profits are deliberately not earnings (Wuwei's ledger).
- D-008 (2026-11-20): **No action, only labels.** Appraiser calls no protected or state-changing API (the harness scans the source for selling, using, taking, posting, querying and choosing calls). Overlays are our own child frames on Blizzard's bag and reward buttons, which are plain `ItemButton`/`Button`s, not secure templates, so they are safe to create and update in combat. Quest labels never touch `QuestInfoFrame.itemChoice`. Appraiser sends no AH query: it reads owned auctions when Blizzard's UI (or Wuwei) has loaded them (P-018).
- D-009 (2026-11-20): **A small post pays the 1s deposit minimum.** A post's deposit is max(1s, vendor × rate × 24 h × units) (`deposit.MIN_POST`, [INGAME]), and `a` only took the per-unit part off. The addon knows the stack, so it prices the rest: each AH segment is one post, and its total loses (1s − units × per-unit deposit) × (1 − p) / p when that is positive (`Value.PostSurcharge`; constants from the data file's `post`). A segment the surcharge leaves no better than the floor goes to the floor. So one cheap unit (a 2s green, a single linen cloth) is not tagged AH when a failed post costs more than the sale gains. Done in the addon, not the pipeline, because the surcharge depends on how many units you post. What breaks: you may post several stacks of one item (each pays its own minimum); the rule assumes one post per house.
