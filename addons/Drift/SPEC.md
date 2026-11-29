# Drift: spec

## Problem
Blizzard places the character sheet, auction house, mail, merchant, bank, quest windows and the bags in fixed slots
(left, center, right; bags in a column at the bottom right). The owner wants to unlock them, drag them anywhere, and
have them open there next time.

## Scope
- In:
  - Every window Blizzard's panel manager knows (`UIPanelWindows`, including load-on-demand ones such as
    `AuctionHouseFrame` once loaded), minus a short exclusion list.
  - The bag column, moved as one block by its anchor bag (or the combined bag).
  - Positions saved per account. Locked by default; unlocked, each open window gets a drag strip.
- Out:
  - Resizing or rescaling windows.
  - Moving action bars, unit frames or other HUD pieces (Edit Mode does that).
  - Removing frames from the panel manager. Writing `UIPanelWindows` would taint the panel system.

## Secret-value viability (required; see reference/secret-values.md)
Nothing Drift reads is combat, unit or aura data.

| Data needed | API | Secrecy flags | Display-only OK? | Mitigation |
|---|---|---|---|---|
| Which windows exist | `UIPanelWindows` (read only), `_G[name]` | n/a (Lua table) | n/a | pcall per frame |
| Window position and scale | `Region:GetLeft/GetTop/GetRight/GetBottom`, `GetEffectiveScale` | none | n/a | n/a |
| When Blizzard has placed a window | `hooksecurefunc("ShowUIPanel" / "HideUIPanel" / "UpdateContainerFrameAnchors")` + `HookScript("OnShow")` | in the client's global list (`tools/wowapi.py exists`) | n/a | post-hooks only |
| Bags shown | `ContainerFrameSettingsManager:GetBagsShown()` (Mainline/ContainerFrame.lua:2615 [SRC]) | Lua | n/a | feature-detect |
| Cursor | `GetCursorPosition` | none | n/a | n/a |

## Forever-specific considerations
- Positioning runs in `FramePositionDelegate`, a **forbidden local frame** (`UIParentPanelManager.lua:152-153` [SRC]),
  so its methods can't be hooked. The global `ShowUIPanel`/`HideUIPanel` set an attribute on it, and it lays the panels
  out synchronously inside `OnAttributeChanged`. The delegate shows the frame first and then
  `securecall`s the **global** `UpdateUIPanelPositions` (`SetUIPanel` [SRC]), which re-enters it through attributes. So an
  `OnShow` hook runs *before* Blizzard's layout and is overwritten, and a post-hook on the global `UpdateUIPanelPositions`
  runs after every layout pass [SRC flow; TODO-INGAME item 2].
- Bags: `UpdateContainerFrameAnchors` (Mainline/ContainerFrame.lua:1380 [SRC]) anchors the first shown bag
  BOTTOMRIGHT to its parent and chains the rest to it. Moving the first bag moves the column. The Camelot
  `ContainerFrame.lua` override only touches the portrait and empty-slot icons [SRC].
- Combat: panels can be shown in combat by Blizzard's own secure code. A protected frame (`IsProtected()`) can't be
  moved by an addon then, so Drift queues it and moves it after combat. Until then it opens in Blizzard's place.

## UX
- `/drift unlock`: each open supported window gets a thin teal strip above it: "Drag: move · Right-click: reset".
  Windows opened later get one too. The bags get one under the column.
- `/drift lock` hides the strips; positions still apply.
- `/drift reset` restores all windows; right-clicking a strip resets one.
- `/drift list` prints the windows that have saved positions.
- The same commands appear in the Orrery menu (repo ADR 0003).

## Data model (SavedVariables)
`DriftDB = { version = 1, locked = true, pos = { [frameName] = { x, y } }, bags = { x, y } | nil }`.
- `pos`: the window's TOPLEFT in screen pixels (`GetLeft() * GetEffectiveScale()`), so a window that Blizzard rescales
  to fit (`checkFit`) stays at the same place on screen.
- `bags`: the anchor bag's BOTTOMRIGHT, in screen pixels.

## Open questions / in-game verification
- [ ] 1. `/drift unlock`, open the character sheet, drag it, `/reload`, open it again: it is where you left it.
- [ ] 2. Open the character sheet and then the spellbook (two panels): both stay at their saved places, and closing one doesn't snap the other back.
- [ ] 3. Bags: drag the strip under the bags, then close and reopen them and add a bag. The column keeps its new place.
- [ ] 4. Auction house (load-on-demand): moves and remembers like the others.
- [ ] 5. In combat, open a moved window: no "action blocked" error. If it is protected it opens in Blizzard's place and moves when combat ends.

## Decisions
- D-001 (2026-11-24): **Post-hooks, not panel-manager surgery.** Drift never writes `UIPanelWindows` or any
  `UIPanelLayout-*` attribute. After Blizzard places a window (post-hooks on the global `UpdateUIPanelPositions`, the
  delegate's own layout entry point, plus `ShowUIPanel`/`HideUIPanel`; each target's `OnShow` also re-applies, which only
  matters for a window shown outside the panel manager, since for managed ones it fires before layout) Drift re-applies the saved TOPLEFT to every visible window that has one. Bags: an
  `UpdateContainerFrameAnchors` post-hook re-points the first shown bag.
- D-002 (2026-11-24): **Drag strips instead of scripts on Blizzard frames.** Drift doesn't `SetScript`,
  `RegisterForDrag` or `SetMovable` on Blizzard windows. Its own strip, parented to UIParent and anchored above the
  window, moves the window with `ClearAllPoints`/`SetPoint` while dragging. That keeps clicks on the window itself
  unchanged and avoids protected-frame methods. The strip shows only when unlocked and the window is shown.
- D-003 (2026-11-24): **Combat:** applying a position to a protected frame in combat is skipped and queued until
  `PLAYER_REGEN_ENABLED`. Dragging a protected window in combat is refused with a message.
- D-004 (2026-11-24): **Excluded windows:** CinematicFrame, BarberShopFrame, PlayerChoiceFrame, EditModeManagerFrame,
  SubscriptionInterstitialFrame, PerksProgramFrame, GameMenuFrame, PVPMatchScoreboard, PVPMatchResults. These are
  full-screen, or modal with their own placement.
