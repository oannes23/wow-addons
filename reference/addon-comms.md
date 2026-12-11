# Addon-to-addon messages on Forever

Facts behind OpenPing (addons/OpenPing/SPEC.md). Build 1.60.1.71091.

| Fact | Confidence |
|---|---|
| `C_ChatInfo.SendAddonMessage(prefix, msg, chatType, target)` returns `Enum.SendAddonMessageResult`. The values include `AddonMessageThrottle` (3), `InvalidChannel` (7), `ChannelThrottle` (8) and `AddOnMessageLockdown` (11). The arguments must not be secret (`SecretArguments=NotAllowed`). | [SRC] `tools/wowapi.py fn C_ChatInfo.SendAddonMessage`, `table SendAddonMessageResult` |
| `C_ChatInfo.InChatMessagingLockdown()` says whether chat restrictions are on (instanced combat). Skip sends while it's true. | [SRC] |
| `C_BattleNet.SendGameData(gameAccountID, prefix, data)` exists and is received as `BN_CHAT_MSG_ADDON(prefix, text, channel, senderID)`, where senderID is the gameAccountID. The deprecated `BNSendGameData` is a Lua shim over it. | [SRC] ChatInfo/BattleNet docs, Blizzard_DeprecatedBattleNet |
| Battle.net friend accounts: `BNGetNumFriends()`, `C_BattleNet.GetFriendNumGameAccounts(i)`, `C_BattleNet.GetFriendGameAccountInfo(i, j)`. The fields used are `gameAccountID`, `isOnline`, `clientProgram` (`BNET_CLIENT_WOW` = "WoW"), `wowProjectID` (18 on Forever), `characterName` and `playerGuid`. | [SRC] |
| `JoinTemporaryChannel`, `JoinPermanentChannel`, `LeaveChannelByName` and `GetChannelName` are C globals (in GlobalAPI, undocumented). Blizzard joins with `JoinPermanentChannel(name, pw, frameID, 1)`. | [SRC] SlashCommands.lua:928 |
| `ChatFrame_RemoveChannel` doesn't exist on Forever. The chat-frame method is `ChatFrameMixin:RemoveChannel`, and it writes the chat window's settings (`RemoveChatWindowChannel`). | [SRC] |
| `ChatFrame_AddMessageEventFilter` is a deprecated alias of `ChatFrameUtil.AddMessageEventFilter(event, fn)`. Filters receive `(chatFrame, event, ...)`. | [SRC] Deprecated_ChatFrame.lua:51 |
| `CHAT_MSG_CHANNEL_NOTICE`'s 9th argument is `channelBaseName`. | [SRC] event docs |
| Whether a custom channel spans Horde, Alliance and Blackwater characters on Forever. | [TODO-INGAME] |
| Whether `JoinTemporaryChannel(name, pw)` with no frame id adds the channel to no chat window and prints no notice. | [TODO-INGAME] |
| `C_Map.GetPlayerMapPosition` returns nil inside instances. | [INFER] Retail behaviour; [TODO-INGAME] |

## World map pins
- `Blizzard_WorldMap.lua` loads on Forever (`[AllowLoadGameType camelot]`) and adds `GroupMembersDataProvider`.
  Addon providers attach with `WorldMapFrame:AddDataProvider`. [SRC]
- `MapCanvasMixin:AcquirePin(template)` pools frames from a virtual XML template. On a new pin it reads
  `IsMouseMotionEnabled`/`IsMouseClickEnabled` and asserts that the template has no OnEnter/OnLeave scripts. The
  frame level type for party-like pins is `PIN_FRAME_LEVEL_GROUP_MEMBER`. [SRC] Blizzard_MapCanvas.lua:280
