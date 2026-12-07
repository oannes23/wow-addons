# Changelog

## 0.2.0
- **Chat lines carry a local timestamp** (repo ADR 0005): every line this addon prints starts with `[HH:MM] `, your computer's local time (no stamp if the client has no clock).
- The legend's icons show what you can do right now: dark when out of range, with no valid target, or unusable;
  blue when you lack mana, rage or energy; charges, reagent uses and item counts in the top-right corner; and the
  cooldown swipe. Safe in combat: Helm passes the secret timings and counts to the game's widgets without reading
  them.
- R2 stopped working as a layer after looting or talking to an NPC, until `/reload`. Helm now re-applies its trigger
  settings the moment the gamepad cursor closes, and again if a held trigger doesn't bring up its layer.
- `/helm cursorclick cross` (or "Pad cursor click" in the Orrery menu): the gamepad cursor clicks with Cross instead of
  R2 while Helm is on, so the cursor never touches the R2 layer.
- The pad's layout is now per character. A pad button can hold its own spell, item or macro, as well as point at a bar
  slot. Your first login with this version copies your earlier changes.
- `/helm snapshot` (or "Snapshot bars into Helm"): copies what each pad button presses on your bars into Helm, so you
  can rearrange your bars and the pad keeps its layout. Main-bar buttons copied this way stop following stance or form
  bars.
- `/helm probe`: shows what the game really has for the pad's modifier keys and cursor clicks, and what L2/R2 + A
  press. Helm now checks that each of its temporary pad settings stuck, and says so once if a trigger layer's setting
  was refused.
- Edit mode: `/helm edit` (or "Edit buttons" in the Orrery menu). It never changes your action bars.
  - Drag a spell, item, macro or mount from your spellbook, bags or macro window onto a button on the legend: that
    pad button casts it. Drag a button's icon off to move it to another button or clear it.
  - Right-click a button (or L1/R1) to choose what it does: any bar slot, or Jump, Interact, Cancel, Stop casting,
    targeting, bags, map; also Nothing or Default.
  - Tabs above the legend pick the layer you're editing (Base, L2, R2, L2+R2, L1), so you don't have to hold a trigger.
  - Done (or `/helm edit` again) to finish. Combat closes it, since bars can't change in combat.
- Legend redesign after an in-game screenshot at a large UI scale. The hint lines overlapped the buttons, and every bar
  icon also had its "Bar 1 #4" label printed on top of it.
  - Bigger slots (40 instead of 30) with more space between them.
  - Blizzard's own controller glyphs (letters for Xbox, shapes for PlayStation) on the face buttons, triggers and
    shoulders. A label appears only for actions without an icon (Jump, Party 1).
  - No text under the buttons. The triggers and shoulders sit beside them: L2 and L1 on the left, R2 and R1 on the
    right, with "Friend" by L1 and "Enemy" by R1.
  - Buttons light up while you hold them down.
  - No dark backdrop unless the legend is unlocked for dragging.
- New default face buttons, following Blizzard's gamepad conventions: A/Cross jumps, B/Circle cancels (the same as
  Escape: popups, spell targeting, open windows, then your target; the game menu only when there is nothing to cancel),
  X/Square interacts (loot, talk, gather). Main bar #1-#5 are on Y/Triangle and the d-pad, #6 on R3 and #7 on LT+RT+R3.
  - Legend size: 100% to 200% (default 125%) with `/helm size 150` or in the Orrery menu. Changing the size keeps the
    legend where you put it.

## 0.1.0
- Settings in the Orrery minimap menu when Orrery is installed (SPEC D-006); `/helm` works as before.
- First version (SPEC D-001 to D-005). Play with a controller on the normal interface, with the gamepad UI turned off:
  - Your existing action bars on the pad. With no trigger held, A jumps and the other face buttons and the d-pad press main-bar buttons 1-7. Hold LT for the bottom-left bar, RT for the bottom-right bar, LT+RT for the right bar. Hold LB for self and party targeting on the d-pad. Your bars and your own key bindings are not changed: Helm uses temporary overrides, and `/helm off` removes them.
  - Shoulder targeting: tap RB for the nearest enemy (tap again for the next one), tap LB for the nearest friend.
  - The gamepad UI's soft targeting and camera follow, as temporary settings (`/helm targeting off`, `/helm camera off`).
  - A small legend that shows what each face button and d-pad direction does on the layer you're holding, with your bar icons. It appears when you use the pad. `/helm unlock` to move it, `/helm names ps` for PlayStation names.
  - Any key can be remapped: `/helm set CTRL-PAD1 MULTIACTIONBAR4BUTTON1`, `/helm set PAD1 none`, `/helm list`, `/helm reset`.
  - Helm switches itself off while the gamepad UI is on.
