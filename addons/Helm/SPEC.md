# Helm: spec

## Problem
Forever's gamepad UI is good for combat and movement (trigger-held button layers, shoulder targeting, soft targeting, the camera follow) and bad for anything menu-heavy, because it replaces the whole interface. The owner wants the controller's good half on the **normal** (mouse-and-keyboard) UI: their existing action bars driven from the pad, with trigger layers and shoulder targeting, and a light on-screen legend of what each button does. Their bars and saved key bindings must stay untouched.

## Scope
- **In:**
  - Pad buttons mapped onto the normal action bars through **override bindings** (`SetOverrideBinding` with the stock binding commands `ACTIONBUTTONn`, `MULTIACTIONBARmBUTTONn`). Nothing is written to the bars or to the saved key bindings; `/helm off` clears every override.
  - Layers held on the triggers and the left shoulder: the client's **modifier emulation** turns LT into Shift, RT into Ctrl and LB into Alt, so `SHIFT-PAD1` etc. are ordinary keys. This is Blizzard's own scheme: `GAMEPAD_MOD_LEFT = "SHIFT"`, `GAMEPAD_MOD_RIGHT = "CTRL"`, `GAMEPAD_MOD_LEFT_AND_RIGHT = "CTRL-SHIFT"` (`Blizzard_SharedXML/Shared/GamepadConstants.lua:2-4`) [SRC].
  - Shoulder targeting: RB taps target the nearest enemy (cycling), LB taps the nearest friend; holding LB is the Alt layer (self and party on the d-pad, as the gamepad UI's friendly modifier does).
  - The gamepad UI's targeting feel and camera follow as **temporary** CVars (copied from `Blizzard_Gamepad/Core.lua` `SetupCVarsForInputMode`), removed again on `/helm off`.
  - A light legend: the active layer's 8 face and d-pad actions as icons in two diamonds, a layer indicator, and a one-line hint for triggers, sticks and shoulders.
  - `/helm` commands to remap any key and to switch Xbox/PlayStation button names.
- **Out:**
  - The gamepad UI itself (radials, its action bar, reticle, input legend). Helm is inactive while the gamepad UI is on.
  - **Hold-to-aim analog targeting** (`C_GamepadTargeting`, the gamepad UI's long shoulder hold). Its tap fallback (`TargetNearestEnemy`) is protected, so an addon can't reproduce tap-or-hold on one button without secure-button work; it waits on in-game probe 7 (D-004).
  - ~~Cooldowns, range and usability on the legend~~: moved in by D-013/D-014 (owner request, 2026-11-24), the
    secret-safe way.
  - A graphical remapping UI.

## Secret-value viability (required; see reference/secret-values.md)
| Data needed | API | Secrecy flags (tools/wowapi.py) | Display-only OK? | Mitigation |
|---|---|---|---|---|
| Action slot behind a bar button | `button.action` (Blizzard Lua field set in `ActionBarActionButtonMixin:UpdateAction`, `Blizzard_ActionBar/Shared/ActionButton.lua:545`); main bar via `GetActionButtonForID(i)` (Lua, same file) | none (plain Lua number) | yes | type-check, nil-safe |
| Icon of that slot | `C_ActionBar.GetActionTexture(slot)` | `SecretArguments=AllowedWhenUntainted`, `RequiresValidActionSlot` | yes | pass only plain numbers; pcall |
| Slot filled? | `C_ActionBar.HasAction(slot)` | `AllowedWhenUntainted` | yes | pcall |
| Which layer is held | `IsShiftKeyDown`, `IsControlKeyDown`, `IsAltKeyDown`; event `MODIFIER_STATE_CHANGED` | none | yes | — |
| Bind pad keys | `SetOverrideBinding`, `ClearOverrideBindings` | undocumented C globals (P-009: flags unknown); protected in combat [INFER, standard] | n/a | never called in combat: queued to `PLAYER_REGEN_ENABLED` |
| Modifier emulation, targeting and camera CVars | `C_CVar.SetTempCVar`, `C_CVar.RemoveTempCVar`, `C_CVar.GetCVar` | `RequiresValidAndPublicCVar`, `RequiresNonSecureCVar`, `SecretArguments=NotAllowed` | n/a | plain strings; each call pcall'd (a CVar missing on a build is skipped) |
| Gamepad UI on? | `C_InputInterfaceStyle.GetCurrentStyle()`, event `INPUT_DEVICE_INTERFACE_TRANSITION` | none | yes | feature-detected |
| Pad in use? | event `GAME_PAD_ACTIVE_CHANGED(isActive)` | none | yes | — |
| Usable / not enough power (D-013) | `C_ActionBar.IsUsableAction`, `C_Spell.IsSpellUsable`, `C_Item.IsUsableItem` | none (plain bools) | yes, may branch | — |
| In range / needs range (D-013) | `C_ActionBar.IsActionInRange(slot, unit)`, `HasRangeRequirements`; `C_Spell.IsSpellInRange`, `SpellHasRange`; `C_Item.IsItemInRange`, `ItemHasRange` | none; `bool?` (nil = no check applies) | yes, may branch | only `== false` darkens; `IsItemInRange` pcall'd (may be restricted on hostiles in combat [INFER]) |
| Who it would hit (D-013) | `UnitExists`, `UnitCanAttack`, unit `softenemy`; `C_Spell.IsSpellHarmful/Helpful` | none | yes | — |
| Counts (D-013) | `C_ActionBar.GetActionDisplayCount`, `C_Spell.GetSpellDisplayCount`; `C_Item.GetItemCount(id, false, true)`, `IsConsumableItem` | display counts: **`SecretWhenCooldownsRestricted`** (any combat); item count: none | yes | display counts go straight to `FontString:SetText` (a sink: `AllowedWhenTainted`), never tested or compared; item counts are plain numbers |
| Cooldown swipe (D-014) | `C_ActionBar.GetActionCooldownDuration(slot)`, `C_Spell.GetSpellCooldownDuration(id)` → `Cooldown:SetCooldownFromDurationObject`; items `C_Item.GetItemCooldown` → `SetCooldown` | Duration objects carry the secret timing; item cooldown: none | yes | Helm never reads the timings; the Cooldown frame is its own, unprotected (`IsProtectedFunction` on the setters: protected frames only [INFER; SetCooldown is the same and every addon uses it]) |

Nothing Helm reads is secret. It never branches on combat data.

## Forever-specific considerations (reference/forever-vs-mainline.md)
- Binding commands and bar names from `Blizzard_FrameXML/Bindings_Camelot.xml` [SRC]: `ACTIONBUTTON1-12` (main bar, `ActionButtonDown(id)` → `GetActionButtonForID`, so it follows stance, vehicle and override paging), `MULTIACTIONBAR1..7BUTTONn` = MultiBarBottomLeft, MultiBarBottomRight, MultiBarRight, MultiBarLeft, MultiBar5, MultiBar6, MultiBar7.
- Main bar buttons are named `ActionButton1..12` (`Blizzard_ActionBar/Shared/ActionBar.lua:20`); other bars `<BarName>Button<i>` and `bar.actionButtons[i]` (`MultiActionBars.lua:35-37`).
- Gamepad UI = CVar `InputDeviceInterfaceStyle` 1, controller input = `GamePadEnable` (default 1); independent [SRC] (`BlizzardInterfaceResources/Resources/CVars.lua:809, 973`).
- Modifier emulation CVars: `GamePadEmulateShift` (default PADLTRIGGER), `GamePadEmulateCtrl` (default PADLSHOULDER), `GamePadEmulateAlt` (default none), `GamePadEmulateTapWindowMs` 350: "GamePad buttons emulating Ctrl/Alt/Shift will be 'tapped' if released within this time" [SRC CVars.lua:805-808]. Helm sets Ctrl to RT and Alt to LB.
- Pad key names: `PAD1` bottom, `PAD2` right, `PAD3` left, `PAD4` top, `PADDUP/PADDRIGHT/PADDDOWN/PADDLEFT`, `PADLSHOULDER/PADRSHOULDER`, `PADLTRIGGER/PADRTRIGGER`, `PADLSTICK/PADRSTICK`, `PADBACK/PADFORWARD` [SRC GamepadConstants.lua].
- Blizzard's `Blizzard_Gamepad` removes its temp CVars when the normal UI initialises (`RegisterMKBInit` → `SetupCVarsForInputMode(false)`), so Helm applies its own after login and one frame after every UI-style transition.

## UX
- **Default map** (`Map.DEFAULT`; every key remappable). Xbox names below; `/helm names ps` shows Cross/Circle/Square/Triangle, L1/R1/L2/R2, L3/R3.

  | Layer (hold) | A (PAD1) | B (PAD2) | X (PAD3) | Y (PAD4) | D-up | D-right | D-down | D-left |
  |---|---|---|---|---|---|---|---|---|
  | none | Jump | Cancel (Escape) | Interact | Bar 1 #1 | Bar 1 #2 | Bar 1 #3 | Bar 1 #4 | Bar 1 #5 |
  | LT (Shift) | Bottom-left #1 | #2 | #3 | #4 | #5 | #6 | #7 | #8 |
  | RT (Ctrl) | Bottom-right #1 | #2 | #3 | #4 | #5 | #6 | #7 | #8 |
  | LT+RT (Ctrl-Shift) | Right bar #1 | #2 | #3 | #4 | #5 | #6 | #7 | #8 |
  | LB (Alt) | Assist | Last target | Set focus | Party 4 | Self | Party 1 | Party 2 | Party 3 |

  Other keys: L3 autorun, R3 Bar 1 #6, RB tap nearest enemy (cycles), LB tap nearest friend, LB+RB previous enemy, Menu game menu, View bags, LT+View map. Bar 1 #7–#12: LT+RT+R3, LT+L3, LT+R3, RT+L3, RT+R3, LT+RT+L3. X/Square interacts with the soft-interact target (loot, talk, gather).
- **Legend:** small, translucent, bottom-centre by default. Two diamonds (d-pad left, face buttons right) showing the active layer's icons (a short text label for non-bar actions such as Jump or Party 1), a header naming the layer (`LT · bottom-left bar`), and the triggers and shoulders beside them (D-008). Held buttons light up. Shown while a pad is in use (`auto`), or `always`/`never`. Drag to move after `/helm unlock`.
- **Slash `/helm`:** `status` (default) · `on` / `off` · `legend auto|always|never` · `lock` / `unlock` · `set <KEY> <COMMAND|none|default>` (e.g. `set CTRL-PAD1 MULTIACTIONBAR4BUTTON1`) · `list` · `reset` · `names xbox|ps` · `targeting on|off` · `camera on|off`.
- No Edit Mode integration (the legend is a plain movable frame).

## Data model (SavedVariables)
`HelmDB`:

| Key | Type | Default | Meaning |
|---|---|---|---|
| `version` | int | 1 | schema |
| `enabled` | bool | true | overrides and temp CVars active |
| `map` | table key → command or `"none"` | `{}` | the owner's changes over `Map.DEFAULT` |
| `legend` | `"auto"`/`"always"`/`"never"` | `"auto"` | legend visibility |
| `locked` | bool | true | legend not draggable |
| `pos` | `{point, x, y}` or nil | nil | legend position (relative to UIParent) |
| `names` | `"xbox"`/`"ps"` | `"xbox"` | button names |
| `targeting` | bool | true | gamepad-UI soft-target CVars |
| `camera` | bool | true | gamepad-UI camera-follow CVars |

## Open questions / in-game verification
Probes are single `/run` lines (P-007). Run `/console scriptErrors 1` first.
1. [ ] **Layers fire:** with a pad, hold LT and press A: Bottom-left #1 casts. RT+A: Bottom-right #1. LT+RT+A: right bar #1. If nothing fires, the emulated modifiers don't combine with pad keys in bindings: `/run print("helm probe | shift:", GetCVar("GamePadEmulateShift"), "ctrl:", GetCVar("GamePadEmulateCtrl"), "alt:", GetCVar("GamePadEmulateAlt"))`.
2. [ ] **Taps:** tap LB (under 350 ms): nearest friend targeted; hold LB + D-right: party 1. Tap RB: nearest enemy, again: the next one.
3. [ ] **Hidden bars:** a binding to a bar that is turned off in Edit Mode: does it still cast? (The legend dims slots of hidden bars.)
4. [ ] **Sticks:** analog movement and camera on the normal UI; X/Square interacts with the soft-interact target (an NPC or a lootable corpse in front of you).
5. [ ] **Cursor mode:** opening the bags turns on the pad cursor (`GamePadCursorAutoEnable`); RT left-clicks and RB right-clicks there by default. Check that RT/RB still click in menus with Helm's emulation on RT.
6. [ ] **Combat:** `/helm off` in combat: chat says it will apply after combat, and it does. Legend layer changes in combat (no Lua error).
7. [ ] **Hold-to-aim probe (D-004):** `/run C_GamepadTargeting.SetFilter(0) C_GamepadTargeting.Enable() C_Timer.After(3,function() print("helm probe | aim selected:", C_GamepadTargeting.Disable()) end)` then push the right stick toward an enemy within 3 s. If it selects one on the normal UI, hold-to-aim is worth building.
8. [ ] **Gamepad UI on:** tick Enable Gamepad UI: Helm prints that it is standing down, the legend hides, and the gamepad UI's own buttons work. Untick: Helm comes back.

## Decisions
- D-001 (2026-11-23, owner: "I'd prefer to not mess up my bars so we should be able to map my normal bars onto the controller"): **Override bindings to the stock binding commands, nothing saved.** `SetOverrideBinding(owner, false, key, "ACTIONBUTTON1")` runs the same code as a keyboard key bound to that slot, so it follows paging, stances, vehicles and Blizzard's own press handling, needs no secure buttons of ours, and leaves the bars and `SaveBindings` state untouched. Overrides vanish on logout and are rebuilt at login; `/helm off` clears them. Changing them is protected in combat: a change asked in combat is queued to `PLAYER_REGEN_ENABLED` and said in chat. **What breaks:** a pad key the owner bound themselves in Key Bindings is shadowed while Helm is on (`/helm set <KEY> none` frees it).
- D-002 (2026-11-23, owner: "I really liked the shoulderpad targetting and button layout switching"): **Layers = emulated modifiers; LB is both a tap and a layer.** LT → Shift, RT → Ctrl (both → Ctrl-Shift), LB → Alt, set as temp CVars. Blizzard's gamepad constants already name the trigger layers SHIFT/CTRL/CTRL-SHIFT [SRC], and the tap window makes a quick LB press its own key (`PADLSHOULDER` → nearest friend) while a hold is the Alt layer [INFER from the CVar help; checklist 2]. RB stays a plain key (nearest enemy) so tab-targeting enemies never waits for a tap window. **What breaks:** only three modifiers exist, so RB can't also be a layer; if the tap window doesn't send the key, LB loses its tap.
- D-003 (2026-11-23): **The gamepad UI's targeting and camera feel, as temporary CVars.** The soft-target and camera-follow values from `SetupCVarsForInputMode` (`Blizzard_Gamepad/Core.lua`) via `C_CVar.SetTempCVar`, removed with `RemoveTempCVar` on `/helm off` or when the gamepad UI is turned on, so the owner's saved settings are never rewritten. **Left out: `SoftTargetForce 0`.** The gamepad UI turns auto-targeting off and instead hard-targets the soft enemy when you cast a harmful spell (`GamepadTargetLogicMixin:OnAbilityUsed` → `TargetUnit("softenemy")`); `TargetUnit` is protected, so an addon can't do that, and the owner's own `SoftTargetForce` (default 1: auto-target the soft enemy) gives the same result. Two switches (`targeting`, `camera`) because camera follow is a matter of taste.
- D-004 (2026-11-23): **No hold-to-aim yet.** The gamepad UI's long shoulder hold runs `C_GamepadTargeting` (unrestricted) and, if nothing was picked, tab-targets on release (`TargetNearestEnemy`, protected). Tap-or-hold on one key needs a secure button that acts only on release and an insecure pre-hook for the aim, and the aim mode may not work outside the gamepad UI at all. Probe 7 first.
- D-005 (2026-11-23): **Inactive while the gamepad UI is on.** With `InputDeviceInterfaceStyle` = Gamepad, Blizzard activates its own binding context and bars; Helm's overrides would fight them. Helm clears its overrides and temp CVars and hides the legend, and comes back one frame after the switch back (after Blizzard's own MKB cleanup).
- D-006 (2026-11-24): **Settings in the Orrery menu (repo ADR 0003).** The slash handler became `Do(cmd, a, b)`; `/helm` and every Orrery row call it, so the menu prints the same lines and keeps the combat deferral (Enabled toggled in combat waits for `PLAYER_REGEN_ENABLED`). Rows: Enabled, Legend (auto/always/never), Legend locked, Button names, Gamepad targeting, Gamepad camera, Print the key map, Reset. "Open" prints `/helm` status. `## OptionalDeps: Orrery`; without Orrery the registration reaches no one.
- D-007 (2026-11-24): **Legend sized for large UI scales.** An in-game screenshot at a large UI scale showed the
  4-line hint, anchored to the bottom of a fixed 250x142 frame, growing up over the diamonds, and PlayStation names
  colliding with the slot labels. Also every bar icon carried its "Bar 1 #N" label, from an `icon and nil or label` trap in
  `Map.Describe` (repo pitfall P-020). Now:
  - Slots are 40 with a 6 gap. The hint is anchored below the diamonds, and the frame height is computed from
    `GetStringHeight` after each refresh.
  - Face slots carry Blizzard's glyph atlases, `Gamepad_Ltr_*` / `Gamepad_Shp_*` / `Gamepad_Gen_*Stick*`, mirroring
    `SetGamepadBindingStrings` in `Blizzard_SharedXML/SharedConstants.lua` [SRC]. They appear only when
    `C_Texture.GetAtlasInfo` knows the atlas; otherwise the names are shown. The hint inlines the same glyphs as
    `|A:...|a` markup.
  - `HelmDB.scale` (presets 100 to 200%, default 125%) goes to `SetScale`. `pos` is stored in UIParent units (offset x
    scale), so resizing doesn't move the legend; an existing 0.1 `pos` was saved at scale 1, so it reads unchanged.
  - [TODO-INGAME] The glyphs render at the badge size, and the hint wraps inside the width at 200%.
- D-008 (2026-11-24): **No hint text; shoulders and triggers beside the diamonds; held buttons glow.** The owner kept
  125% and asked for the bottom text helpers to go.
  - L2 over L1 left of the d-pad, R2 over R1 right of the face buttons. Each shows Blizzard's glyph (else the name)
    and, on the outer side, a short label: L1 "Friend", R1 "Enemy" (held L1 keeps its tap label; R1 says "Prev enemy"
    on that layer). The triggers have no label: they select a layer, and the header names it.
  - Glow: the client gives addons no pad button events, and a frame that takes pad input could swallow presses. So
    while the legend is shown it polls `C_GamePad.GetDeviceMappedState()` every 0.05 s (read-only). `state.buttons` is
    1-based and `ButtonIndexToBinding` is 0-based, as `InputAxisBinding.lua` handles for sticks [SRC]. Held keys get
    `Interface\Buttons\ButtonHilight-Square` in ADD blend.
  - [TODO-INGAME] The mapped state reports triggers as buttons (`PADLTRIGGER`) and not only as axes. If it doesn't,
    the trigger glyphs won't light, and the next step is a threshold on `state.axes`.
  - Out of scope here: the sticks, View and Menu (they were in the old hint line). `/helm list` still prints them.
- D-009 (2026-11-24): **Face buttons follow Blizzard's gamepad conventions; the backdrop shows only when unlocked.** The
  owner asked for Cross = Jump, Square = Interact and Circle = cancel.
  - `PAD2` → `TOGGLEGAMEMENU`, i.e. Escape. On Forever, Escape is a priority cascade (`Blizzard_GameMenuEsc.lua`
    [SRC]): popups, menus, spell targeting and casting, open windows, the world (target), and only when nothing claimed
    it, the game menu. That is the closest stock command to "cancel". **What breaks:** pressing it with nothing to
    cancel opens the game menu, exactly as Escape does. `/helm set PAD2 STOPCASTING` gives a narrower cancel
    (Bindings_Camelot.xml [SRC]).
  - `PAD3` → `INTERACTTARGET`, moved from R3. Blizzard's gamepad UI uses face-right for Back/Exit and face-left for the
    secondary action (`GamepadConstants.lua`, `GamepadPersistentInputLegend.lua` [SRC]).
  - Cost: the base layer now presses main-bar #1-#5 (Y/Triangle and the d-pad). #6 moved to R3 and #7 to LT+RT+R3, so
    all 12 main-bar slots stay reachable (a test asserts it). The overrides went from 53 to 54.
  - The `TOGGLEGAMEMENU` label is now "Cancel" (also on Menu/Options in `/helm list`, where it is the same command).
  - The dark backdrop shows only while unlocked, to mark the drag area. Locked, only the buttons are drawn.
- D-010 (2026-11-24): **Edit mode: remap with the mouse on the legend** (`/helm edit`, Orrery "Edit buttons (drag &
  drop)"). The owner asked for a drag-and-drop interface rather than typing binding names.
  - Drop a spell, item or macro on a button → `PlaceAction(slot)` on the bar slot that button presses on the edited
    layer. Drag a button's icon off → `PickupAction(slot)`. These are Blizzard's own action-button calls from plain Lua
    (`Blizzard_ActionBar/Shared/ActionButton.lua:1433-1442` [SRC]); the client blocks them in combat [INFER;
    TODO-INGAME].
  - Right-click a button (or L1/R1) → a `MenuUtil` context menu: every bar's 12 slots (with the icon now in each), the
    common commands, Nothing, Default. Each choice runs `ns.Do("set", key, cmd)`, the `/helm set` path, so it prints
    the same line and queues for combat the same way.
  - A non-bar button (Jump, Interact, Cancel) takes no drops; it says to right-click it and pick a bar slot first.
    Nothing is auto-reassigned behind the owner's back.
  - Tabs above the legend pick the edited layer (Base, LT, RT, LT+RT, LB), so no trigger has to be held while using the
    mouse. Held modifiers don't move the edited layer. The triggers aren't remapped here: they are the layers.
  - Out of combat only. `/helm edit` refuses in combat, and `PLAYER_REGEN_DISABLED` closes edit mode. Drop and
    pickup also check `InCombatLockdown()` themselves, for the instant before that event; a static test pins the
    check before each call. Outside edit mode the slots take no mouse input, so the legend never blocks clicks.
  - [TODO-INGAME] 1) Drag a spell from the spellbook onto Triangle: it lands on main bar #1 and the legend shows it.
    2) The LT tab, then drop on Cross: bottom-left #1. 3) Right-click Cross on Base → Left bar → Slot 3: `/helm list`
    shows `PAD1 = MULTIACTIONBAR4BUTTON3 *`. 4) Start a fight with edit mode on: it closes, with no Lua error.
- D-011 (2026-11-24): **R2 layer doesn't switch in game (owner report); diagnose before changing the scheme.** L2
  (Shift) works and R2 (Ctrl) doesn't. Candidates, in order of suspicion:
  1. `GamePadCursorLeftClick` defaults to `PADRTRIGGER` (CVars.lua:798 [SRC]). R2 is also the pad cursor's left click,
     and the client may give that priority over Ctrl emulation, at least while the pad cursor is on
     (`GamePadCursorAutoEnable` turns it on when bags and other UIs open).
  2. The client refuses or ignores `GamePadEmulateCtrl = PADRTRIGGER`. Its default is `PADLSHOULDER`, and Helm moves
     Alt there. `Map.Apply` used to swallow this inside a `pcall`.
  3. The modifier works but the `CTRL-PAD*` overrides don't fire.
  Change: `Map.Apply` now reads every temp CVar back. A value that didn't stick (error or silent ignore) goes into
  `Map.rejected`, and one chat warning per session fires when it is a layer CVar (camera CVars missing in a build stay
  quiet). `/helm probe` prints the emulation CVars, whether the pad cursor is on, both cursor-click CVars, what
  `CTRL-PAD1` and `SHIFT-PAD1` resolve to (`GetBindingAction(key, true)`), and every refused value.
  [TODO-INGAME] The owner runs `/helm probe` and says whether, while holding R2, the R2 glyph lights and the legend
  title changes to "RT · Bottom-right bar". Glyph lit but no title: emulation (2). Title changes but presses still
  hit bar 1: the bindings (3). Ctrl is set but the cursor left click is `PADRTRIGGER` and the title doesn't change:
  (1); the fix is a temp `GamePadCursorLeftClick` on another button.
  - **Result (2026-11-24, owner's probe):** shift PADLTRIGGER, ctrl PADRTRIGGER, alt PADLSHOULDER, tap 350 ms; pad
    cursor off, left click PADRTRIGGER, right click PADRSHOULDER; CTRL-PAD1 -> MULTIACTIONBAR2BUTTON1, SHIFT-PAD1 ->
    MULTIACTIONBAR1BUTTON1; nothing refused. With R2 held the glyph lights and the legend title changes. So R2 =
    Ctrl emulation works on Forever, even with `GamePadCursorLeftClick` on the same trigger while the pad cursor is off
    [SRC in-game, build 71091]. Candidates 1 and 2 are ruled out for the normal UI. Pad cursor on (bags open) is still
    unchecked. The probe stays as a support tool.
- D-012 (2026-11-24, owner: "all my bars got rearranged… I didn't want the buttons changing to change the normal
  bars"): **Helm never writes the action bars; a pad key can hold its own spell, item or macro.** This supersedes
  D-010's `PlaceAction`/`PickupAction`. That edit mode broke D-001 ("I'd prefer to not mess up my bars"): every drop
  rearranged the owner's real keyboard bars, and Helm can't undo it (no record of what was there).
  - **Own actions:** map values `SPELL:<id>`, `ITEM:<id>`, `MACRO:<name>` (macros by name, since indexes shift when
    macros are added). Bound with `SetOverrideBindingSpell` (by spell name, as the restricted `SetBindingSpell`
    wrapper takes a string), `SetOverrideBindingItem` (`"item:<id>"`) and `SetOverrideBindingMacro`
    (`Blizzard_RestrictedAddOnEnvironment/RestrictedFrames.lua:572-595` [SRC]). Mounts are stored as their summon
    spell (`C_MountJournal.GetMountInfoByID` second return).
  - **Per character:** the map moves to `HelmCharDB.map` (SavedVariablesPerCharacter), since spells differ by class.
    A character's first load copies the old account-wide `HelmDB.map` as a seed. The legend settings stay
    account-wide.
  - **Edit mode:** a drop reads `GetCursorInfo()` (spell: 4th return is the spellID, as `Blizzard_ClickBindingUI`
    reads it; macro: index → name; mount → spell) and stores it on that key and layer; `ClearCursor()`. Any key can
    hold one now, Jump/Interact/Cancel included. A drag-off puts a *copy* on the cursor (`C_Spell.PickupSpell`,
    `C_Item.PickupItem`, `PickupMacro`, which take nothing off a bar) and sets the key to `none`. For a bar-slot key the
    copy is of what that slot holds (`GetActionInfo`/`C_ActionBar.GetActionText`). Pet actions, flyouts and equipment
    sets aren't bindable this way and are refused.
  - **`/helm snapshot`** (Orrery "Snapshot bars into Helm"): every key pointing at a bar slot takes a copy of what's
    there now; empty slots become `none`; unbindable kinds stay on the bar. The way out of a pad layout that lives on
    the keyboard bars. **What breaks:** a snapshotted main-bar key no longer follows stance, form, stealth or vehicle
    paging. Bar references do; own actions don't. Classes with stance bars should keep those keys on bar slots.
  - **The invariant, tested:** `PlaceAction`, `PickupAction`, `C_ActionBar.SetAction` and `PickupPetAction` appear
    nowhere in Helm (static test), and the mock records any call as forbidden. The edit and snapshot tests assert
    zero forbidden calls.
  - Combat: overrides still change only in `Map.Apply`, behind its combat check; edit mode still closes on
    `PLAYER_REGEN_DISABLED`.
  - [TODO-INGAME] 1) Drop a spell from the spellbook on Triangle: Triangle casts it, and the keyboard bar slot is
    unchanged. 2) The same with a bag item (does `"item:<id>"` bind?) and a macro. 3) A rank-based spell (Vanilla
    ranks): the name binding casts the highest rank? 4) `/helm snapshot`, then move a spell on bar 1: the pad still
    casts the old one.
- D-013 (2026-11-24, owner: "darken/fade the icon if no valid target/out of range… add number of charges/items/uses"):
  **Live state on the legend icons, polled every 0.2 s while the legend is shown.** Range for Helm's own spells has
  no event (Blizzard's `ACTION_RANGE_CHECK_UPDATE` covers only registered bar slots), so Helm polls. That's 8 slots,
  a few non-secret calls each.
  - **Dark (grey, desaturated):** unusable; out of range of the unit it would hit (`IsXInRange == false`); or a
    harmful-only spell with nothing to hit. **Blue:** not enough mana, rage or energy (Blizzard's 0.5/0.5/1).
    **Lit:** otherwise, including range checks that don't apply (`nil`).
  - **The unit it would hit:** a harmful-only spell goes to an attackable hard target, else `softenemy`. That's
    where Blizzard's gamepad targeting sends it (`TargetLogic.lua:93` [SRC]), and Helm turns on enemy soft
    targeting. A friendly hard target doesn't count. Anything helpful goes to the target if there is one, and
    otherwise self-casts, so it stays lit with no target.
  - **Counts:** bar slots and own spells show Blizzard's display count (charges, reagent uses), secret in combat and
    only ever passed to `SetText`. Own items show bag count including charges, when consumable or more than one;
    0 darkens. Top-right, because the glyph badge sits on the bottom-right corner. Macros show nothing.
  - **What breaks:** a harmful spell with a friendly target and no soft enemy darkens, though the client may still
    cast it at a soft target Helm can't see. Bar-slot macros use the action APIs, so they range-check against the
    target.
- D-014 (2026-11-24, owner: "display cooldown info visually on the buttons"): **A Blizzard cooldown swipe on each
  legend icon, driven by Duration objects.** Spells and bar slots: `Get*CooldownDuration` →
  `SetCooldownFromDurationObject(dur, true)`. The timing is secret in combat and Helm never reads it; `true` clears
  the swipe when the cooldown ends. The GCD is included, as on the bars. Items: `C_Item.GetItemCooldown`
  (not secret) → `SetCooldown`. Count, glyph and glow sit on an overlay frame above the swipe. Re-set on the 0.2 s
  poll; the same start and duration don't restart the animation [INFER].
  - [TODO-INGAME] 1) Cast a spell with a cooldown on the pad: the swipe runs on the legend, in combat too (no Lua
    error = secret-safe). 2) A potion: swipe and count. 3) Countdown numbers follow the game's "Show cooldown numbers"
    option.
- D-015 (2026-11-24, owner: "its after I use the Square interact button, I can't R2 shift… replicated"; `/reload`
  fixed it): **Watch the trigger layers; put a reset emulation CVar back.** Source facts: opening a window turns the
  gamepad cursor on (`ShowUIPanel`, `UIParentPanelManager.lua:878`; `LootFrame.lua:257`; `ContainerFrame.lua:218`),
  and so does Circle/Escape with no target to clear (`Blizzard_Game/Shared/Game.lua:16-21`). The cursor's left click
  defaults to `PADRTRIGGER`. That `/reload` fixed it suggests the client rewrites `GamePadEmulateCtrl` when cursor
  mode starts or ends (clobbering Helm's temp value) [INFER; not in the Lua source].
  - `ns.Watch` every 0.5 s while Helm is on: (1) `Map.Guard` reads each emulation CVar Helm holds and puts back one
    that drifted, saying once per CVar "The game reset X to Y (pad cursor ON/off); Helm put it back". (2) If a trigger
    or LB is held for a second while its modifier isn't down, it says once per cause which trigger, the pad cursor
    state, the emulation CVar and the cursor-click CVar.
  - Whichever line appears answers it: "reset" = the CVar clobber, now self-healing; "held but not Ctrl" with the pad
    cursor ON = the cursor owns R2. The fix for the second would be moving `GamePadCursorLeftClick` off R2 (to Cross)
    as a temp CVar while Helm is on, decided with the owner.
- D-016 (2026-11-24, owner's watch line after looting/skinning with Interact: "RT is held but the game isn't treating
  it as Ctrl: pad cursor off, GamePadEmulateCtrl = PADRTRIGGER, cursor left click = PADRTRIGGER"): **the CVar is
  intact and the cursor is off, yet RT emulation is dead.** That rules out D-015's clobber theory. Working theory
  [INFER]: entering cursor mode moves RT onto left click (the same trigger), and leaving it doesn't restore the Ctrl
  emulation inside the client; `/reload` fixes it because Helm sets the CVar again, re-running the client's setup.
  - **Kick:** `Map.Kick` sets each emulation CVar Helm holds to `none` and back, what `/reload` does for these.
    It runs (1) in the very frame the pad cursor turns off (polled each frame: there's no event for it) and (2) when a
    trigger has been held a second without its modifier. The report says "re-applied"; if the same key is stuck again
    without having worked in between, it says once that re-applying didn't help and points to (3).
  - **(3) `/helm cursorclick cross`** (Orrery "Pad cursor click"): a temp `GamePadCursorLeftClick = PAD1` while Helm
    is on, so cursor mode never touches RT. It's opt-in, because Cross becomes the click button in menus and bags.
    Right click stays on R1/RB.
  - [TODO-INGAME] Loot or skin with Square, then R2 + a button. Lit and working: the kick fixes it, and this becomes a
    platform fact. Chat says "didn't fix it": try `cursorclick cross` and repeat. If that works, the conflict is RT
    shared by the click and the emulation, and `cross` should become the default.

