-- OpenPing · routes (SPEC D-001): a hidden temporary channel and Battle.net game data. Sends are skipped during the
-- chat lockdown (instanced combat); receives go to ns.OnPing. Player state written: none (the channel is temporary and
-- never added to a chat frame).
local addonName, ns = ...
local P = ns.Ping

local type, tostring, pcall, ipairs, wipe = type, tostring, pcall, ipairs, wipe
local issecretvalue = issecretvalue or function() return false end

local C = {}
ns.Comm = C

local joinAt = 0 -- last join attempt (GetTime)

local function Lockdown()
  local CI = C_ChatInfo
  return CI and CI.InChatMessagingLockdown and CI.InChatMessagingLockdown() and true or false
end

local function ChannelName()
  local n = ns.db and ns.db.channel
  return type(n) == "string" and n ~= "" and n or "OpenPing"
end

-- The channel's local number, or nil when we're not in it.
function C.ChannelID()
  if not GetChannelName then return nil end
  local id = GetChannelName(ChannelName())
  return type(id) == "number" and id > 0 and id or nil
end

function C.Join()
  if C.ChannelID() or not JoinTemporaryChannel then return end
  joinAt = GetTime and GetTime() or 0
  local pw = ns.db and ns.db.password
  -- No chat frame id: the channel is not shown in or saved to any chat window (SPEC Player state written).
  pcall(JoinTemporaryChannel, ChannelName(), type(pw) == "string" and pw ~= "" and pw or nil)
end

function C.Leave(name)
  name = name or ChannelName()
  if LeaveChannelByName and GetChannelName and (GetChannelName(name) or 0) > 0 then pcall(LeaveChannelByName, name) end
end

-- Hide our channel's join/leave notices from every chat frame.
local function NoticeFilter(_, _, _, _, _, _, _, _, _, _, baseName)
  if type(baseName) == "string" and not issecretvalue(baseName) and baseName:lower() == ChannelName():lower() then
    return true
  end
  return false
end

function C.InstallFilters()
  local CFU = ChatFrameUtil
  if CFU and CFU.AddMessageEventFilter then
    CFU.AddMessageEventFilter("CHAT_MSG_CHANNEL_NOTICE", NoticeFilter)
    CFU.AddMessageEventFilter("CHAT_MSG_CHANNEL_NOTICE_USER", NoticeFilter)
  end
end

-- Online Battle.net friends playing this game (Forever), as gameAccountIDs.
function C.BNetTargets(out)
  out = out or {}
  wipe(out)
  if not (BNGetNumFriends and C_BattleNet and C_BattleNet.GetFriendNumGameAccounts) then return out end
  local total = BNGetNumFriends()
  if type(total) ~= "number" then return out end
  local client = BNET_CLIENT_WOW or "WoW"
  for i = 1, total do
    local n = C_BattleNet.GetFriendNumGameAccounts(i) or 0
    for j = 1, n do
      local g = C_BattleNet.GetFriendGameAccountInfo(i, j)
      if type(g) == "table" and g.isOnline and g.clientProgram == client and g.wowProjectID == WOW_PROJECT_ID
        and type(g.gameAccountID) == "number" then
        out[#out + 1] = g.gameAccountID
      end
    end
  end
  return out
end

local targets = {}

-- Sends one payload over every enabled route. Returns the number of sends attempted (0 under lockdown).
function C.Send(payload)
  if type(payload) ~= "string" or Lockdown() then return 0 end
  local sent = 0
  local CI = C_ChatInfo
  local id = C.ChannelID()
  if id and CI and CI.SendAddonMessage then
    local ok, res = pcall(CI.SendAddonMessage, P.PREFIX, payload, "CHANNEL", tostring(id))
    sent = sent + 1
    local R = Enum and Enum.SendAddonMessageResult
    if ok and R and res == R.InvalidChannel then id = nil end
  end
  if not id and (GetTime and GetTime() or 0) - joinAt > 60 then C.Join() end
  if ns.db and ns.db.bnet and C_BattleNet and C_BattleNet.SendGameData then
    for _, acct in ipairs(C.BNetTargets(targets)) do
      pcall(C_BattleNet.SendGameData, acct, P.PREFIX, payload)
      sent = sent + 1
    end
  end
  return sent
end

-- CHAT_MSG_ADDON (channel) and BN_CHAT_MSG_ADDON (Battle.net) → ns.OnPing(text, name, route).
function C.OnAddon(prefix, text, channel, sender)
  if prefix ~= P.PREFIX or channel ~= "CHANNEL" then return end
  if type(sender) ~= "string" or issecretvalue(sender) then return end
  ns.OnPing(text, (sender:gsub("%-.*$", "")), "channel")
end

function C.OnBNetAddon(prefix, text, _, senderID)
  if prefix ~= P.PREFIX or not (ns.db and ns.db.bnet) then return end
  local name
  if type(senderID) == "number" and C_BattleNet and C_BattleNet.GetGameAccountInfoByID then
    local g = C_BattleNet.GetGameAccountInfoByID(senderID)
    name = type(g) == "table" and g.characterName or nil
  end
  ns.OnPing(text, name, "bnet")
end

function C.RegisterPrefix()
  local CI = C_ChatInfo
  if CI and CI.RegisterAddonMessagePrefix then CI.RegisterAddonMessagePrefix(P.PREFIX) end
end
