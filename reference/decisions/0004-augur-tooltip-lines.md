# ADR 0004: One tooltip contract for all our addons (Augur)

- Status: accepted (2026-11-24)
- Context: the owner wants tooltips that are simple to read but hold a great deal of information that depends on
  context: our market data, our addons' knowledge, IDs. Today every addon hooks the tooltip on its own (Wuwei items,
  StraightHook bobbers and the Fishing spell), each with its own layout. Stacking more blocks this way makes the
  tooltip long and inconsistent. Rule 5 forbids new globals, and rule 6 forbids libraries without an ADR. Orrery
  (ADR 0003) already showed that a declared contract over `EventRegistry` works without either.

## Decision
1. **Augur** (`addons/Augur`) owns the tooltip's layout: where it is anchored, and how much of the extra
   information shows. Every extra line belongs to one of three **depths**:

   | Depth | Shown when | Budget | Meant for |
   |---|---|---|---|
   | 0 · glance | always | at most 2 rows per provider | what changes the next decision (price signal, what you own) |
   | 1 · Shift | Shift held | unbounded | the full block (two-house prices, uses, item level, stack) |
   | 2 · Alt | Alt held | unbounded | provenance: IDs, data age, sources |

   A provider's depth-0 rows beyond the budget move to depth 1. When rows are hidden, one dim hint line says so.
   Holding Alt shows depths 0 to 2, and Shift shows 0 and 1.
2. An addon **declares** a provider and doesn't draw it. At load it sends one table through `EventRegistry`:
   ```lua
   local spec = {
     addon = addonName,   -- TOC/folder name
     kind = "item",       -- item | unit | spell | object | currency | mount | quest | aura (Enum.TooltipDataType names, lower case)
     order = 50,          -- lower draws first; Augur's own rows use 10 (identity) and 90 (IDs)
     rows = function(ctx) -- pure; ctx = { kind, id, data, tooltip, depth, shopping }
       return { { "Wuwei: SELL ≥ 2s", depth = 0 }, { "114 floor", "2s 10c", depth = 1 } }
     end,
   }
   EventRegistry:TriggerEvent("Augur.Provide", spec)
   if not spec.accepted then --[[ no Augur: hook the tooltip yourself, exactly as before ]] end
   ```
   A row is `{ left, right?, depth = 0|1|2, color = {r,g,b}? }`. Augur sets `spec.accepted = true` synchronously
   (the table is passed by reference). The TOC adds `## OptionalDeps: Augur`, so Augur loads first and is listening.
3. **Only one renderer per line.** A provider that was accepted must not also add the same lines itself. Without
   Augur the addon's own hook draws them, unchanged.
4. Augur calls `rows` through `pcall`. A broken provider prints once and the tooltip still draws. Augur never passes a
   secret value in `ctx.id` (it sets `nil` instead), so providers can use the id as a table key.
5. Augur can ask the tooltip to rebuild when a modifier key changes (`GameTooltip:RefreshData()`,
   `Blizzard_GameTooltip/Mainline/GameTooltip.lua:959` [SRC]). Providers must therefore be cheap and side-effect
   free, because they run on every rebuild.

## Why not the alternatives
| Option | Why not |
|---|---|
| Each addon keeps its own hook (status quo) | N layouts and no shared notion of depth. The tooltip grows with every addon we add. |
| Augur reads other addons' SavedVariables or modules | Couples Augur to their internals, and breaks when they refactor. The contract is 10 lines of data. |
| Install TipTac and add our lines next to it | TipTac anchors and restyles the same tooltip. Two owners of one frame fight, and it has no depth model for our lines. |

## Implications
- `Augur.Provide` is a public interface. Changing its fields is a breaking change for every addon that uses it.
- The hint line and the budget are the only layout rules. A provider that wants a different look should change its
  rows, not draw its own lines.
- Third-party tooltip addons (Questie, AtlasLoot) keep drawing their own lines. Augur adds to them and doesn't
  replace them.
