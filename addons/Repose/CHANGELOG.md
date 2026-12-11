# Changelog

## Unreleased
- **First version** (SPEC D-001, D-002). The XP bar shows `Rested 62% · full in 3d 4h`: how full your rested pool is as a share of the rested cap, and how long until it's full if you log out at an inn. The cap and rate count the Legacy perk Well Rested (+4% rate and +4% cap per rank). Hovering the bar adds lines to Blizzard's tooltip:
  - the pool in levels and XP against the cap;
  - your Well Rested rank;
  - time to full at an inn and outside one;
  - whether the rate is the model or measured.

  Repose measures your real rate from each logout and replaces the guide figures once it has three samples (`/repose samples`). `/repose bar always|hover|off` sets the bar text, also in Orrery.
- Chat lines start with the local time (`[HH:MM] `), like our other addons (ADR 0005).
