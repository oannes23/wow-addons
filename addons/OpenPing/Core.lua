-- OpenPing · WoW: Forever (Interface 16001, WOW_PROJECT_CAMELOT)
-- Friends on the world map without a group (SPEC). Each copy pings its own map position about once a minute over a
-- hidden temporary channel and Battle.net, and draws everyone else's pings as map pins. Nothing it branches on is
-- secret in the open world (SPEC viability table). Player state written: none; only OpenPingDB.
local addonName, ns = ...
local L = ns.L
local P = ns.Ping

local type, pairs, ipairs, format, print, wipe, sort = type, pairs, ipairs, string.format, print, wipe, table.sort
local issecretvalue = issecretvalue or function() return false end

local DEFAULTS = { version = 1, send = true, bnet = true, pins = true, channel = "OpenPing", password = "" }
local JOIN_DELAY = 10 -- after the first PLAYER_ENTERING_WORLD, so the default channels keep their numbers
local TICK = 5
local REDRAW = 30 -- seconds between redraws of an open map with no new ping (alpha fades)

ns.peers = {} -- guid -> peer; memory only (SPEC D-003)
ns.group = {} -- guid -> true for our party/raid members (group supersedes)

local me = {}
local lastSend, lastDraw, dirty, started = -1e9, 0, false, false

-- ADR 0005: our own chat lines start with the local time, "[HH:MM] ". No stamp when `date` is missing or errors.
local date = date
local function Stamp()
  if type(date) ~= "function" then return "" end
  local ok, s = pcall(date, "%H:%M")
  return (ok and type(s) == "string") and ("[" .. s .. "] ") or ""
end

local function Say(msg) print(Stamp() .. "|cff66ddffOpenPing|r " .. msg) end

local function InitDB()
  OpenPingDB = type(OpenPingDB) == "table" and OpenPingDB or {}
  local db = OpenPingDB
  for k, v in pairs(DEFAULTS) do
    if db[k] == nil then db[k] = v end
  end
  if type(db.channel) ~= "string" or db.channel == "" then db.channel = DEFAULTS.channel end
  if type(db.password) ~= "string" then db.password = "" end
  ns.db = db
end

local function ReadMe()
  local guid = UnitGUID("player")
  if type(guid) == "string" and not issecretvalue(guid) then me.guid = guid end
  local cls = UnitClassBase and UnitClassBase("player") or select(2, UnitClass("player"))
  if type(cls) == "string" and not issecretvalue(cls) then me.class = cls end
  local lvl = UnitLevel("player")
  if type(lvl) == "number" and not issecretvalue(lvl) then me.level = lvl end
end

-- This character's ping, or nil when there's nothing to say (no map, or a map without positions).
function ns.BuildPing()
  if not me.guid then ReadMe() end
  if not me.guid then return nil end
  local mapID = C_Map.GetBestMapForUnit("player")
  if type(mapID) ~= "number" then return nil end
  local t = { guid = me.guid, mapID = mapID, level = me.level, class = me.class }
  if IsInInstance() then
    t.inst = true
  else
    local pos = C_Map.GetPlayerMapPosition(mapID, "player")
    if not pos then return nil end
    t.x, t.y = pos:GetXY()
  end
  return P.Encode(t)
end

function ns.SendNow(force)
  if not (ns.db and ns.db.send) then return 0 end
  local now = GetTime()
  if not force and now - lastSend < P.MIN_GAP then return 0 end
  local payload = ns.BuildPing()
  if not payload then return 0 end
  lastSend = now
  return ns.Comm.Send(payload)
end

function ns.OnPing(text, name, route)
  if issecretvalue(text) or issecretvalue(name) then return end
  local ping = P.Decode(text)
  if not ping or ping.guid == me.guid then return end
  P.Upsert(ns.peers, ping, name, route, GetTime())
  dirty = true
end

function ns.RebuildGroup()
  wipe(ns.group)
  local n = GetNumGroupMembers and GetNumGroupMembers() or 0
  local raid = IsInRaid and IsInRaid()
  for i = 1, n do
    local g = UnitGUID((raid and "raid" or "party") .. i)
    if type(g) == "string" and not issecretvalue(g) then ns.group[g] = true end
  end
  dirty = true
end

local function Tick()
  local now = GetTime()
  if started and now - lastSend >= P.INTERVAL then ns.SendNow(true) end
  P.Prune(ns.peers, now)
  if dirty or now - lastDraw >= REDRAW then
    dirty, lastDraw = false, now
    ns.Map.Refresh()
  end
end

local function Start()
  if started then return end
  started = true
  ns.Comm.Join()
  C_Timer.After(1, function() ns.SendNow(true) end)
end

local frame = CreateFrame("Frame")
local EVENTS = {
  "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "GROUP_ROSTER_UPDATE", "PLAYER_LEVEL_UP",
  "CHAT_MSG_ADDON", "BN_CHAT_MSG_ADDON",
}
frame:SetScript("OnEvent", function(_, event, ...)
  if event == "CHAT_MSG_ADDON" then
    ns.Comm.OnAddon(...)
  elseif event == "BN_CHAT_MSG_ADDON" then
    ns.Comm.OnBNetAddon(...)
  elseif event == "PLAYER_ENTERING_WORLD" then
    ReadMe()
    ns.RebuildGroup()
    if not started then C_Timer.After(JOIN_DELAY, Start) else ns.SendNow(false) end
  elseif event == "ZONE_CHANGED_NEW_AREA" then
    if started then ns.SendNow(false) end
  elseif event == "GROUP_ROSTER_UPDATE" then
    ns.RebuildGroup()
  elseif event == "PLAYER_LEVEL_UP" then
    local lvl = ...
    if type(lvl) == "number" then me.level = lvl end
  end
end)

EventUtil.ContinueOnAddOnLoaded(addonName, function()
  InitDB()
  ns.Comm.RegisterPrefix()
  ns.Comm.InstallFilters()
  for _, e in ipairs(EVENTS) do frame:RegisterEvent(e) end
  C_Timer.NewTicker(TICK, Tick)
  ns.RegisterOrrery()
end)

EventUtil.ContinueOnAddOnLoaded("Blizzard_WorldMap", function() ns.Map.Attach() end)

----------------------------------------------------------------------------------------------------
-- Slash, compartment, Orrery (ADR 0003: set/run share the slash path)
----------------------------------------------------------------------------------------------------
local function ZoneName(mapID)
  local info = mapID and C_Map.GetMapInfo(mapID)
  return type(info) == "table" and info.name or "?"
end

function ns.Print()
  local now = GetTime()
  local list = {}
  for _, p in pairs(ns.peers) do list[#list + 1] = p end
  sort(list, function(a, b) return (a.t or 0) > (b.t or 0) end)
  Say(format(L["sending %s · Battle.net %s · channel %s"], ns.db.send and L["on"] or L["off"],
    ns.db.bnet and L["on"] or L["off"], ns.Comm.ChannelID() and ns.db.channel or L["not joined"]))
  if #list == 0 then Say(L["no friends heard from yet."]) return end
  for _, p in ipairs(list) do
    local where = p.inst and L["in an instance"] or ZoneName(p.mapID)
    local note = ns.group[p.guid] and L[" (in your group)"] or ""
    Say(format("%s · %s · %s %s%s", p.name or L["Unknown"], where, P.Age(now - p.t),
      p.route == "bnet" and L["via Battle.net"] or L["via channel"], note))
  end
end

local function Toggle(key, arg, label)
  if arg ~= "on" and arg ~= "off" then Say(format(L["usage: /openping %s on|off"], key)) return end
  ns.db[key] = arg == "on"
  Say(format("%s: %s", label, arg))
  if key == "pins" then dirty = true end
  if key == "send" and ns.db.send then ns.SendNow(true) end
end

function ns.SetSend(v) Toggle("send", v and "on" or "off", L["sending"]) end
function ns.SetBNet(v) Toggle("bnet", v and "on" or "off", L["Battle.net"]) end
function ns.SetPins(v) Toggle("pins", v and "on" or "off", L["pins"]) end

function ns.SetChannel(name, password)
  if type(name) ~= "string" or not name:match("^%a[%w]*$") or #name > 31 then
    Say(L["usage: /openping channel <name> [password] (letters and digits)"])
    return
  end
  ns.Comm.Leave(ns.db.channel)
  ns.db.channel, ns.db.password = name, password or ""
  wipe(ns.peers)
  dirty = true
  if started then ns.Comm.Join() end
  Say(format(L["channel: %s%s"], name, (password and password ~= "") and L[" (password set)"] or ""))
end

SLASH_OPENPING1 = "/openping"
SlashCmdList.OPENPING = function(msg)
  local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = cmd:lower()
  if cmd == "" then return ns.Print() end
  if cmd == "send" or cmd == "bnet" or cmd == "pins" then
    local labels = { send = L["sending"], bnet = L["Battle.net"], pins = L["pins"] }
    return Toggle(cmd, rest:lower(), labels[cmd])
  end
  if cmd == "channel" then
    local name, pw = rest:match("^(%S+)%s*(%S*)$")
    return ns.SetChannel(name, pw ~= "" and pw or nil)
  end
  Say(L["usage: /openping [send on|off | bnet on|off | pins on|off | channel <name> [password]]"])
end

function OpenPing_OnCompartmentClick()
  SlashCmdList.OPENPING("")
end

function ns.RegisterOrrery()
  local ER = EventRegistry
  if not (ER and ER.TriggerEvent) then return end
  ER:TriggerEvent("Orrery.Register", {
    addon = addonName,
    options = {
      { type = "toggle", label = L["Share my position"], get = function() return ns.db.send end,
        set = function(v) ns.SetSend(v) end, tip = L["Off: you still see others, they don't see you."] },
      { type = "toggle", label = L["Battle.net friends"], get = function() return ns.db.bnet end,
        set = function(v) ns.SetBNet(v) end, tip = L["Share with and show Battle.net friends on Forever (crosses factions)."] },
      { type = "toggle", label = L["Map pins"], get = function() return ns.db.pins end,
        set = function(v) ns.SetPins(v) end },
      { type = "action", label = L["List friends on the map"], run = function() ns.Print() end },
    },
  })
end
