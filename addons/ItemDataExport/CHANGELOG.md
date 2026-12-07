# Changelog

## 0.3.0 (2026-11-24)
- **Chat lines carry a local timestamp** (repo ADR 0005): every line this addon prints starts with `[HH:MM] `, your computer's local time (no stamp if the client has no clock).
- **Orrery menu:** with the Orrery addon installed, ItemDataExport's controls are on its minimap menu: the disenchant logger toggle, start and stop resolving items, dump the calendar, dump the open profession, and print status. Each one does exactly what the matching `/ide` command does. Without Orrery nothing changes.
