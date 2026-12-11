# Changelog

## Unreleased
- **First version** (SPEC D-001 to D-004). Everyone running OpenPing shows on everyone else's world map, without a
  group:
  - Your position goes out about once a minute, and on a zone change, over a hidden temporary channel (`OpenPing`)
    and to your online Battle.net friends on Forever. Battle.net is the route that crosses factions.
  - Friends show as class-coloured dots on the zone and continent maps. A dot dims after 2 minutes without a ping and
    disappears after 10. One in an instance stays dimmed at its last open-world spot.
  - The tooltip shows name, level, zone, age and route.
  - A friend in your group is left to Blizzard's own party pin.
- `/openping` lists who you can see.
  - `send off` stops sharing your position, while you still see others.
  - `bnet off` turns off the Battle.net route.
  - `pins off` hides the dots.
  - `channel <name> [password]` moves you to a private group.
  - Settings are also in Orrery.
- Writes no player state: no CVars, bindings or chat-window settings. Other players' positions and names are kept in
  memory only.
