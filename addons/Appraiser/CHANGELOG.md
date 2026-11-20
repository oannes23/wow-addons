# Changelog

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
