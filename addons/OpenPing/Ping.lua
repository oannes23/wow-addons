-- OpenPing · pure ping logic (SPEC "Behaviour"): payload encode/decode, the peer table, staleness. No WoW APIs here,
-- so the offline harness can test it directly.
local _, ns = ...

local type, tonumber, tostring, format, floor, pairs = type, tonumber, tostring, string.format, math.floor, pairs

local P = {}
ns.Ping = P

P.PREFIX = "OpenPing"
P.VERSION = "1"
P.INTERVAL = 60 -- seconds between regular pings
P.MIN_GAP = 15 -- an extra ping (zone change) never comes sooner than this after the last one
P.FRESH = 120 -- full alpha below this age
P.EXPIRE = 600 -- removed at this age
P.SCALE = 9999 -- coordinates go out as integers 0..SCALE

local function Coord(v)
  if type(v) ~= "number" or v ~= v then return nil end
  if v < 0 then v = 0 elseif v > 1 then v = 1 end
  return floor(v * P.SCALE + 0.5)
end

-- t = { guid, mapID, x, y, inst, level, class }; x and y in 0..1, ignored when inst.
function P.Encode(t)
  if type(t) ~= "table" or type(t.guid) ~= "string" or type(t.mapID) ~= "number" then return nil end
  local x, y = "", ""
  if not t.inst then
    local cx, cy = Coord(t.x), Coord(t.y)
    if not (cx and cy) then return nil end
    x, y = tostring(cx), tostring(cy)
  end
  return format("%s;%s;%d;%s;%s;%s;%d;%s", P.VERSION, t.guid, t.mapID, x, y, t.inst and "i" or "",
    tonumber(t.level) or 0, type(t.class) == "string" and t.class or "")
end

local function Split(s)
  local out = {}
  for field in (s .. ";"):gmatch("([^;]*);") do out[#out + 1] = field end
  return out
end

-- Returns a ping table, or nil for anything malformed, too long or of another version.
function P.Decode(s)
  if type(s) ~= "string" or #s > 255 then return nil end
  local f = Split(s)
  if #f ~= 8 or f[1] ~= P.VERSION then return nil end
  local guid = f[2]
  if not guid:match("^Player%-%x+%-%x+$") then return nil end
  local mapID = tonumber(f[3])
  if not mapID or mapID <= 0 or mapID ~= floor(mapID) then return nil end
  local inst = f[6] == "i"
  if f[6] ~= "" and not inst then return nil end
  local x, y
  if not inst then
    x, y = tonumber(f[4]), tonumber(f[5])
    if not (x and y) or x < 0 or y < 0 or x > P.SCALE or y > P.SCALE then return nil end
    x, y = x / P.SCALE, y / P.SCALE
  elseif f[4] ~= "" or f[5] ~= "" then
    return nil
  end
  local level = tonumber(f[7])
  if not level or level < 0 or level > 200 then return nil end
  local class = f[8]
  if class ~= "" and not class:match("^%u+$") then return nil end
  return { guid = guid, mapID = mapID, x = x, y = y, inst = inst, level = level, class = class ~= "" and class or nil }
end

-- Store a decoded ping. An instance ping keeps the last open-world spot; a name already known survives a ping that
-- arrives without one. Peers stay in memory only (SPEC D-003).
function P.Upsert(peers, ping, name, route, now)
  local p = peers[ping.guid]
  if not p then
    p = {}
    peers[ping.guid] = p
  end
  p.guid = ping.guid
  if type(name) == "string" and name ~= "" then p.name = name end
  p.level, p.class, p.inst, p.t, p.route = ping.level, ping.class or p.class, ping.inst, now, route
  if not ping.inst then
    if p.mapID ~= ping.mapID or p.x ~= ping.x or p.y ~= ping.y then p.world = nil end
    p.mapID, p.x, p.y = ping.mapID, ping.x, ping.y
  elseif not p.mapID then
    p.instMap = ping.mapID
  end
  return p
end

function P.State(p, now)
  local age = now - (p.t or 0)
  if age >= P.EXPIRE then return "gone" end
  if age >= P.FRESH then return "stale" end
  return "fresh"
end

function P.Prune(peers, now)
  for guid, p in pairs(peers) do
    if P.State(p, now) == "gone" then peers[guid] = nil end
  end
end

-- A peer is drawn when it has a spot, isn't gone and isn't in our group (group supersedes, SPEC Behaviour).
function P.Drawable(p, now, group)
  return p.mapID ~= nil and P.State(p, now) ~= "gone" and not (group and group[p.guid])
end

function P.Age(secs)
  secs = floor(secs + 0.5)
  if secs < 60 then return format("%d s", secs) end
  return format("%d min", floor(secs / 60))
end
