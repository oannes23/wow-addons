# OpenPing: spec

## Problem
The world map shows other players only while you're grouped with them. Friends who play at the same time but aren't
grouped can't see each other on the map, so "where are you?" goes through chat.

## Scope
- **In:**
  - Every player running OpenPing sends a quiet ping with their map position about once a minute.
  - Every copy reads the pings and draws the sender as a pin on the world map, in any zone or continent view that
    contains them.
  - Two routes:
    - a hidden custom chat channel (same faction for certain; across factions untested, see verification);
    - Battle.net game data to online Battle.net friends playing Forever (works across faction and realm).
  - A group member is never drawn by OpenPing; Blizzard's party/raid pin already shows them (group supersedes).
  - Pins fade when stale and vanish when old. Tooltips show name, level, zone, age and route.
- **Out:**
  - The minimap (0.2 candidate).
  - Positions inside instances: the client gives none, so a ping from there carries only the flag. The pin stays at
    the last open-world spot, marked "in an instance".
  - Arrows or waypoints, and any chat output to other players.
  - Persisting other players' positions or names: peers live in memory only.

## Secret-value viability (required; see reference/secret-values.md)
| Data needed | API | Secrecy flags (tools/wowapi.py) | Display-only OK? | Mitigation |
|---|---|---|---|---|
| Own map and position | `C_Map.GetBestMapForUnit("player")`, `C_Map.GetPlayerMapPosition(mapID, "player")` | SecretArguments=AllowedWhenUntainted; returns not secret | n/a (we branch on it) | Not secret. nil inside instances: send the instance flag only |
| Own level, class, GUID | `UnitLevel`, `UnitClass` / `UnitClassBase`, `UnitGUID("player")` | UnitGUID: SecretWhenUnitIdentityRestricted | n/a | The player's own GUID is read once at login (open world). An `issecretvalue` guard skips the send if it's ever secret |
| Instance state | `IsInInstance()` | none | n/a | |
| Send a ping (channel) | `C_ChatInfo.SendAddonMessage(prefix, msg, "CHANNEL", id)` | SecretArguments=NotAllowed | our payload holds no secrets | Skip while `C_ChatInfo.InChatMessagingLockdown()` (instanced combat); check the `SendAddonMessageResult` |
| Send a ping (Battle.net) | `C_BattleNet.SendGameData(gameAccountID, prefix, data)` | SecretArguments=AllowedWhenUntainted | as above | Same lockdown skip |
| Receive | `CHAT_MSG_ADDON`, `BN_CHAT_MSG_ADDON` | events; not flagged | yes | Parse defensively. Drop anything malformed or from ourselves |
| Battle.net friends | `BNGetNumFriends`, `C_BattleNet.GetFriendNumGameAccounts`, `C_BattleNet.GetFriendGameAccountInfo` (`gameAccountID`, `isOnline`, `clientProgram`, `wowProjectID`, `playerGuid`) | SecretArguments=AllowedWhenUntainted | n/a | Send only to accounts online in WoW with `wowProjectID == WOW_PROJECT_ID` |
| Group members | `GetNumGroupMembers`, `IsInRaid`, `UnitGUID("partyN"/"raidN")` | UnitGUID: SecretWhenUnitIdentityRestricted | n/a | `issecretvalue` guard: a secret GUID is skipped. That only happens in restricted content, where pins don't matter |
| Projection between maps | `C_Map.GetWorldPosFromMapPos`, `C_Map.GetMapPosFromWorldPos`, `C_Map.GetMapInfo` | SecretArguments=AllowedWhenUntainted | yes | Values are not secret |
| Pins | `WorldMapFrame:AddDataProvider`, `MapCanvasDataProviderMixin`, `MapCanvasPinMixin`, `map:AcquirePin(template)` | Lua mixins (Blizzard_MapCanvas, loads on Forever) | yes | Same pattern as Forever's own GroupMembersDataProvider. The pin template uses Blizzard's MapCanvasPinMixin, and our methods are mixed in after acquisition, so we add no global mixin |

Verdict: viable. Nothing we branch on is secret in the open world, and in restricted content we send nothing and draw
nothing new.

## Forever-specific considerations (reference/forever-vs-mainline.md)
- **Map frames:** `Blizzard_WorldMap.lua` loads on Forever (`[AllowLoadGameType camelot]`) and adds
  `GroupMembersDataProvider` itself; we add one provider beside it. The pin frame level is
  `PIN_FRAME_LEVEL_GROUP_MEMBER` (Blizzard_WorldMap.lua:300).
- **Character names** are "Name Surname", as given by the chat sender or `characterName`. They are displayed only,
  never stored.
- **Factions:** Forever has Horde, Alliance and the neutral Blackwater. Whether a custom channel spans factions is
  unknown on Forever [TODO-INGAME]. Battle.net game data is the route that crosses factions.
- **Removed globals:** `ChatFrame_RemoveChannel` doesn't exist; `ChatFrame_AddMessageEventFilter` is a deprecated shim
  over `ChatFrameUtil.AddMessageEventFilter`, which we call directly (pitfall P-004).

## UX
- **World map:** class-coloured dots at friends' positions, at full alpha while the last ping is under 2 minutes old.
  - Ages 2-10 minutes: half alpha.
  - Over 10 minutes: removed.
  - A friend in an instance: dimmed, at their last open-world position.
- **Tooltip** on a dot:
  - `Name` (class colour);
  - `Level N Class`;
  - the zone name;
  - `seen 40 s ago` plus the route (`channel` / `Battle.net`);
  - `in an instance` when flagged.
- **Slash** `/openping`:
  - (no args) lists peers with zone and age, and the send state;
  - `send on|off` stops or restarts your own pings; you still see others;
  - `bnet on|off` controls the Battle.net route, both sending and receiving;
  - `pins on|off`;
  - `channel <name> [password]` moves to a private mesh (default `OpenPing`, no password).
- Orrery: toggles for send, Battle.net and pins, plus a "List friends on the map" action. Addon compartment: the list.

## Behaviour
- **Cadence:**
  - a ping every 60 s;
  - an extra ping on `ZONE_CHANGED_NEW_AREA`, debounced so pings stay at least 15 s apart;
  - one 10 s after login, once the default channels have joined.
- **Payload** (prefix `OpenPing`, at most 255 bytes; about 60 used):
  `1;<guid>;<uiMapID>;<x 0-9999>;<y 0-9999>;<flags>;<level>;<CLASSFILE>`. The only flag is `i` (in an instance; x
  and y are empty then). Version 1; other versions are ignored.
- **Channel:**
  - Join 10 s after the first `PLAYER_ENTERING_WORLD`, so General, Trade and the rest keep their numbers.
  - Join via `JoinTemporaryChannel(name, password)` with no chat frame, so the channel isn't saved and isn't shown
    in any chat window.
  - A message filter hides its join/leave notices.
  - On an `InvalidChannel` result we rejoin (once a minute at most).
- **Dedup:** peers are keyed by GUID. The newer ping wins over either route, and a ping from ourselves is dropped.
- **Group supersedes:** the group's GUIDs are refreshed on `GROUP_ROSTER_UPDATE`. A peer in the group is hidden but
  still tracked, so it reappears when the group breaks.

## Player state written
- **None.** No CVars, bindings, action bars or macros.
- **No chat-window settings:** the channel is temporary and never added to a chat frame.
- The only writes are to `OpenPingDB`.

## Data model (SavedVariables)
`OpenPingDB = { version = 1, send = true, bnet = true, pins = true, channel = "OpenPing", password = "" }`.
Peers (GUID → name, level, class, mapID, x, y, flags, time, route) stay in memory only. Nothing about other players is
saved.

## Privacy and trust
- **Who sees you:**
  - anyone in the same channel (default: everyone running OpenPing on the default channel);
  - your Battle.net friends running OpenPing.

  That is the owner's ask ("everyone with the addon can see everyone else").
- `send off` makes you invisible, and `channel <name> <password>` makes a private mesh.
- Receiving without sending is allowed; that's the cost of an opt-out.
- No position leaves the game, and no character name goes into SavedVariables or exports (repo rule 11).

## Open questions / in-game verification
- [ ] The channel join is silent: no chat-window entry, General and Trade keep /1 and /2, and no "Joined channel" line.
- [ ] Two Horde characters (or one character and a friend) see each other's pins within 60 s, across zones and on the
      continent view.
- [ ] Cross-faction: a Horde and an Alliance character on the default channel. Does the channel route deliver?
      If not, Battle.net does (both are Battle.net friends).
- [ ] A Battle.net friend on Forever: the pin arrives through `BN_CHAT_MSG_ADDON`, with the right name.
- [ ] Group supersedes: invite a peer, our pin goes away and Blizzard's stays; leave the group and ours returns.
- [ ] An instance: the peer's pin dims at the last spot with "in an instance". No error in combat
      (`InChatMessagingLockdown` skip).
- [ ] No taint: open the map in and after combat; `/console taintLog 1` shows nothing from OpenPing.
- [ ] Pin size and alpha are readable at zone and continent zoom.

## Decisions
- **D-001 · Two routes, a channel and Battle.net, deduplicated by GUID.** The channel is a cheap fan-out to every addon
  user on the faction. Battle.net is the only route known to cross factions, which matters on Forever (Horde, Alliance,
  Blackwater). Sending to Battle.net costs one message per online Forever friend per minute, far under the throttle.
- **D-002 · Public default channel, opt-out by `send off`, private mesh by password.** The owner asked for "everyone
  with the addon". A password on the default channel would make OpenPing useless to strangers, and a public default
  is what the ask means. Privacy comes from `send off` or a password channel, and the README says so plainly.
- **D-003 · No pins inside instances, and no position history.** The client gives no position inside an instance, and
  the addon doesn't need history. Memory-only peers keep other players' movements out of SavedVariables.
- **D-004 · Blizzard pin mixin plus our methods, no global mixin.** The pin template is
  `mixin="MapCanvasPinMixin"`. Our tooltip and setup are applied after `AcquirePin`, so repo rule 5 (no globals) holds.
