-- Earnings and gold per hour (SPEC D-007): money changes plus the value change of what you carry and wear, outside
-- transfer windows (bank, mail, AH, trade, guild bank), attributed to the zone you are in. New/Resume/Tick/Earn/Diff
-- are pure; OnMoney/OnItems read the client.
local _, ns = ...

local type, pairs, max, insert, remove = type, pairs, math.max, table.insert, table.remove
local Value = ns.Value
local Num = Value.Num

local Session = {}
ns.Session = Session

Session.GAP = 900     -- a logout shorter than this continues the session (/reload keeps it)
Session.HISTORY = 10  -- finished sessions kept per character
Session.LINGER = 2    -- seconds after a transfer window closes that changes still count as transfers

function Session.New(now, zone)
  return { start = now, last = now, zone = zone, money = 0, items = 0, zones = {} }
end

-- The session to continue (or a new one) for a character record; a finished one goes to rec.sessions.
function Session.Resume(rec, now, zone)
  local s = rec.session
  if type(s) == "table" and type(s.last) == "number" and now - s.last <= Session.GAP then
    s.last, s.zone = now, zone -- the gap itself is not played time
    return s
  end
  if type(s) == "table" and type(s.start) == "number" and Session.Duration(s) > 0 then -- an unplayed session isn't history
    rec.sessions = rec.sessions or {}
    insert(rec.sessions, 1, { start = s.start, dur = Session.Duration(s), money = s.money or 0, items = s.items or 0 })
    while #rec.sessions > Session.HISTORY do remove(rec.sessions) end
  end
  rec.session = Session.New(now, zone)
  return rec.session
end

-- Close the current session now (its time up to `now` counted) and start a new one: /appraiser newsession.
function Session.Restart(rec, now, zone)
  if type(rec.session) == "table" then
    Session.Tick(rec.session, now)
    rec.session.last = now - Session.GAP - 1 -- too old to continue
  end
  return Session.Resume(rec, now, zone)
end

local function Zone(s, name)
  name = name or "?"
  local z = s.zones[name]
  if not z then
    z = { t = 0, e = 0 }
    s.zones[name] = z
  end
  return z
end

-- Credit the wall time since the last tick to the zone you were in, then move to `zone`.
function Session.Tick(s, now, zone)
  local dt = now - (s.last or now)
  if dt > 0 and dt <= Session.GAP then
    local z = Zone(s, s.zone)
    z.t = z.t + dt
  end
  s.last = now
  if zone then s.zone = zone end
end

function Session.Earn(s, kind, amount)
  if type(amount) ~= "number" or amount == 0 then return end
  s[kind] = (s[kind] or 0) + amount
  local z = Zone(s, s.zone)
  z.e = z.e + amount
end

function Session.Duration(s)
  local t = 0
  for _, z in pairs(s.zones or {}) do t = t + (z.t or 0) end
  return t
end

-- Value change between two count maps { [id] = n }, valueOf(id, n) -> copper.
function Session.Diff(old, new, valueOf)
  local d = 0
  for id, n in pairs(new) do
    local o = old[id] or 0
    if n ~= o then d = d + valueOf(id, n) - valueOf(id, o) end
  end
  for id, o in pairs(old) do
    if new[id] == nil and o > 0 then d = d - valueOf(id, o) end
  end
  return d
end

function Session.PerHour(copper, seconds)
  if not seconds or seconds < 60 then return nil end
  return copper * 3600 / seconds
end

-- ---------------------------------------------------------------------------------------------------------------
-- Client side: baselines and the transfer gate.

Session.base = { money = nil, counts = nil }
Session.open = {}         -- [window] = true while a transfer window is open
Session.closedAt = -1e9   -- GetTime() of the last transfer window closing
Session.SETTLE = 5        -- seconds after login during which bag changes only set the baseline (bags still loading)
Session.settleUntil = -1e9

function Session.SetOpen(window, isOpen)
  Session.open[window] = isOpen or nil
  if not isOpen and GetTime then Session.closedAt = GetTime() end
end

function Session.InTransfer()
  if next(Session.open) then return true end
  return GetTime and (GetTime() - Session.closedAt) < Session.LINGER or false
end

local function ValueOf(id, n)
  if n <= 0 then return 0 end
  local v = Value.Exit(id, n, ns.Ctx and ns.Ctx() or {})
  return v
end
Session.ValueOf = ValueOf

local function Settling() return GetTime and GetTime() < Session.settleUntil or false end

function Session.OnMoney(s)
  local m = GetMoney and Num(GetMoney())
  if not m then return end
  local b = Session.base.money
  if b and s and not Settling() and not Session.InTransfer() then Session.Earn(s, "money", m - b) end
  Session.base.money = m
end

-- c = what you carry now (Inventory.Carried of the latest bag scan).
function Session.OnItems(s, c)
  if type(c) ~= "table" then return end
  local b = Session.base.counts
  if b and s and not Settling() and not Session.InTransfer() then Session.Earn(s, "items", Session.Diff(b, c, ValueOf)) end
  Session.base.counts = c
end

-- Totals for display: duration, earned, per hour.
function Session.Summary(s)
  if type(s) ~= "table" then return nil end
  local dur = Session.Duration(s)
  local earned = (s.money or 0) + (s.items or 0)
  return { dur = dur, earned = earned, money = s.money or 0, items = s.items or 0, perHour = Session.PerHour(earned, dur),
           start = s.start }
end

function Session.ZoneRows(s)
  local out = {}
  for name, z in pairs(s.zones or {}) do
    out[#out + 1] = { name = name, t = z.t or 0, e = z.e or 0, perHour = Session.PerHour(z.e or 0, max(z.t or 0, 0)) }
  end
  table.sort(out, function(a, b)
    if a.t ~= b.t then return a.t > b.t end
    return a.name < b.name
  end)
  return out
end
