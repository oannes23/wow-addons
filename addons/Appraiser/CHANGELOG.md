# Changelog

## 0.5.0
- **Chat lines carry a local timestamp** (repo ADR 0005): every line this addon prints starts with `[HH:MM] `, your computer's local time (no stamp if the client has no clock).
- **Items a quest still needs are kept** (SPEC D-013). With the Polestar addon installed, an item that a quest in your log (or one ahead in your running guide) asks for shows `K` and `keep: a quest needs it (Polestar)` in the Bags window, even when it would sell well. It beats the AH, disenchant and vendor tags and `/appraiser triage`. It updates as you take and hand in quests. Without Polestar nothing changes.

## 0.4.1
- The `$$$` tag and glow follow edits made in Wuwei's carry list window (Wuwei D-082): added items glow at once, removed ones stop.

## 0.4.0
- **Carry-plan items stand out in your bags** (SPEC D-012). Anything on the current smuggle plan shows a gold `$$$` where the AH/BW/DE/V/K tag was, plus a soft gold glow on the slot. The Bags window adds `plan: post at BW <ask>` to the row. The list comes from the same export as Wuwei's carry list, and it's ignored once it's more than 36 h old. `/appraiser tags off` hides both the tag and the glow.

## 0.3.0 (2026-11-24)
- **Orrery menu:** with the Orrery addon installed, Appraiser's settings are on its minimap menu: bag tags and the reward chat line as toggles, the three window tabs, and a new-session button. Each one does exactly what the matching `/appraiser` command does, chat line included. Without Orrery nothing changes.

## 0.2.0 (2026-11-20)
- **How close is the AH?** A tag with a `*` (`V*`, `DE*`, `K*`) means the auction house would beat that choice if a bit more of your listings sold. The Bags row says where and how much, e.g. "AH at Blackwater if 40%+ sell (now 37%)". Shown only when it would take 60 % or less.
- AH values now use each auction house's own sell-through, worked out from your own sold and expired auction mail, instead of one fixed guess for both. Cheap patterns and trade goods that sell for more than the vendor pays are no longer sent to the vendor just because of that guess.

## 0.1.0 (2026-11-20)
First release.
- **Quest rewards:** when a quest lets you choose, each choice shows what it's worth and where (AH and which house, disenchant, or vendor). The most valuable one is marked **BEST**; one that beats the item level you wear in that slot is marked **UP**. Appraiser never picks for you. One chat line sums it up (`/appraiser quest off` to silence it). While some rewards are still loading you see their values first, and BEST once all of them are in. The labels go away as soon as you leave the reward page.
- **Bag tags:** every item in your bags gets a small tag: **AH** (Horde) or **BW** (Blackwater) to sell at the auction house, **DE** to disenchant (enchanters only), **V** for the vendor, **K** to keep (quest items, upgrades, consumables you can use, things nobody buys). A single cheap item isn't tagged AH when the listing fee would likely cost more than the sale brings. A stack where some items are soulbound is tagged slot by slot. `/appraiser tags off` hides them. Nothing is ever sold for you.
- **Appraiser window** (`/appraiser` or the addon compartment):
  - **Bags:** every item with its verdict and about how much it brings. A stack the AH can't absorb at once says so. Non-enchanters see what disenchanting would give.
  - **Worth:** money, bags, bank, mail and your auctions (per auction house, dropped once they expire) for each of your characters, with how long ago each was seen. The total at the bottom values all your characters together, so a big pile of one item spread over alts isn't counted as if each could sell it all.
  - **Session:** what you earned this session (money plus the value of what you picked up), gold per hour, and the split by zone.
- `/appraiser keep [item]` always keeps an item; `/appraiser triage [item]` sorts it even if it would be kept (say, spare potions). `/appraiser forget <character>` removes a character you no longer play.
- Prices come from your own auction archive (`wowf-analysis export-addon`) and the window says how old they are. AH values already allow for the cut, for listings that expire unsold, and for how many a single seller can expect to move.
