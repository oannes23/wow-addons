# Pitfalls log

Append-only. Each entry: **symptom → cause → rule**. Read this before starting work on any addon. Add an entry whenever a mistake costs more than one iteration.

## P-001 · WOW_PROJECT_ID for Forever is 18, not 1 (2026-11-06)
- Symptom: a fan guide (wowforeverguides.com) claims `WOW_PROJECT_ID == 1` on Forever.
- Cause: secondary sources conflate "shares Mainline UI" with "is Mainline".
- Rule: Forever is `WOW_PROJECT_CAMELOT = 18` ([SRC] `Blizzard_ProjectConstants/Camelot/ProjectConstants.lua`). Prefer feature detection over project-ID checks.

## P-002 · Classic Era knowledge doesn't transfer (2026-11-06)
- Symptom: the content looks like Vanilla, so it's tempting to write Classic Era (1.15.x) addon code.
- Cause: Forever's *content* is Vanilla-era. Its *client/API* is Mainline 12.1.5.
- Rule: always look up APIs in the `forever` branch. Classic Era addons need porting.

## P-003 · Midnight secrets apply (2026-11-06)
- Symptom: code that compares `UnitHealth()` or reads CLEU works out of combat and errors or silently does nothing in instances.
- Rule: see [secret-values.md](secret-values.md). Write the secret-safe path first and test it in a dungeon.

## P-004 · Deprecated global shims may not load on Forever (2026-11-06)
- Symptom: `GetSpecialization()` is nil on Forever even though it works on Midnight.
- Cause: `Blizzard_DeprecatedSpecialization.toc` has `## AllowLoadGameType: classic, standard`, which excludes `camelot`. Other `Blizzard_Deprecated*` addons load everywhere, but their per-file `_[Game].lua` variants may not have a Camelot file.
- Rule: call the `C_*` namespaced API directly. Never rely on a deprecated global. Check with `rg -n "^\s*Name\s*=" ... Blizzard_Deprecated*` plus the TOC gating.

## P-005 · Unconditional-secret APIs make useless trigger probes (2026-11-06)
- Symptom: we suggested `issecretvalue(UnitHealth("target"))` in and out of instances to learn when secrecy kicks in. It returns `true` everywhere, so the comparison tells us nothing.
- Cause: didn't check the flag type first. `UnitHealth` is `SecretReturns=true` (always secret), not `SecretWhen*` (conditional).
- Rule: before proposing an in-game probe, run `tools/wowapi.py fn <API>` and pick an API with a `SecretWhen*` flag, or query `C_Secrets.Should*BeSecret()` directly.

## P-006 · In-game probes must be self-describing (2026-11-06)
- Symptom: a bare `/dump UnitPosition("target")` returned coordinates, which we briefly read as "NPC positions are readable". A labeled follow-up showed `nil` coordinates for the mob. A `/run` with arithmetic printed nothing at all (a silent Lua error on nil).
- Cause: unlabeled output (unclear which unit or call produced it), and Lua errors hidden when `scriptErrors` is 0.
- Rule: probes print labels and the unit identity (`UnitIsUnit(u,"target")`, `UnitExists(u)`) and wrap risky math in `pcall`. Ask the user to run `/console scriptErrors 1` first. **One surprising result is never a finding**: tag it [TODO-INGAME] until a cross-check agrees.

## P-007 · Multi-line chat probes get merged when pasted (2026-11-07)
- Symptom: `'(' expected near '<eof>'`. The message ended `...end/run QTSD=function`. Two `/run` lines (a helper definition plus a caller) were pasted into chat together, the newline was lost, and the message was cut at 255 characters.
- Cause: we split a probe over 255 characters into dependent lines and assumed the user would send them one at a time.
- Rule: every chat probe is **one self-contained `/run` line of 255 characters or fewer**. Check with `awk '{print length($0)}'` and parse it with `uv run --no-project --with luaparser python -I` before handing it over. If later probes need a helper, define it inside the first probe's single line. Tell the user to send each code block as its own message.

## P-008 · "Not in GlobalAPI.lua" does not mean "does not exist" (2026-11-09)
- Symptom: `wowapi.py exists GetCVar` said `in_GlobalAPI: false`, and a review nearly rewrote working code to `C_CVar.GetCVar`. Blizzard's own AH sell frame calls `GetCVar`.
- Cause: Ketho's `GlobalAPI.lua` lists C-side globals only. `GetCVar` is a Lua function defined in `Blizzard_SharedXMLBase/CvarUtil.lua` [SRC]. Same class as P-004, opposite direction.
- Rule: read all three fields of `exists` (`in_GlobalAPI`, `documented_as`, `lua_defined_in`). For a Lua-defined global, also check that its file's addon loads on Forever (TOC `AllowLoadGameType`) and that Blizzard code under `Shared/` or `Camelot/` calls it.

## P-009 · `wowapi.py fn` misses undocumented C functions (2026-11-14)
- Symptom: `wowapi.py search GetAllRecipeIDs` found nothing, so `C_TradeSkillUI.GetAllRecipeIDs` looked absent on Forever, and the recipe-enumeration design nearly assumed a classic `GetTradeSkillInfo` list.
- Cause: the generated docs (`Blizzard_APIDocumentationGenerated`) omit many C functions that Blizzard's own UI calls: `C_TradeSkillUI.GetAllRecipeIDs/GetFilteredRecipeIDs/GetCategories/GetCategoryInfo/GetSubCategories/GetRecipeCooldown`, `GetLootSlotInfo/GetLootSlotLink/GetLootSlotType/GetNumLootItems/GetLootSourceInfo`, `GetProfessions/GetProfessionInfo`. They exist (`exists` shows `in_GlobalAPI` true) but their **secrecy flags, argument and return types are unknown** [SRC, 1.60.1.70862]. Forever uses the modern Professions UI (`Blizzard_Professions`, `Camelot/` overrides only re-implement tabs and art), so the Mainline `C_TradeSkillUI` is the enumeration API.
- Rule: when `fn`/`search` finds nothing, run `exists <name>` and grep the Blizzard UI source for call sites (`grep -rnE "Name" reference/upstream/wow-ui-source/Interface/AddOns`) to recover signatures from usage. Treat such APIs as flag-unknown: pcall, type-check, `issecretvalue`, and list them as [TODO-INGAME] in the spec.

## P-010 · lupa table fields named like Python dict methods (2026-11-14)
- Symptom: a harness assertion on a mocked Lua record failed, then raised `'cython_function_or_method' object has no attribute 'values'`. `rec.items` and `rec.keys` returned lupa's `_LuaTable.items`/`.keys` methods, not the Lua fields.
- Cause: lupa exposes `keys()`, `values()`, `items()` as Python attributes on every Lua table; attribute access prefers them over same-named Lua fields.
- Rule: in `tools/luatest` mocks never name Lua fields `keys`, `values` or `items` if Python reads them with dot syntax; read them as `t["keys"]` or rename (`sentKeys`, `nitems`).

## P-011 · `GetItemInfo` sell price is not the vendor price (2026-11-15)
- Symptom: analysis flagged Iron Grenades (item 4390) on the Horde AH at 1.8s as a vendor flip against a 5s sell price. In game, the tooltip sell price is **1s 25c**.
- Cause: the `sell` field in collector `dim/items.csv` comes from `GetItemInfo` (ItemDataExport, 2026-11-09), which returned 500c. The value the vendor actually pays differs: here exactly 4× lower [INGAME 2026-11-15]. Not a global scale: Deviate Scale (6470) shows 20c in both `GetItemInfo` and the tooltip [INGAME 2026-11-15], so the gap is item-specific (likely a hotfix after the 2026-11-09 export, or a client-cache value).
- Rule: never base a trade on `GetItemInfo` sell prices or on `dim_items.sell`. Treat them as an upper bound until a tooltip comparison across several items settles it, and in game confirm with one cheap test sale. Deposits and disenchant-versus-vendor comparisons that use `sell` inherit the error.


## P-012 · Owned-auction rows are not one-per-auction; AUCTION_CANCELED is not a cancel (2026-11-16)
Wuwei's ledger assumed each owned auction is one row and that `AUCTION_CANCELED` means a cancel. The first partial commodity sale broke both assumptions: the Sold part came back as its own row under the same auctionID, priced as a total, and the cancel event fired with no cancel. The result was a phantom cancel, a sale booked at 21× its price (+24g of fake profit) and a duplicate post. **Rule:** group owned rows by auctionID, price sales from the recorded asking price, and confirm every event-driven outcome against the next owned list. Cross-check any inferred ledger outcome against the hourly archive by auction ID before trusting it (Wuwei D-047, `reference/auction-house.md`).

## P-013 · A mail's header and attachments change while it sits in the inbox (2026-11-16)
- Symptom: Wuwei 0.4.0 recorded 8 invoices for 4 AH mails on the first real mailbox visit; a single 8g99s pattern sale counted twice.
- Cause: the dedupe key included `GetInboxHeaderInfo` money (0 once the gold is taken), the first attachment's link and quantity (gone once taken; the link may also be nil on the first `MAIL_SHOW` scan) [INGAME]. The first attachment is also only one stack of a multi-stack return.
- Rule: identify a mail by fields that cannot change (subject, sender, estimated arrival) and treat everything else as enrichment of the record already made. Quantities come from the subject's `AUCTION_MAIL_ITEM_STACK` `"%s (%d)"` suffix, not from attachments. Test dedupe against the full mail lifecycle (unloaded → loaded → partly taken → gone), not just "seen twice" (Wuwei D-049).

## P-014 · AH deposits are per unit and scale with vendor price × hours; Blackwater is 5× (2026-11-16)
- Symptom: twice the owner bought haul stock (a003 "shuttle" list) and then could not afford the Blackwater deposits to list it. a003 had modelled the deposit as "about 1s per listing; negligible".
- Cause: deposit = vendor sell price × rate × hours × **quantity**. Faction AH rate 2.5%/h, confirmed exactly by the 2026-11-16 harness invoice (625c vendor × 2.5% × 24 h = 375c deposit) [INGAME n=1]. Durations on Forever are **2 h, 8 h and 24 h** (the Vanilla set; there is no 12 h) [INGAME, owner 2026-11-16]. Blackwater 12.5%/h, so 2 h = 0.25×, 8 h = 1× and 24 h = 3× vendor per unit [INFER: Classic neutral-AH schedule; confirm with `C_AuctionHouse.CalculateCommodityDeposit(itemID, duration, qty)` at the Blackwater AH]. Food and bars (Jungle Stew, Barbecued Buzzard Wing, Mithril Bar: vendor 3-4s, bought at 4-11s) carry a Blackwater 24 h deposit close to or above their purchase price. The deposit is refunded on sale and lost on expiry, so it is cash locked up while listed and lost if the item doesn't sell.
- Rule: every buy recommendation states the **cash to list** (deposit at the destination) next to the capital, the **break-even listing hours** (net margin ÷ (vendor × hourly rate): how long a unit may sit listed before deposits eat its margin), and the expected value at our **realised** sell-through (own invoices and outcomes), not the inferred-demand estimate. Never assume stock will sell. Never call a deposit negligible without computing vendor × rate × hours × qty. Items whose vendor price is near the purchase price are deposit traps on Blackwater.

## P-015 · `tools/wowapi.py` "only prints its usage" in a zsh loop (2026-11-17)
- Symptom: `for q in "fn UnitHealth" ...; do uv run ... tools/wowapi.py $q; done` printed the usage text for every query, with no error. A subagent concluded the tool was broken and read the API docs by hand instead.
- Cause: zsh does not word-split unquoted `$q`, so the tool got one argument (`"fn UnitHealth"`) and fell through to usage.
- Rule: in zsh write `${=q}` (or call the tool once per query). If the tool prints usage, check the argv before assuming it is broken.

## P-016 · Zone level ranges are empty on Forever: `C_Map.GetMapLevels` has no data (2026-11-17)
- Symptom: StraightHook's zone colours (copied from the world map's `AreaLabelDataProvider`) never showed; every zone was white with no "N–M" range.
- Cause: Forever's client tables set `ContentTuningID = 0` on every zone in UiMap and AreaTable [SRC: wago.tools DB2, wowf 1.60.1.70938]. The map's level ranges come from that tuning, so `GetMapLevels` returns nothing usable [INGAME 2026-11-17: `0, 0, 0, 0`]. Classic Era's client has no zone tuning either.
- Fix: ship the Vanilla ranges keyed by uiMapID (`StraightHook/Guide.lua` `Guide.ZONE_LEVELS`) and let the API override when it answers. Forever's new zones (Mount Hyjal 2482, Zephras Isle 2521/2665, Riverglades 2548, Shen'dralas 2652) have no known range.

## P-017 · Test for a secret before any other use: `v == ""` on a secret is an error (2026-11-18)
- Symptom: Headcount 0.1.0 threw Lua errors in Wailing Caverns although it "checked" every name with `issecretvalue`. The offline harness passed.
- Cause: the check came last: `type(v) ~= "string" or v == "" or issecretvalue(v)`. The comparison runs first and comparing a secret errors [SRC: secret-values.md; this failure INFER, no error text]. The harness's secret was a plain table, so `SECRET == ""` was just `false`.
- Rule: `issecretvalue(v)` is the **first** test on any value the game hands you; route values through one helper (`Str`/`Num`) and use nothing else. In Lua 5.1 mocks, model a secret as `newproxy(true)` with erroring metamethods and a `type()` that reports the real type, and add a static check for `==`/`~=` comparisons, which no metamethod can trap across types.


## P-018 · An addon's AH queries can knock the player's search out of the throttled queue (2026-11-20)
- Symptom: Wuwei's steals scan was running; the player clicked Search on a steal it had just found. Blizzard's buy frame hung, and after reopening the AH the listing was gone.
- Cause [INFER]: AH searches go through a client-side throttled-message queue (`AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED/SENT/DROPPED`, `IsThrottledMessageSystemReady`). The scan kept sending `SearchForItemKeys` on its own schedule. Its next query evidently replaced the player's queued item search, which was then dropped. Blizzard's buy frame doesn't handle a drop, so it waits forever.
- Rule: any background query loop must stop **before** the player's own search is sent, and a post-hook on Blizzard's search methods (`QueryItem`, `SendBrowseQueryInternal`) must stop it for searches made in Blizzard's UI. If the addon sends the search itself, resend it on `..._MESSAGE_DROPPED` once the queue is ready. Cap the resends.

## P-019 · A secret mock loaded after the addon tests nothing: file-top `local type = type` captured the real one (2026-11-20)
- Symptom: Wuwei 0.8.0's harness passed with the `issecretvalue` guard removed from `Vendor.lua`'s `Num` (a mutation check survived).
- Cause [SRC: lupa harness]: the `newproxy` secret mock overrides the global `type` so a secret reports "number"/"string". The addon's files upvalue `type` at load time, so a mock executed after boot never reaches them: a secret then reads as `userdata`, and the type check rejects it before the missing secret test can matter.
- Rule: load secret mocks **before** the addon files (`boot(extra=...)`), and mutation-check each secret guard; a surviving guard mutant usually means the mock isn't in effect.

## P-020 · `cond and nil or x` is always `x` in Lua (2026-11-24)
- Symptom: Helm's legend printed "Bar 1 #4" on top of every bar icon (in-game screenshot). The harness passed: it checked
  that the icon was shown, never that the text was empty.
- Cause [SRC]: `text = hasIcon and nil or Label(cmd)`. Lua's `a and b or c` idiom works only when `b` is truthy. With
  `b = nil` it falls through to `c` every time.
- Rule: never put `nil` or `false` in the middle slot. Use `if not icon then text = Label(cmd) end`. When a value is
  meant to be absent, the test asserts that it is absent (`== ""` / `is None`), not only that the alternative is
  present.

## P-021 · A UI that edits a proxy of a Blizzard system wrote the real system (2026-11-24)
- Helm's legend shows what pad keys press on the action bars. Edit mode's drag-and-drop called `PlaceAction` on those
  slots, so every drop rearranged the owner's real keyboard bars. That broke the addon's founding rule (D-001: "don't
  mess up my bars"), and nothing could undo it. The tests passed, because they asserted that `PlaceAction` was
  called.
- Rule: before building an editor, write down what it may **write**: which persistent player state (bars, bindings,
  CVars, macros, Edit Mode layouts) it touches. If it touches anything the spec protects, store the data in the
  addon instead. Make the protected writes forbidden calls in the mock, and assert zero of them.
- When a feature writes shared player state, say so in plain words before the owner tries it in game ("this changes
  your keyboard bars too"). Don't bury it in "it goes onto the bar slot".


## P-022 · Writing a Blizzard money input from its own change hook gets overwritten (2026-11-28)
- `LargeMoneyInputFrame:SetAmount` writes the copper, silver and gold boxes in turn. Each box's `OnTextChanged` fires
  the owner's callback synchronously: for the AH sell frames that is `UpdatePostState`
  (Blizzard_MoneyFrame/Shared/MoneyInputFrame.lua:37, :101). An addon that post-hooks `UpdatePostState` and calls
  `PriceInput:SetAmount` there runs in the middle of Blizzard's write. Blizzard's remaining boxes then land over it.
  Wuwei 0.14.0's carry fill worked once per `/reload` and was clobbered on every later item (Wuwei D-075).
- Also: the item sell frame sets `listDisplayedItemKey` only after its base `SetItem`, so a hook running during the
  pick still sees the previous item's key and search results.
- Rule: never write a Blizzard input from inside a hook its own writes trigger. Defer the write (`C_Timer.After(0)`),
  re-read the state when it runs, and check that the data you read belongs to the current selection. In the mock, make
  the input's setter fire the hook once per box, so the test can reproduce the clobber.

## P-023 · `CachePendingPost` runs only when a post needs confirmation (2026-11-29)
- Symptom: Wuwei's D-085 deposit capture never fired on Forever. Of 305 post rows (11-15 to 11-29, Wuwei 0.20.1 included, both houses, commodities and gear) every one had `src = "OWNED_AUCTIONS_UPDATED"`, `inferred = true` and no `deposit`; none came from `AUCTION_HOUSE_AUCTION_CREATED`.
- Cause: the hook was on `CachePendingPost`, on the assumption that Blizzard calls it after a successful post. `StartPost` (`Blizzard_AuctionHouseUI/Shared/Blizzard_AuctionHouseCommoditiesSellFrame.lua:117`, `...ItemSellFrame.lua:489`) is `if not C_AuctionHouse.PostCommodity(...) then self:ClearPost() else self:CachePendingPost(...) end`, and `PostCommodity` / `PostItem` return `needsConfirmation`. A plain post returns false and goes straight to `ClearPost`, so `CachePendingPost` only runs for the warning-dialog case. No Camelot override of the sell frames exists. [SRC]
- Also: `AUCTION_HOUSE_AUCTION_CREATED(auctionID)` does exist on Forever (SynchronousEvent, "not used in the base UI"), so the event side was fine; only the cached context was missing.
- Rule: hook `StartPost`, which always runs. A post-hook on it sees the arguments but the frame is already cleared (`ClearPost` empties the item), so compute from the arguments (`CalculateCommodityDeposit(itemID, duration, quantity)`, `CalculateItemDeposit(ItemLocation, duration, quantity)`), not from frame getters. Expire the cached post (a refused post never produces the event). Before trusting a "Blizzard calls X after Y" hook, read the call site, and check a real ledger for rows from the hook's path.


## P-024 · An owned-auctions list read mid-query is incomplete, and a missing auction is not a sold one (2026-11-30)
- Symptom: Wuwei's ledger booked whole books of live auctions as `sold` and, a second later, as new `post` rows with the **same** auction IDs. It happened at every relog and Auctions-tab visit (11-30: 106 phantom pairs, ledger "sales" 125 against 55 mail invoices since the trading epoch). D-047 had already guarded the visit's *first* empty list; the phantoms came from a later one.
- Cause: `OWNED_AUCTIONS_UPDATED` fires while a `QueryOwnedAuctions` answer is still arriving (two queries per AH open since Wuwei 0.21.0: the ledger's and the repost check's, plus Blizzard's Auctions tab). A list read then lacks live auctions, often entirely (empty). Wuwei resolved every auction absent from any list after the first as gone. [INGAME: ledger rows 11-30 08:30–16:59Z] The completeness flag exists: `C_AuctionHouse.HasFullOwnedAuctionResults()`, which Blizzard's Auctions list uses as its "has full results" (`Blizzard_AuctionHouseAuctionsFrame.lua:236`). [SRC] With the Auctions tab open: 5 auctions and `true`; closed: 0 and `false` [INGAME 2026-11-30].
- Rule: never infer "gone" from one read of a server-filled list. Gate on the list's own completeness flag, defer an empty list to the end of the visit, send one query per visit, and make the inference undoable (an ID seen again cancels the guess). Check a real ledger for the same ID appearing twice in one second.


## P-025 · ItemSparse.SellPrice > 0 does not mean a merchant buys the item (2026-11-30)
- Symptom: Wuwei's Snipes tab listed Blinding Powder (5530) as a vendor-profit snipe at its ItemSparse price of 125c. The merchant refused it [INGAME 2026-11-30]. Its AH book sat under that "vendor price" in 39 % of hours: a real vendor exit would have cleared it.
- Cause: the item has a SellPrice in the extracted DB2, but no merchant pays it. ItemSparse `Flags_1 & 0x1000` is set on it and on 417 other items (rogue poisons, enchanting materials, "Bloated" fish, legendaries) and on no vendorable reagent checked; reading that bit as "no vendor sale" is [INFER], pending a second item tested (Wuwei checklist 83). Related: P-011 (GetItemInfo's price can be 4x too high).
- Rule: a vendor price used as an **exit** (snipe floors, "vendor it" advice) needs a second source: the game's tooltip data (`C_TooltipInfo.GetItemByID`, `SellPrice` line or `ITEM_UNSELLABLE`) in the addon, and the no-sell flag plus a confirmed list in the pipeline. Keep using SellPrice for deposits. A book that sits under the vendor price for hours is itself a sign the vendor exit isn't real.

## P-026 · At PLAYER_LOGOUT the bags read empty and GetMoney() reads 0 (2026-12-02)
- Symptom: Wuwei 0.23.0's bank-alt snapshots (D-102 bags/mail, D-104 gold) showed both alts with 0 items in their bags and 0 copper, each stamped with the logout time; the owner had 3 unposted manuals in the bags and gold on both alts [INGAME 2026-12-02]. The pipeline's reconciliation counted the bag goods as missing stock.
- Cause: Wuwei scanned on `PLAYER_LOGOUT`. By then `C_Container.GetContainerItemInfo` returns nothing for the bag slots and `GetMoney()` returns 0, so the scan wrote empty counts over the last good ones. `/wuwei stock` in play read correctly, which hid it.
- Also: a read at the first `PLAYER_ENTERING_WORLD` may run before the bags load; schedule it instead.
- Rule: never snapshot player state at `PLAYER_LOGOUT`: the SavedVariables keep the last in-play read anyway. Read on change events (debounced) and schedule the login read. If a snapshot must survive a teardown, treat an all-empty read as "unreadable" and keep the previous value.

## P-027 · GetSendMailPrice() includes the gold attached (2026-12-03)
- Symptom: Wuwei 0.23-0.24 logged a 150 g letter between the bank alts as 150 g + 1s80c of postage; the pipeline's money report showed 150 g of postage and a +131 g cash gap [INGAME 2026-12-03].
- Cause: `GetSendMailPrice()` is the letter's whole cost, postage (30c per attachment, 30c bare) plus `GetSendMailMoney()`. Blizzard's MailFrame compares it with `GetMoney()` and shows it as the cost of sending [SRC Blizzard_MailFrame/MailFrame.lua, forever branch].
- Rule: postage = `GetSendMailPrice() - GetSendMailMoney()`. Don't read the price as postage.

## P-028 · ItemSearchResultInfo.buyoutAmount is per unit, even when quantity > 1 (2026-12-05)
- Symptom: Wuwei 0.24's seller map put another player's 5x Recipe: Elixir of Giant Growth at 20s each. They had posted at 99s99c each and all 5 sold [INGAME 2026-12-05, the poster's own report]. The same happened to 2x Black Tabby (3g49 read as 1g75) and 3x Elixir of Spirit (2g read as 67s).
- Cause: D-105 divided `buyoutAmount` by `quantity` for item search results, assuming it was the auction's total like a sold row in `GetOwnedAuctions()` (see `reference/auction-house.md`). For item search results it is the per-unit price: Blizzard's ItemSellFrame copies `searchResult.buyoutAmount` straight into its per-unit price box [SRC Blizzard_AuctionHouseItemSellFrame.lua:325-326].
- Rule: in `ItemSearchResultInfo`, `buyoutAmount` and `bidAmount` are per unit. Commodity results already give `unitPrice`. The only "total" `buyoutAmount` we know of is the `status == Sold` row of a partly sold commodity auction in `GetOwnedAuctions()`. Test any price field with a multi-quantity case before dividing by quantity.

## P-029 · Blizzard getters that fill a cache lazily taint it when an addon calls them (2026-12-05)
- Symptom: with Drift 0.1.0 moving the bags, the owner sometimes got an action-blocked error at the AH (posting, buying, using bag items), fixed only by disabling Drift until the next reload [INGAME 2026-12-05, owner report].
- Cause: `ContainerFrameSettingsManager:GetBagsShown()` builds `self.bagsShown` on first call after Blizzard marks it dirty (every bag open or close) [SRC Blizzard_UIPanels_Game/Mainline/ContainerFrame.lua:2615-2631]. An addon calling it while the cache is empty creates the table from insecure code, so the table is tainted. Blizzard's secure `UpdateContainerFrameAnchors` then reads it (ContainerFrame.lua:1390), and the tainted execution reaches restricted calls (`C_AuctionHouse.PostItem`, `C_Container.UseContainerItem`). `ContainerFrameUtil_EnumerateContainerFrames` has the same shape (ContainerFrame.lua:2367). The chain is [INFER] until a taint log confirms it (Drift checklist 6).
- Rule: from addon code, never call a Blizzard function that caches into a table Blizzard's secure code reads later (`if not self.x then self.x = ... end`). Read the cache with `rawget` if it exists, or read the underlying frames directly. Calling a pure getter is fine; check the source for lazy assignment first. Test: `issecurevariable(tbl, "field")` stays `true`.

## P-030 · A fix to a shared misread applied to one reader only (2026-12-09)
- Symptom: P-028 was fixed in Wuwei's seller map (Sellers.lua, D-109) on 12-05, but the post box's listing verdict (`Carry.Live`) kept dividing `buyoutAmount` by `quantity` for four more days. Multi-copy listings of recipes and pets read 2 to 5 times too cheap there, so the verdict showed phantom undercuts and phantom HOLDs [SRC, found by a read-only review on 2026-12-09; Wuwei D-121].
- Cause: the pitfall was logged against the symptom's file, not against the field. Nobody grepped the other readers of `buyoutAmount`.
- Rule: when a pitfall is about what a field means, grep every reader of that field in the repo (`grep -rn '<field>' addons`) in the same change, fix or clear each one, and name them in the pitfall.
