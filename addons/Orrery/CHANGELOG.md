# Orrery changelog

## 0.1.0
- **Chat lines carry a local timestamp** (repo ADR 0005): every line this addon prints starts with `[HH:MM] `, your computer's local time (no stamp if the client has no clock).
- First version: a minimap-rim button (drag to move, `/orrery lock`) that opens one menu listing every addon of ours.
  Each addon is a submenu of its settings: checkboxes, choice lists, actions, and "Open".
- Addons declare their settings through `EventRegistry` ("Orrery.Register", repo ADR 0003). Addons that haven't
  declared any yet are listed with "Open" (their compartment function).
- Also opens from the addon compartment and `/orrery`; `/orrery show|hide|lock|unlock|reset`.
