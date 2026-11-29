# Orrery: spec

## Problem
Every addon we build is driven by slash commands (`/helm legend never`, `/wuwei ...`), and the owner has to remember
them. The owner wants a small button on the minimap rim that opens one menu listing all our addons, where each
addon's settings can be changed with clicks.

## Scope
- In:
  - A round button on the minimap rim, dragged around the rim; its angle is saved.
  - Clicking it opens Blizzard's own menu (`MenuUtil.CreateContextMenu`). The menu has one submenu per addon:
    checkboxes, radio lists, action buttons, and "Open" (the addon's own window or compartment function).
  - The same menu from the addon compartment and `/orrery`.
  - The options contract all our addons register through: repo ADR 0003.
- Out:
  - Drawing any addon's own panel.
  - Free-text or numeric entry (those stay on the slash commands).
  - Blizzard's Settings panel pages (D-003).
  - Profiles, and copying settings between characters.

## Secret-value viability (required; see reference/secret-values.md)
Nothing Orrery reads is combat, unit or aura data.

| Data needed | API | Secrecy flags (tools/wowapi.py) | Display-only OK? | Mitigation |
|---|---|---|---|---|
| Installed addons, title, author, version, icon, compartment function | `C_AddOns.GetNumAddOns`, `GetAddOnInfo`, `GetAddOnMetadata`, `IsAddOnLoaded` | `GetAddOnMetadata`, `IsAddOnLoaded`: SecretArguments=AllowedWhenUntainted (arguments only; returns aren't secret) | n/a | pcall each call; a missing field means the addon is listed without it |
| Cursor and minimap position for dragging | `GetCursorPosition`, `Minimap:GetCenter/GetEffectiveScale` | none | n/a | n/a |
| Menu | `MenuUtil.CreateContextMenu`, `rootDescription:CreateButton/CreateCheckbox/CreateRadio/CreateTitle/CreateDivider`, `SetTooltip`, `MenuResponse` (Blizzard_Menu, no Camelot change except the gamepad focus mixin) [SRC] | Lua-defined | n/a | n/a |

## Forever-specific considerations (reference/forever-vs-mainline.md)
- The minimap is round in both Camelot modes (`ui-hud-minimap-frame-generic-mask`, `Blizzard_Minimap/Camelot/Minimap.lua`
  [SRC]), so the button sits on a circle of radius `Minimap:GetWidth()/2 + 10`.
- The textures are ones current Blizzard XML still uses: `Interface\Minimap\MiniMap-TrackingBorder`,
  `Interface\Minimap\UI-Minimap-ZoomButton-Highlight`, and the `Interface\CharacterFrame\TempPortraitAlphaMask` mask [SRC].
- Compartment functions are called the way Blizzard calls them: `func(addonName, buttonName)`
  (`Blizzard_Minimap/Mainline/AddonCompartment.lua` [SRC]).

## UX
- **Button:** left or right click opens the menu. Dragging moves it along the rim, unless it's locked. The tooltip
  says what each click does.
- **Menu:**
  - The title is "Orrery".
  - One row per addon of ours: its title, version and icon. Each row opens a submenu.
  - An addon that isn't loaded is greyed out, and its tooltip says why.
  - At the bottom: Orrery's own "Lock button" and "Hide button".
- **Submenu:**
  - The registered options in order: a choice shows as `Label: Current` with a radio list inside it.
  - Then "Open" (`spec.open`, or else the compartment function).
  - An addon that hasn't registered shows "No menu settings yet; use its slash command" plus "Open".
- **Slash:** `/orrery` opens the menu at the cursor. Also `/orrery show|hide|lock|unlock|reset` (reset moves the
  button back to its default angle).

## Data model (SavedVariables)
`OrreryDB = { version = 1, angle = 200, locked = false, hidden = false }`. Other addons' settings stay in their own
SavedVariables (ADR 0003, rule 3).

## Open questions / in-game verification
- [ ] 1. The button sits on the rim and drags around it; `/reload` keeps the angle. Check with the minimap both fixed and rotating.
- [ ] 2. The menu opens from the button, the compartment and `/orrery`. Submenus open on hover. Toggling a checkbox keeps the menu open and the check flips.
- [ ] 3. Helm's submenu: Enabled off/on prints Helm's own message, and `/helm` status agrees. Legend, then Never, hides the legend.
- [ ] 4. In combat: toggling Helm's Enabled says "applies when combat ends", with no Lua error and no "action blocked".
- [ ] 5. A disabled addon of ours shows greyed out. `/orrery hide`, then `/orrery show`, brings the button back.

## Decisions
- D-001 (2026-11-24): **A declared-options bus, not a shared library** (repo ADR 0003). Addons send
  `EventRegistry:TriggerEvent("Orrery.Register", spec)` with `## OptionalDeps: Orrery`. Orrery validates and keeps the
  last registration per addon, and calls each `get`/`set`/`run` through `pcall`. A failure prints once per option, and
  the menu still builds.
- D-002 (2026-11-24): **Which addons are listed:** every addon whose TOC `Author` is `oannes23`, loaded or not, plus any
  addon that registered. Orrery itself isn't a row; its options are at the bottom of the menu. An addon that isn't
  loaded is shown disabled, not hidden, so a disabled addon is visible.
- D-003 (2026-11-24): **No Blizzard Settings pages in v0.1.** The same declarations could drive
  `Settings.RegisterProxySetting` + `CreateCheckbox/CreateDropdown` later. That was deferred because
  `C_SettingsUtil.OpenSettingsPanel` is HasRestrictions [SRC] and addon settings pages are a known taint source on
  Mainline [INFER]. The owner asked for the menu.
- D-004 (2026-11-24): **Menu responses:** checkboxes and radios return `MenuResponse.Refresh` (the menu stays open and
  redraws its checks). Actions and "Open" return `CloseAll`. A choice's label shows its value when the menu opens; a
  later change shows in the radios, not in the label, until the menu is opened again.
