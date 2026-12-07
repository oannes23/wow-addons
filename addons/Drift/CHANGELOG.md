# Drift changelog

## 0.1.1
- **Chat lines carry a local timestamp** (repo ADR 0005): every line this addon prints starts with `[HH:MM] `, your computer's local time (no stamp if the client has no clock).
- **Fix: "action blocked" at the auction house.** With the bags moved, Drift could sometimes make the game refuse a post, a purchase or using an item from your bags, until you disabled Drift. Drift no longer touches the game's internal bag list; it only looks at the bag windows.

## 0.1.0
- First version: `/drift unlock` puts a teal drag strip on every open Blizzard window (character, spellbook, auction
  house, mail, merchant, bank, quest, ...) and under the bags. Drag a strip to move the window, and right-click it to
  reset that window. Positions are saved and re-applied every time Blizzard opens the window.
- `/drift lock`, `/drift reset`, `/drift list`; also in the Orrery menu.
- Protected windows opened in combat move into place when combat ends (no blocked-action errors).
