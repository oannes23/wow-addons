# Changelog

## Unreleased
- **Match the cheapest listing, never undercut it by 1c** (SPEC D-115). When someone has listed under your carry ask since the plan, the post box now says `cheaper since the plan: ... → match at X` and the Accept key sets their exact price (it used to set 1c less). Reposts offer the live floor itself, too. At the same price the newer auction sells first, so matching is enough.
- **Fix: multi-copy listings no longer look cheap in the post box** (SPEC D-121). An auction of several copies (five recipes, two pet cages) was read as its price divided by the number of copies, so the post box could report an undercut, or say HOLD, when nobody was cheaper. The game's price is already per copy (the same fix the seller sightings got in 0.25.0). The `(N under the ask)` count is now in units.
- **HOLD's second press no longer sets the plan ask** (SPEC D-115). When Wuwei says HOLD and you press Accept twice, the price box now gets the lowest price you allow: the cheapest listing's price if it is still above your min and your cost, else your min (or your break-even after the cut, if that is higher). The HOLD line says which (`· Accept twice sets X`). Posting at the plan ask behind a cheaper listing only paid a deposit to wait.
- **One floor in the post box** (SPEC D-122). For a carry item the daily plan's line and its second "plan floor" are gone, as is `not in the plan`. The price says who put it there: `Blizzard default`, `set by Wuwei` or `typed`. The 15% Blackwater cut is no longer marked `(assumed)`. A HOLD with a price under your floor in the box shows one red line instead of three. Pressing Accept when the box already holds Wuwei's price says so and changes nothing.
- **The post box shows what you paid, what you make and what you risk** (SPEC D-118). Four lines replace the separate deposit, price, cut and cost lines: `Paid` (your average cost from the ledger, or the carry line's buy limit, or "no cost on record" for looted or gifted goods, with the vendor price), `Sell at` (price, quantity, the cut and what you receive), `Profit if sold` (per unit and total, with the percentage and your break-even price; red when it's a loss) and `At risk if it expires` (the deposit for the duration you picked, with the other two durations in grey). Changing the duration in Blizzard's dropdown updates it at once. When the deposit is more than 10% of the profit, it turns amber (red above 25%) and a line names the shorter duration and its deposit. Wuwei never changes the duration for you.
- **Sell queue: `]` loads the next item into the Sell tab** (SPEC D-117). Turn it on with `/wuwei keys sell on` or the Orrery toggle "`]` loads the next item into the Sell tab" (off by default until the in-game check, checklist 24, passes). At the sell house with the Sell tab open and empty, Accept (`]`) takes the next carry item from your bags and loads it into Blizzard's sell frame; Accept again sets the price; you click Post. Skip (`[`) means "not this one": the item is held for this visit and the next one loads. The queue puts the most profitable items first, marks the ones likely to HOLD and puts them last, and keeps reposts until after the sells. An item you pick by hand that isn't on the carry list no longer blocks the key: press Accept again within 5 seconds to load the queue's item. No new key bindings and no game settings are written.
- **"have N": what the bank alts already hold** (SPEC D-119). The carry list window's `Held` column is now `Have`: bags (here live, the other bank alt from its last scan), bank, mail, listed, auctions coming back from an expiry and items mailed between the alts, summed across both bank alts; hover it for the parts. A carry buy in the key banner ends `· have N (bags 2 · listed 3 ...)` and the tooltip's carry line shows `· have N`. A `*` and `as of 14h` mean a snapshot behind the count is old.
- **The buy key asks before buying what you already have** (SPEC D-119). At a carry buy where the bank alts already hold at least the line's qty, the banner turns amber (`Already have 4 ≥ qty 2: a relist, not a buy?`) and the first Accept only says so; Accept again within 5 seconds searches anyway, for the rest of that AH visit.
- **Fix: the carry list window takes qty 0** (SPEC D-119). 0 (or a blank box) is the hold state: the buy key buys none and the mail hand-off never offers the line. Such a row's name ends `(hold)`, the buy rule reads `≤ X hold → BW Y` instead of `×0`, and a footer line says what qty and Have mean.
- **A cheaper listing above your min and cost is a match, not a HOLD** (SPEC D-120). The post box used to say HOLD whenever the cheapest listing was more than 20% under the plan ask, even when it was still above your min and your cost, and Accept twice then set that same price anyway. Now one Accept matches it, and the line ends in amber `· deep cut: N% under the plan ask` so you see how far it fell. HOLD means under your min or under your break-even. A line with neither a min nor a buy limit still holds under 80% of the ask.
- **The post box decides, and says what Accept will do** (SPEC D-120). The verdict starts with `POST`, `MATCH`, `HOLD (under your min ...)`, `HOLD (under your cost ...)` or `HOLD-SET`, and a HOLD counts the units under your floor. A new line under it says what Accept does right now (`Accept sets 9g 50s`, `Accept twice sets 6g 62s 95c (your min)`, `the price is already ...`) and what Skip does. Then the expected value of listing for 2, 8 and 24 hours (`EV 2 Hours +70s (p .22) · 8 Hours ... → 24 Hours`): the chance of a sale comes from the item's sales per day at this house and the units listed cheaper than yours; without sales data a default is used and the line says so. It names the best duration and, in amber, the one you have selected; Wuwei still never changes it. A HOLD adds how long the cheaper units take to sell (`wait: 3 units under it; ~1d to clear at 3.0/day`).
- **Set pieces are never sold under cost** (SPEC D-120). An item that belongs to an item set (or a carry line marked as a set piece by the pipeline) under its break-even shows `HOLD-SET ... keep it, a tithe candidate`, and Accept writes nothing, not even on a second press. Its own floor is your cost, not the min.
- **The post box says what the item would bring elsewhere** (SPEC D-120). A grey line above `Paid`: `elsewhere: Horde ~8g 10s net · vendor 35s (per unit)` (the other house's sale price after its cut and one expired 24-hour deposit, disenchanting, the vendor). On a HOLD it reads `carry back: ...`. It is never subtracted from the profit.
- **The carry line's note shows where you act** (SPEC D-122). A note such as "relist 8h" or "hold" appears as a grey `note: ...` line under the post box's verdict and under the keys banner's step, not only in the tooltip.
- **A carry list too old to use is no longer ignored silently** (SPEC D-122). Past 36 hours the list is switched off for safety; the post box now says `carry list 1d old: ignored (re-export it, or edit a line in /wuwei list)` with the old ask for reference, and the keys banner gives the same reason.
- **Expired items queue for relisting** (SPEC D-123). With the sell queue on, items that came back from an expiry in the last 7 days, sit in your bags, have a cost on record and no carry line now follow the carry items in the queue (`RELIST <item> · relist (expired 2d ago, last at 60s): match if ≥ break-even`). Accept loads one and prices it: its last price if nothing is cheaper, the cheapest listing if that still covers your cost after the cut, otherwise HOLD (Accept twice sets your break-even).
- **Fix: the Suggested list no longer covers the post box or the keys banner** (SPEC D-116). It goes under the post box while you are posting, above the banner, or beside the panel, and moves when the post box appears or goes away.

## 0.25.0 (unreleased)
- **Tooltips list the recipes an item goes into** (SPEC D-114). Hold Shift on an item: a `Used in` block, by profession (the one with the highest skill first), each recipe as `<skill>  <name>` with the highest skill first, up to 8 per profession and `+N more`. Names only, no prices. With the pipeline's new full reagent index (`reagentOf`) it lists every recipe the item is a reagent in; with older data it falls back to the best (at most 3) priced crafts per item. Without Augur the block shows below the price block, again only on Shift.
- **Chat lines carry a local timestamp** (repo ADR 0005): every line this addon prints starts with `[HH:MM] `, your computer's local time (no stamp if the client has no clock).
- **Items a quest still needs are never offered for sale** (SPEC D-113). With the Polestar addon installed, an item that a quest in your log (or ahead in your running guide) asks for is dropped from the Accept queue's sell and post plays and from the mailbox hand-off. Its Plays row, tooltip and post box say `needed by a quest (Polestar)` instead of showing an exit. Buys are unaffected, and without Polestar nothing changes.
- **Wanted sets** (SPEC D-106). The pipeline now groups the wanted list into sets by tag: holidays (Darkmoon Faire, the winter holiday, and so on), smuggling, luxury goods, long-term investments. A holiday set turns itself on for its window from the in-game calendar and off afterwards. Sets like smuggling stay on until you turn them off, and luxury and investments stay off until you turn them on. Lines whose tag is in no set (or that have no tag) are always looked for, and so are carry buy lines. With no sets in the data, everything works as in 0.24.
- Each set is Auto, On or Off. Set it in the Orrery menu under **Wanted sets** (each entry shows the set's item count, and Auto shows what it means right now, e.g. `Auto (until 12-10)`), or with `/wuwei sets <id> auto|on|off`. `/wuwei sets` lists every set with its state, why, and item count. Only your choice per set is saved.
- A set that is off is left out of the wanted scan, the WANTED rows and the seller sweep. `/wuwei wanted` and the tooltip mark its lines `set off`. In Wanted mode, the Steals tab status line ends with the active sets.
- **Snipe materials: every tier** (SPEC D-107). The Snipes tab now shows up to 40 materials per category, in item-level order (Linen to Runecloth for cloth), instead of the 10 best sellers. A long category wraps onto extra lines, with its name on the first. The vendor list makes room. Hovering an icon shows its item level when the game already has the item loaded.

- **New: Study sweep** (SPEC D-111). A `Study` button on the Steals tab (and `/wuwei sellers study`) searches a short list the pipeline picks, three times about 20 minutes apart, to learn which auctions really sell and which are reposted. Closing the auction house pauses it; it continues when you come back.
- **Study lanes** (SPEC D-112). Each auction house now gets its own study: the pipeline can set a list, a gap and a round count per house, and a Horde (114) "snipe" study can run up to 36 rounds as little as 2 minutes apart (the old limit was 12 rounds). A study reads only the cheapest 20 price rows of a commodity, says when a round outlasts its gap, and the chat, status line and `/wuwei sellers` name a snipe study.
- **Fix: the Suggested list no longer covers your bags** (SPEC D-110). When the bags would be under it, the Accept/Reject list moves above the Wuwei panel (or beside it), and it moves again when bags open or close.
- **Fix: seller sightings understated multi-quantity item asks** (SPEC D-109). When several copies were posted as one auction, the seller sweep stored the price divided by the quantity. The game's price is already per copy. Wuwei now stores it as given, and sightings already saved are corrected once at login. Found by our trading partner's Claude: thank you.
- **Fix: gold mailed between characters was counted as postage** (SPEC D-108). The game's mail price includes the gold you attach, so a 150 g letter showed as 150 g of postage in `/wuwei ledger` and in the pipeline. Wuwei now records only the postage, and letters already logged are corrected once at login.

## 0.24.0
- **Seller sightings** (SPEC D-105). Whenever an item or commodity search shows its listings at the Horde (114) or Blackwater (117) auction house, from Wuwei or from Blizzard's own AH window, Wuwei saves one line per listing: when, which house, the item, quantity, price per unit, time left (items), and the sellers the listing names. Your own auctions are left out (yours and every character that has logged in with Wuwei). The same listing seen again within an hour isn't saved twice. Up to 30,000 lines are kept, and lines the pipeline has already imported are cleared at login. Nothing goes into the ledger.
- **Seller sweep** (SPEC D-105). A `Seller sweep` button on the Steals tab (or `/wuwei sellers sweep`) searches each item on the pipeline's market list (or your carry and wanted lists, until it ships one), one at a time, so the sightings cover your markets regularly. It shares Wuwei's search limit and always leaves room for your own searches; it waits while a steals scan runs, while an item or Sell page is open, and for a few seconds after you search. The status line shows `sweep N/M`. Closing the AH or clicking `Stop sweep` stops it; the next sweep at the same house picks up where it stopped. The browse list may need a fresh search after a sweep.
- `/wuwei sellers` shows how many sightings are stored (per house), how many different sellers they name (a count, never the names), the last sweep and what the pipeline has imported.
- Seller names that arrive a moment after the listings now fill in the saved line: Wuwei reads a listing again 1, 3 and 8 seconds later when it names fewer sellers than it has, and also fills in lines saved before a `/reload`.
- The seller sweep waits up to 4 seconds for the game to load an item's auction data before searching (without it the game never answers), sends a search again if the game drops it, and says in chat when it is waiting for the Browse list. On the first test, 102 of 144 items went unanswered; after the fix, none did.
- `/wuwei sellers debug` shows what the last searches saw (counts of names, blanks and hidden values, never the names) and why the sweep is waiting. The same counts are saved for the pipeline.

## 0.23.1
- **Fix: bank-alt stock and gold read as empty after logging out** (SPEC D-102, D-104). At logout the game already reports empty bags and 0 gold, and Wuwei's logout scan saved that over the real counts, so the pipeline saw every bank alt with empty bags and no gold. Wuwei no longer scans at logout, and the login scan now waits until the bags have loaded.

## 0.23.0
- **Wanted list** (SPEC D-103). The goods you keep an eye out for (Darkmoon Faire inputs, holiday goods, cheap raid components, smuggling options) come from the pipeline's `wanted.csv`, each with a tag, a house (or both), a buy limit (yours, or an automatic one from recent floors and sales), an optional quantity and an optional date window. When one is listed at or under its limit, the Steals tab shows a yellow WANTED row with the price, the limit and where it came from, the tag, how many you still want and how many sit under the limit, with the same ping and Search hand-off as steals. Carry lines with a buy limit are looked for too (CARRY rows). Wuwei never buys.
- **Wanted scan mode** (SPEC D-103). The Steals tab has a `Mode: All / Wanted` button (also `/wuwei steals wanted|all` and the Orrery menu). Wanted checks only your wanted list and carry buy lines, in one click; All scans the whole watchlist as before, with the wanted list always first so the search budget never cuts it.
- `/wuwei want <item> [price|auto] [qty] [tag]`, `/wuwei unwant <item>` and `/wuwei wanted` edit and list the wanted list in game. Edits are saved in Wuwei's own data and merged into the pipeline's list at the next import, like carry edits.
- **Bank alts record their gold** (SPEC D-104). The inventory snapshot now includes the gold each bank alt holds and when it was read (at login, logout and a few seconds after your gold changes). `/wuwei stock` shows it.
- **Mail is logged** (SPEC D-104). A letter a character sends is recorded once it leaves: gold attached, COD, postage, items attached, and whether it went to a bank alt (and which house), another of your characters, or someone else. Gold taken from a player's letter is recorded with who it came from, in the same terms. AH mail is left to the existing invoice records. No name is written to the ledger: each character notes its own name in Wuwei's saved data at login, and the pipeline never reads it. `/wuwei ledger` shows postage, gold moved between the bank alts and still in transit, and cash after mail; the existing cash figure is unchanged.

## 0.22.0
- **Merchant sales are recorded** (SPEC D-098). Selling to a merchant adds a `vendor` row to the ledger (item, quantity, what the merchant paid), and buying it back adds a `buyback` row, read from the merchant's buyback list. The character's trading house goes with it, so the pipeline can tell vendor exits from AH sales and smuggles. Wuwei's own P&L counts merchant money as revenue and cash; `/wuwei ledger` shows the merchant share.
- **Fix: identical stacks sold to a full buyback list are recorded** (SPEC D-099). Once the merchant's buyback list holds 12 stacks, selling another stack identical to the one it pushes out changed nothing Wuwei could see, so those sales went unrecorded (100 of 347 fish in one visit). Wuwei now also watches your money while a merchant is open and books an unexplained rise that matches the newest stack's price as that sale.
- **The Accept key (`]`) sets the sell price** (SPEC D-101). With an item in the Sell tab, press Accept and the price box gets the carry price: the plan ask, or 1c under a cheaper listing. When Wuwei says HOLD (the cheapest listing is under your floor), the first press explains and a second press within 5 s sets the plan ask anyway. The automatic price fill and its setting are gone; nothing writes the box unless you press the key.
- **Fix: a price under the carry floor no longer posts silently** (SPEC D-100). Blizzard fills the price box with the cheapest listing. When that listing is below the line's floor, Wuwei says HOLD and leaves the box alone, so the cheap price was one click from posting (a 13g item went up at 5g70). The post box now shows a red `CHECK PRICE: ... is under your carry floor ...` line, and the HOLD line names the price in the box.
- **Snipe-key buys are tagged** (SPEC D-098). A purchase made with the snipe key carries `via = "snipe"` in the ledger, so the pipeline can follow sniped goods to their exit and report profit by lane (snipe to vendor, snipe to AH, smuggle, flips).
- **Bank alts record what they hold** (SPEC D-102). On a bank alt, Wuwei counts the items in your bags (at login, logout and shortly after they change), in the bank while it's open, and in the mailbox attachments while it's open, and saves each count with the time it was taken. The pipeline compares these counts with the stock it works out from the ledger and lists the items that don't match, so items vendored early, given away or left in the mail stop skewing stock. `/wuwei stock [item]` shows the counts and how old each is. Nothing is moved; only Wuwei's saved data is written.

## 0.21.1
- **Fix: phantom sales in the ledger** (SPEC D-095). Opening the AH or its Auctions tab could read your own-auctions list before the server finished sending it, and Wuwei booked every missing auction as sold, then as a new post a second later. Since 11-29 that roughly doubled the ledger's sales. Wuwei now waits for a complete list (`HasFullOwnedAuctionResults`), settles an empty list only when you close the AH, undoes a guess if the auction shows up again, and asks for the list once per visit instead of twice. On first load a one-time repair removes the phantom pairs already in the ledger.
- **Fix: the post box fills the carry price again** (SPEC D-096). Item listings are now read under the item's own search key, so a pet item (or a frame whose key never matched) no longer leaves the verdict on "waiting for the listings".
- `/wuwei post debug` prints what the post box saw and decided: settings, the item, its carry line, the listings, the verdict and the last few steps, including any error.
- **Price check:** a typed price under 60 % of the cheapest listing, or over 3 times it, shows a red `CHECK PRICE` line in the post box.
- The key banner shows how many of a sell line's item are in your bags (`×5 in bags`), not the buy quantity.
- **Snipes only list items a merchant actually buys** (SPEC D-097). Wuwei asks the game's own item tooltip for the sell price; an item with "No sell price" (Blinding Powder) leaves the Snipes tab and gets no vendor floor, and a row Wuwei can't verify yet says `(unverified)`. `/wuwei vendors check <itemID>` shows the verdict; `/wuwei vendors nosell <itemID>` marks one by hand.

## 0.21.0
- **Freshness line** (SPEC D-088). The panel header and `/wuwei status` show one line, the age of the plan data: plain up to 2 h, amber over 2 h, red over 6 h (`data 7h old: STALE, plan keys still work`). A plan with no readable timestamp reads `data age unknown`.
- **Suggested** (SPEC D-089). On the bank alt, the pipeline's carry proposals show under the Wuwei panel at the auction house and beside the mailbox: up to 5 open, each with its reason, **Accept** and **Reject**. Accept changes the carry list at once, through the same edit path as the carry list window (add a line, change a quantity or ask, drop a line). Decisions are kept in `WuweiDB.proposalDecisions` (ids and a time, no names) and go back to the pipeline on the next `/reload`. `/wuwei suggest [on|off|accept <n>|reject <n>]`, and "Show Suggested" in the Orrery menu.
- **Repost queue** (SPEC D-090). An auction of yours that the pipeline saw undercut shows at the head of the key queue as `REPOST`, at its own house. Accept searches, then checks live: you are still above the floor, the new price (1c under the floor) keeps the line's min, and the deposit plus the cancel cost are no more than 10 % of the margin (playbook rule 11). A stale entry is dropped silently; a costly one says why. Wuwei never cancels or posts: it tells you what to cancel in Blizzard's Auctions tab and the price to post at. `/wuwei reposts [on|off]`, and "Repost queue" in the Orrery menu.
- **Sync button** (SPEC D-091). After a session that added ledger rows (or a Suggested decision), **Sync** appears; click it to `/reload` so the pipeline imports them. Never automatic. If a click ever turns out to be blocked, "Sync button reloads the UI" off (or `/wuwei sync off`) makes the button print "type /reload" instead.
- **Snipe telemetry and rate gauge** (SPEC D-092). Every snipe press and outcome (search, wait, throttled, quote, confirm, miss, timeout, bought, failed) is now logged in `WuweiDB.snipeLog` (5000 rows) with a per-burst row in `WuweiDB.snipeSessions`, on every character, with the character's book ("bank" or "main", never a name). The snipe banner has a bar of your searches in the last 60 s against the 90 limit (green, amber from 60, red from 80), with a session line. It shows only your share of Blizzard's 100/min quota. `/wuwei snipe log` prints per-item totals and the last 5 sessions (hit rate, conversion, misses per quote).
- **Fix: post deposits are recorded** (SPEC D-093). The deposit capture from 0.20.0 never fired on Forever: every post since 11-15 was inferred with no deposit, because Blizzard calls the hooked function only when a post needs confirmation. Wuwei now hooks the post itself and computes the deposit from it. A post it only sees in the owned list gets an estimated deposit (commodities; `depEst`). Older posts are not backfilled.
- **Snipes tab** (SPEC D-094). A new **Snipes** tab in the Wuwei panel lists the pipeline's vendor-profit snipe candidates for the house you're at (icon, name, vendor price, gain per unit, how often it sits under vendor, units a week, last seen) and, below, the common materials as one line of icon buttons per category. Click an item or icon and it becomes the snipe target (the vendor floor applies; the snipe key then refreshes); the current target is highlighted. The tab never searches by itself. It reads `Data/Snipes.lua`, and shows "No snipe candidates yet" without it. Works on every character.
- The new panels show on bank alts only (or with no bank alt set), like the key queue.

## 0.20.1
- `/wuwei partner` takes Forever's "Name Surname" names. It refused the space before.
- The key queue no longer offers the daily plan's strategy B buys (endgame accumulation, such as Essence of Fire); it buys only from the carry list (SPEC D-087). `/wuwei planbuys on`, or "Plan buys (strategy B)" in the Orrery menu, brings them back.

## 0.20.0
- **Mailbox hand-off key** (SPEC D-086). On the Send Mail tab, Accept fills in your partner bank alt and attaches the next carry item routed to the other house, one per press. Skip passes over an item, and you click Send. Set the partner with `/wuwei partner <Name Surname>`; it's stored per character and never exported. Hold lines (qty 0) are never offered.
- **Every post records its deposit** (SPEC D-085), read from Blizzard's sell frame as the post goes through. A deposit lost to an expiry or cancel now counts against realized P&L. The since-epoch cash in `/wuwei ledger` pays deposits out and takes sale refunds back. Posts made before this version are named as having no recorded deposit, not guessed.

## 0.19.0
- **Trading epoch** (SPEC D-084). Real trading starts at 11-29 00:00Z with 150g of capital. `/wuwei ledger` adds a "since" line: spent, sales, cost of goods, realized P&L, mail proceeds and an estimated cash balance, all for the bank alts' book only. Earlier history stays as the bootstrap, so carried-in stock keeps its cost basis. The epoch comes from the pipeline; `/wuwei ledger epoch <capital>` resets it in game.
- Mail invoices read on a bank alt are booked to the bank alts' book.

## 0.18.1
- **Several bank alts** (SPEC D-083).
  - Each character's live auctions are tracked separately. Before this, an alt opening the AH would have marked the main's listings at that house as sold or expired. Your pre-0.18.1 listings stay with the first non-bank character that opens an AH: your main.
  - Mail invoices are deduplicated per character. Identical sale mails on two characters both count.
  - Carry buys count what any bank alt already bought since the line was set, not just what's in this character's bags. A buyer who mailed her goods to the poster isn't offered the same buy again.
  - One trading book, cost basis, carry list and camp log stay shared across all bank alts.

## 0.18.0
- **Bank alt role** (SPEC D-081). Run `/wuwei role bank` on your trading character, or use the minimap menu checkbox. It's stored by character ID, never by name.
  - The bank alt does the trading: the accept/skip key queue, the carry price verdict and fill, and the trading ledger.
  - Every other character gets the taste: tooltip prices and verdicts, steal scans, the snipe key, the camp log, vendor alerts and post-box fees.
  - With no bank alt set, every character does everything, as before.
  - Ledger entries now carry a book (`bank`, `main`, or none). A main's buys and posts stay out of cost basis and P&L. Posts made before this release still count as trades when they settle.
- **Carry list window** (SPEC D-082). Open it from the minimap menu (Wuwei's Open, or "Open carry list") or with `/wuwei list`, anywhere.
  - Flip a line's route, edit buy ≤, quantity, ask and min, see how many you hold, remove lines, or add an item by dropping it on the add slot or typing its ID.
  - Edits apply at once (keys, tooltips, verdict, Appraiser's `$$$`). The next `import-ledger` writes them into the plan, once.
  - An edit also keeps the list fresh for another 36 h.

## 0.17.1
- **The key queue follows your bags** (SPEC D-080). At Blackwater, every default-route carry line used to queue as a sell whether you held it or not, so after posting you had to skip through all of them to reach the reverse buys.
  - Sells now queue only while the item is in your bags, and come first; buys follow.
  - A carry buy caps at what you still need (`qty` minus what you hold) and drops once you have it.
  - Posting or buying re-checks the queue, so the banner moves on by itself. It never moves mid-purchase or while a quote is pending.
  - The house is re-read 1.5 s after the AH opens, in case the deposit check resolved late.

## 0.17.0
- **Carry routes run both ways** (SPEC D-079). Each line of the carry list now names where you buy it and where you post it. The default is still Horde → Blackwater, so old lists work unchanged. Lines can also run Blackwater → Horde (pets, patterns and gear that Blackwater dumps cheap and Horde buys).
  - At any AH the keys queue only what belongs there: buys for lines that start at this house, posts for lines that end here. The tooltip names the other side (`≤ 89s ×1 → Horde 1g 39s`).
  - Posting at Horde uses the 5 % cut for the floor and net; Blackwater still uses 15 %. The listing verdict and price fill now work at whichever house is the line's destination, Horde included.

## 0.16.0
- **Crossroads camp log** (SPEC D-078). The Durotar Logistics camp outside the Crossroads offers an auctioneer, a mailbox or a bank each day, and its auctioneer opens Blackwater. Wuwei now records which:
  - When you open a Blackwater AH outside Booty Bay, Gadgetzan or Everlook, it logs a camp auctioneer day and says `Crossroads camp: Blackwater auctioneer today` once per day.
  - It also logs a mailbox or bank you open outside the capitals and Blackwater towns, with its position.
  - `/wuwei camp ah|mail|bank` records what you saw when passing by; `/wuwei camp` lists the last week.
  - `/wuwei camp probe` lists the map's points of interest, to test whether the camp shows up on the map from a distance.
  - The analysis pipeline exports the log as `data/camp.csv`, for the market terminal's Blackwater charts.

## 0.15.0
- **VENDOR flag** (SPEC D-077). Any auction listed below what a vendor pays for the item gets flagged. That includes items not on the steals watchlist, and anything you browse yourself. It shows as a teal VENDOR row at the top of the Steals panel, with a chat line and a ping. Gear needs at least 10s of profit; stackables need at least 10 % of the vendor price per unit. Wuwei uses only the game's true vendor prices (ItemSparse), never the sometimes-wrong `GetItemInfo` value.
- **The snipe never prices under vendor − 1c.** Units listed below the vendor price get bought even when the market looks inflated, or when you've set a lower snipe price by hand. The banner shows `(vendor)` and how many such units are listed.
- **Post fill is on by default.** It's switched on once for everyone; `/wuwei post fill off` turns it off for good.

## 0.14.1
- **The carry price fill works on every item, not just the first after a `/reload`** (SPEC D-075). Blizzard writes its default price one coin box at a time, and Wuwei was filling in the middle of that write. Blizzard's silver and gold then landed over Wuwei's price. Wuwei was also judging the newly picked item on the previous item's listings. Now the fill runs just after Blizzard's write finishes, and only on the picked item's own listings. A price you type yourself is still left alone.
- **The snipe price is realistic for vendor-heavy commodities** (SPEC D-076). The deposit is refunded when the item sells, so Wuwei now counts only the deposit you'd expect to lose, not the whole deposit. Silk Cloth's snipe price goes from 86c (under its 1s50c vendor price) to about 1s57.
- **`/wuwei snipe <item> <price>`** sets the snipe price yourself, e.g. `/wuwei snipe [Silk Cloth] 1s60`.

## 0.14.0
- **Alliance prices on tooltips** (SPEC D-072). The price block gains an `Alliance (ref)` row, last, after the next `wowf-analysis export-addon`. It is evidence only: it is never the haul target, the best net or a stack value, because we don't trade there.
- **Carry list** (SPEC D-073). The smuggle plan now ships as `Data/Carry.lua` (`wowf-analysis export-carry`):
  - `]` / `[` walk the carry items first. At Horde a commodity buys under the limit as before. A recipe or other item opens Blizzard's list for it, and you click Buyout on a listing at or under the limit. Accept on any non-commodity play now does that, where before it only printed a message.
  - Item tooltips show `CARRY ≤ buy ×qty → BW ask`.
  - At Blackwater the post box re-judges the plan's ask against the live listings: **post at the ask**, **undercut** to 1c under a cheaper listing that appeared since the plan (never below the floor: 80 % of the ask, or break-even on what you paid), or **HOLD**.
  - `/wuwei post fill on` (off by default) writes that price into Blizzard's price box. Test it with one cheap post first (checklist 70).
  - `/wuwei carry [on|off]` lists the carry items or turns the list off. Both switches are also in the Orrery menu.
- **Snipe key** (SPEC D-074). `/wuwei snipe <item>`, then mash the new Snipe binding (`\` with `/wuwei keys default`):
  - It refreshes the item's listings.
  - When units sit 20 %+ under the wall price (and a relist at the wall would still clear 15 % after the cut and deposit), it quotes exactly those units, then confirms if the price held or cancels if someone was faster.
  - One action per press, capped at 20g a quote. It refuses when the wall is over 1.2× the week's sales.
  - `/wuwei snipe log` shows how often it found and caught cheap units.

## 0.13.0
- **Augur tooltip rows** (SPEC D-071, repo ADR 0004). With Augur installed, Wuwei hands its item rows to Augur instead of drawing them: the plan or steals line first, then the short price rows, and the full two-house block when you hold Shift. Without Augur the tooltip is unchanged.

## 0.12.0
- **Orrery menu** (SPEC D-070). With Orrery installed, Wuwei's settings appear in its minimap menu: Enabled, Post helper, Shuttle plays, Price block on tooltips, House, the steals switches (watchlist, alert sound, depth checks) with Scan steals, Check open rows and Stop the scan, Vendor flip alerts, and report actions (status, ledger summary, key bindings, vendor memory, Bind the default keys). Every row runs the same code as its `/wuwei` command, with the same chat lines. Nothing changes without Orrery.

## 0.11.1
- **No depth checks while an item page is open** (SPEC D-069). Fixes a likely cause of Blizzard's `Blizzard_AuctionHouseUtil.lua:53: attempt to index local 'rowData'` error when hovering an item's listings. Blizzard's item pages reload their list on every item search, including the ones a steal scan sends for other items. Now:
  - A scan or Check sends its depth checks only while Blizzard's browse list is showing. If you are on an item page, the Sell tab or the Auctions tab, the depth checks pause, the CHECK rows stay, and the summary says `depth checks paused`. Go back to the browse list and click Check for the rest.
  - Check clicked from an item page refuses and tells you why.
  - If the error ever appears on an auction house visit with no scan or check, report it: the cause is then something else.

## 0.11.0
- **Transfer-aware prices** (SPEC D-068). Some auction house "sales" are gold being moved, often between factions through Blackwater: a cheap item listed at a huge price and bought by the seller's partner. They are not prices you can sell at. From the next `wowf-analysis export-addon`:
  - A sale at 5× or more the usual sale price at the dearer of the other two houses, and at least 10g above it, no longer counts toward an item's `sells`, its steal fair value, its best exit or its vendor-flip value. In the week to 11-23 this changed the value of 24 Blackwater items by more than 20%. Examples: Schematic: Flash Bomb 17g → 1g, Formula: Enchant Gloves - Riding Skill 100g → 15g.
  - Fair values taken from asking prices (rare recipes) are capped at 2.5× what the other houses ask.
  - The tooltip's detail line says how many sales were left out (`2 transfers left out`, orange).
  - A floor priced 5× or more over the other house's sales, and at least 10g over them, is marked after the price (`floor 100g 25x Horde sales`, orange). Treat it as a transfer or a hopeful ask, not a price to match: Blackwater listings like that sold 7% of the time last week, against 35% for listings at market price.

## 0.10.0
- **Check button** (SPEC D-067). In the Steals tab, **Check N** next to Scan steals runs the depth check on the N CHECK rows still open, without scanning again. When the search limit stops a scan's or a check's depth checks halfway, click Check a minute later to finish them. Also `/wuwei steals check`. It works even with automatic checks off, and a half-finished scan still continues where it stopped on your next Scan click.

## 0.9.1
- Fixed: after a steal scan with depth checks, the auction house list could stay on "Searching" with nothing happening (SPEC D-066). The scan now waits a moment for the last results before its depth checks, and ends by repeating its last list search once, so Blizzard's list fills as it did before.

## 0.9.0
- **Steal scans check their own CHECK rows** (SPEC D-065). After the scan, Wuwei runs the depth check (the Search you used to click) on every CHECK row itself, best discount first. Falling floors vanish quietly; a real steal turns into a STEAL row with its chat line and a ping. The scan summary says how many of each. It uses at most 15 extra searches per scan and stops for your own Search click as before. Items that stack (commodities) are left for you to Search. Turn it off with `/wuwei steals depth off`.

## 0.8.0
- **Vendor flips** (SPEC D-061). When you talk to a vendor, Wuwei checks everything it sells against auction house prices at both houses, after the AH cut and the deposit of one expired listing. If something is worth buying to resell (at least 10s profit per purchase and 20% of its price), chat says so once per visit, and a small Wuwei list opens beside the vendor window with the price, the house to sell at, the profit, a confidence and how old the price data is. Wuwei never buys anything; you click.
  - **Today's auction house counts.** If the AH already has a pile listed cheaper than the usual sale price, the value is the current lowest price; if it's at or under the vendor's price, there's no flip.
  - **Real sales first.** A value from sales always beats one guessed from asking prices. Flips that rest only on asking prices have low confidence: they appear in the list, and chat just says how many there are. A limited-stock item still in stock (usually a rare recipe) always gets its own chat line, with its confidence shown.
  - Items you can't buy yet (reputation, level) are listed last as `CAN'T BUY`, without an alert. Items new to your game cache appear a moment later, once their vendor price has loaded.
- **Limited-stock items are remembered.** Worthwhile items a vendor sells in limited stock (including sold-out ones) are saved with the vendor's name, zone, price and the stock you last saw. `/wuwei vendors` lists them; the item's tooltip says where to find it (`Vendor stock: ...`), even with `/wuwei prices off`. When you visit again and an item is no longer worth it, Wuwei forgets it. `/wuwei vendors clear` forgets them all, `/wuwei vendor off` turns the vendor check off.
- **Shop tab: Athanor's shopping list at the AH** (SPEC D-062). If you use Athanor, the panel's new **Shop** tab lists what its levelling route needs from this auction house: quantities, the cost at today's lowest price, and items to buy for disenchanting (`DE → Strange Dust`). Search works like everywhere else (it stops a steals scan first). The status line says how many items to buy here, how old the list is and what is left for the other house or vendors. The list shows only on the character it was planned for; on an alt the tab says whose list it is.
- **Best exit on item tooltips** (SPEC D-063). A new `Best` line compares selling at each house (after the cut and a deposit at that house's rate), disenchanting and vendoring, best first in green: `Best: sell at Blackwater ~… · DE ~… · vendor …`. Gear that can't be disenchanted says so instead of showing a DE value, and the DE value is marked `(no Enchanting)` if you lack the profession. If a house's deposit would eat the sale, it says that too.
- **When to post** (SPEC D-064). The Markets tab now shows each sector's busiest 3-hour sales window in your local time (`post HH-HH (Nd)`: N = days of sales behind it, plus `noisy` when the pattern isn't stable yet), and an open sector shows the peak, the quiet hours and how the current hour compares. The post box adds a grey `When to post` line for the item you're selling. Server maintenance and data gaps don't count as quiet hours.

## 0.7.1
- **Twice as many items watched** (SPEC D-060). The steals list now holds every item that passes the rules (roughly twice the old 300). Two of your recent blue flips were near the bottom of the old list; similar items had been cut off. A scan still takes one click (about 32 queries), best items first, and Search still stops it instantly.
- **Fewer good steals rejected as "crashing".** A lone cheap listing no longer counts as a crashing market; it takes most listing-hours cheap from at least 3 different auctions. A recipe you just bought cheap at Blackwater would have been rejected before.
- **Rare recipes and blues with almost no sales** get a fair value from half their typical asking price. Such steals say `(asking)` on the row and `fair from asking prices` in chat, and their confidence is lower.

## 0.7.0
- **Search grabs a steal at once** (SPEC D-057). Clicking any Wuwei Search now stops a running steals scan *before* the search goes out. The scan's next query used to knock your search out of the game's queue, leaving the buy frame hanging. If the game drops a search anyway, Wuwei resends it as soon as the auction house is ready (twice at most). Clicking a row in Blizzard's own list stops the scan too, and the Scan button turns into **Stop scan** while it runs.
- **Best items first:** the scan queries the steals list in order of how often each item has really been mispriced, so the first second of a scan covers the likeliest steals.
- **Wuwei knows when the Crossroads camp auctioneer is Blackwater** (SPEC D-057). It reads the AH's own deposit quote, which is 5× higher at Blackwater. The right steals list, fees and ledger house now apply there, and at Booty Bay as before.
- **Panel tabs: Steals, Markets, Plays** (SPEC D-058). *Steals* shows only steals. *Markets* is a stock list per sector (raid inputs, herbs, ore, leather, cloth, enchanting, elemental, cooking, potions, food): 24 h and 7 d change, how many items rose or fell, and the biggest gainers and losers. Open a sector for its movers; Search any of them. *Plays* holds the old plan rows. The panel is wider (600 px, 20 rows).
- **Steal confidence** (SPEC D-059). Each steal shows `conf N%`, from the gap to the next listing (after you Search it), how many sales back its fair value, and how fast it resells. The confirm line now says what the next listing costs, e.g. `next 77s (3.9x)`.
- `/wuwei steals stop` cancels a scan.

## 0.6.2
- **Mail left in the mailbox is no longer logged again at your next login** (SPEC D-055). 0.6.1 could mistake a half-loaded mailbox for an empty one and forget mails you'd already seen. Now a mail only counts as taken if Wuwei saw it and then saw it go during the same mailbox visit.
- **One-time cleanup:** the 4 extra "expired" copies of your Assault Band and Searing plans returns are removed at the first login.
- **Partly sold auctions no longer turn into cancels** (SPEC D-056). The game reports a cancel when part of an auction sells, so an auction that later sold out while you were away was booked as cancelled. Now that's a guess, and your sale mails settle it, even when the buyers took it in pieces (3 + 7 crates). Your 10 Apprentice Ore crates will show as sold.

## 0.6.1
- **No more double-counted mail** (SPEC D-053). A mail left in your mailbox and read again later could be recorded a second time, because the game's "days left" clock had moved between visits. Wuwei now remembers which mails it has seen in the inbox and pairs them in order on the next visit, however far the clock moved. A mail you took is never confused with a new one of the same item.
- **Your mail corrects the ledger's guesses** (SPEC D-054). When an auction disappears while you're away, Wuwei had to guess sold or expired from the time. If the sale or return mail matches it (house, item, quantity, price), the mail's answer now wins, whichever you see first: the AH or the mailbox.

## 0.6.0
- **Uses block on item tooltips** (SPEC D-052). Under the price block, every item now shows:
  - its **vendor price** per unit and for the stack;
  - its **best use**: vendor it, keep it for the AH here, disenchant it, or craft it into something you can make;
  - the gain per unit over just keeping or vendoring it.

  Craft rows list the main recipes that use the item. Each reads like `Leatherworking 30 · Handstitched Leather Belt   vendor −22c · DE +23s`, meaning crafting the belt and vendoring it loses money, while disenchanting it gains.
- **Values flow through the economy.** A recipe's output is valued at *its* best use, so a chain like ore → bar → shot or leather → cheap green → disenchant shows up on the raw material. The next step is named, e.g. `craft Crafted Heavy Shot`.
- **Recipes only count when the item matters.** A recipe only counts when this item is at least a third of its input cost: two leather in a 670g sword don't make the leather worth 300g.
- **Best use only counts crafts you can make**: a known recipe, or a trainer recipe within your skill. A bigger win behind a pattern or more skill shows as a grey `Upside` line.
- Data comes from Blizzard's own Forever game tables (2,300 recipes and true vendor prices) plus your AH archive. Run `wowf-analysis export-addon`; the result stays private in `Data/Uses.lua`. `/wuwei prices short` keeps only the vendor and best-use rows.

## 0.5.0
- **Steals work at Blackwater too** (SPEC D-050). The watchlist is now one list per house. At the Booty Bay AH the scan uses Blackwater's list and thresholds instead of refusing ("The steals list is for house 114"). At a house with no list you get "No steals list for house N." Plans from older exports still work: their one list is used as before.
- **Resale hints.** When the plan says an item sells better at the other house, the chat alert, the panel row and the tooltip add `resell @Horde` (or `@Blackwater`). The gain shown is the expected take-home at the resale house (after the AH cut and expected deposit losses) minus the price, when the plan has it.
- **Falling-floor guard** (SPEC D-051). Five listings at their steal price is a floor dropping, not a steal. If more than the plan's limit (2) are listed, the alert is a quiet `CHECK` row and one chat line (`(5 listed): may be a falling floor; Search to check depth`), with no sound. A lone listing now says `only listing`, since one of something is the likeliest to be a real mispricing.
- **Depth check on your own Search.** When you click Search on a watched item (or search it yourself), Wuwei counts the listings within 10% of the cheapest. Too many: `falling floor, not a steal` and the row goes. Few: `STEAL confirmed, N near X`. It only reads what you already loaded, so it costs no searches, and it says `(partial results)` when the game has not loaded every listing. A seller posting several copies cheaply can look like a falling floor, so treat the verdict as a hint and look at the listings.

## 0.4.1
- **Fix: each auction mail was recorded twice** (SPEC D-049). Taking the gold or the items from a mail, or the game loading the item a moment late, changed what Wuwei read from it, so the same mail was saved again. Seen on the first real mailbox visit: 8 entries for 4 mails, so the harness sale counted twice. A mail is now recognised by its subject, and later reads only fill in details that were missing.
- **Fix: wrong quantity on returned stacks.** The quantity came from the first attached stack, so 10 crates returned in two stacks of 5 read as 5. It now comes from the subject (`Auction expired: Waylaid Crate: Apprentice Ore (10)`), so every mail entry has an exact quantity.
- Money received is still exact when the gold is already taken (sale price + deposit refund - AH cut).
- Ledgers written by 0.4.0 are repaired once on login: duplicates merged, quantities corrected, entries marked `repaired`.

## 0.4.0
- **Fix: ledger misread a partly sold commodity auction** (SPEC D-047). Seen on 77 Deviate Scales with 21 bought: the ledger recorded a cancel you never made, booked the 21 at the whole sale's total (1g 21s each instead of 5s 78c) and recorded the remaining 56 as a second post. Now:
  - a partial sale is one `sold` entry at your listing price;
  - a cancel counts only once the auction is really gone (the game also fires its cancel event when part of an auction sells);
  - the game's own expiry event is used when it fires;
  - a visit's first, possibly empty, auction list no longer drops records.
  - Existing ledgers are repaired once on login (entries marked `repaired`).
- **Mail invoices** (SPEC D-048). Opening a mailbox records each "Auction successful" mail with the exact sale price, deposit refund, AH cut and money received, plus expired and canceled returns. Mail is never opened, taken or deleted for you. `/wuwei ledger` prints an exact `mail` line next to the estimate. `/run WuweiDB.mail = false` turns it off.

## 0.3.0
- **Two-house prices on every item tooltip** (SPEC D-042 to D-046). Below Blizzard's sell price, every item you hover shows Horde and Blackwater, with the house you stand at on top:
  - a headline line per house: what it sells for (median of recent inferred sales), the cheapest listing now, and units sold per day;
  - a detail line: median listing, units listed and near the floor, 7-day price change, and the number of sales behind the price;
  - when they apply: a haul line (profit per unit buying here and selling at the other house, after its cut), vendor flags (floor below vendor price; vendor beats the AH), stack totals, and the data age.
- `/wuwei prices full|short|off` (default full; no argument cycles). Short keeps one line per house plus the haul and vendor flags.
- Needs `Data/Prices.lua`, which `wowf-analysis export-addon` now writes next to `Plan.lua` (private, gitignored). Without it the block stays off.
- **Fix: fake steals at 0c.** The item-key search returns a row for every watched item, including items with nothing listed (quantity 0, price 0). Those were announced as `STEAL ... listed at 0c (0%)` and Search came up empty. They're now ignored, and such a row clears an old find (SPEC D-041).
- **Fix: scan stopping partway (about 15 of 22 steps, "partial").** Item-key replies were being paged twice each, spending the 40-query budget. They're complete in one reply now, so a full scan takes about 22 queries and finishes in one click.

## 0.2.0
- **Steals watchlist** (SPEC D-033 to D-040). The pipeline's plan may now carry `steals`: niche, often-mispriced non-commodity items (recipes, pets, mounts, rare/epic BoEs) with a fair value and an alert price.
- **Scan steals** button in the AH panel and `/wuwei steals scan`: one click reads the current minimum listing of every watched item (`C_AuctionHouse.SearchForItemKeys`, falling back to category and name browse if that never answers). At most 40 queries per click, sharing Wuwei's search throttle and leaving room for your own searches. It never starts by itself, and it stops if you search yourself.
- A listing at or below the alert price gives a chat line (item link, price, fair value, % of fair), an optional sound and a `STEAL` row at the top of the panel. Its Search button opens Blizzard's buy frame on that item; you buy with Blizzard's Buyout button. Wuwei never buys or bids on its own.
- Browse results you load yourself are checked against the watchlist too, at no extra queries.
- Tooltip line for watched items: `Wuwei: STEAL ≤ 22g 50s · fair 45g (n 6) · 42m`. If the item also has a plan line, the plan line is shown instead.
- Settings: `/wuwei steals on|off`, `/wuwei steals sound [on|off]`, `/wuwei steals` for status (`WuweiDB.steals`, `WuweiDB.stealsSound`, both default on). A plan without `steals` turns the feature off without messages.

## 0.1.0
- Unreleased baseline: plan tooltip line, AH side panel with Search hand-off, house detection, post helper, trade ledger, keyboard sign-off flow (Accept/Skip bindings), shuttle toggle.
