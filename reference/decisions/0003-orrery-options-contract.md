# ADR 0003: One options contract for all our addons (Orrery)

- Status: accepted (2026-11-24)
- Context: the owner wants one place on the minimap to see every addon we build and change its settings with clicks
  instead of slash commands. Each addon keeps its own SavedVariables, its own apply step (Helm defers bindings to the
  end of combat, Wuwei rebuilds panels) and its slash commands. Rule 5 forbids new globals, and rule 6 forbids
  libraries without an ADR.

## Decision
1. **Orrery** (`addons/Orrery`) is the only UI: a minimap-rim button and the same menu from the addon compartment and
   `/orrery`. It lists every installed addon whose TOC says `## Author: oannes23`, plus any addon that registers.
2. An addon **declares** its options. It doesn't draw them. At load it sends one table through Blizzard's own
   `EventRegistry` (a global `CallbackRegistryMixin` with undefined events allowed,
   `Blizzard_SharedXMLBase/GlobalCallbackRegistry.lua` [SRC]):
   ```lua
   EventRegistry:TriggerEvent("Orrery.Register", {
     addon = addonName,              -- the TOC/folder name
     options = {                     -- in menu order
       { type = "toggle", label = L["On"], get = function() return db.enabled end, set = function(v) ... end, tip = "..." },
       { type = "choice", label = L["Legend"], values = { { "auto", L["Auto"] }, { "never", L["Never"] } }, get = ..., set = ... },
       { type = "action", label = L["Reset"], run = function() ... end },
       { type = "header", label = L["Targeting"] },
     },
     open = function() ... end,      -- optional; otherwise Orrery calls the TOC's AddonCompartmentFunc
   })
   ```
   The TOC adds `## OptionalDeps: Orrery`, so Orrery loads first and is already listening. Without Orrery the trigger
   reaches no one, and the addon is unchanged.
3. **`set` and `run` must go through the same code path as the slash command** (the same function, the same chat
   confirmation, the same combat deferral). Orrery never writes another addon's SavedVariables.
4. Orrery calls every `get`/`set`/`run` through `pcall`. A broken option prints once and the menu still opens.
   Malformed options are dropped when they register.
5. Types are only those four (toggle, choice, action, header). Numbers are offered as a `choice` of presets. Free text
   stays on the slash command.

## Why not the alternatives
| Option | Why not |
|---|---|
| Each addon draws its own panel | N panels to build and test, and the menu is what the owner asked for. |
| A shared options library embedded in every addon | Needs an ADR and copies kept in sync; the contract is 20 lines of data, so no library is needed. |
| A global registry table (`OrreryAPI`) | Breaks rule 5. `EventRegistry` is already global, and its `RegisterCallback` has a taint barrier for new event keys (`SecureInsertEvent`, CallbackRegistry.lua [SRC]). |
| Blizzard's Settings panel (`Settings.RegisterVerticalLayoutCategory`, proxy settings) | Possible later from the same declarations (Orrery D-003). It isn't in v0.1: `C_SettingsUtil.OpenSettingsPanel` is HasRestrictions [SRC], and addon settings pages are a known taint source on Mainline [INFER]. |

## Implications / what breaks
- Every addon owes about 30 lines: one `TriggerEvent` and one `OptionalDeps` line. Until then Orrery lists it with
  "Open" only (its compartment function).
- `EventRegistry` callbacks run through `securecallfunction`, which reports errors without stopping the caller. A
  failing Orrery can't break an addon's load [SRC CallbackRegistry.lua `TriggerEvent`].
- The event name `Orrery.Register` is a public interface: rename it only with a new ADR.
- Scaled up, this is a plugin bus. Anyone's addon can register into the menu, which is fine. Orrery shows only what it
  was given, and it runs the callbacks inside the caller's own (insecure) context.
