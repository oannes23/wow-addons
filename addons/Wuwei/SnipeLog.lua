-- Snipe telemetry (SPEC D-092): every snipe press and outcome is an event row in WuweiDB.snipeLog, and WuweiDB.snipeSessions
-- keeps one counter row per burst of play. Works on every character (the snipe key does, D-081): `book` is Role.Book()
-- ("bank", "main", or nil with no bank alt), never a name. Pure bookkeeping: nothing here calls an AH function.
-- Event rows: { t, id, ev, house, book, ... } with ev = seen (wall, max, avail, listed) | refresh (free) | throttled (free)
-- | wait (phase) | quote (qty, max) | confirm (qty, total) | miss (qty, unit, max) | timeout (qty) | bought (qty, total)
-- | failed (qty). Legacy rows (no ev) are left as they are.
local _, ns = ...

local type, ipairs, max, floor = type, ipairs, math.max, math.floor

local SnipeLog = {}
ns.SnipeLog = SnipeLog

SnipeLog.LOG_CAP, SnipeLog.SESSION_CAP, SnipeLog.IDLE = 5000, 1000, 300

local COUNTER = { refresh = "refreshes", throttled = "throttled", wait = "waits", seen = "seen", quote = "quotes",
  confirm = "confirms", miss = "misses", timeout = "timeouts", failed = "failed" }
local cur, lastAt -- the open session row (a table inside WuweiDB.snipeSessions) and GetTime() of its last press

local function Tables()
  local db = ns.db
  if type(db) ~= "table" then return nil end
  if type(db.snipeLog) ~= "table" then db.snipeLog = {} end
  if type(db.snipeSessions) ~= "table" then db.snipeSessions = {} end
  return db.snipeLog, db.snipeSessions
end

local function Book() return ns.Role and ns.Role.Book() or nil end
local function House() return ns.House and (ns.House.Detect()) or nil end

-- Throttle slots used in the last 60 s (Panel.lua's shared window; our share of Blizzard's quota only).
function SnipeLog.Used()
  local T = ns.Throttle
  return T and (T.limit - T.Free()) or 0
end
function SnipeLog.Limit() return ns.Throttle and ns.Throttle.limit or 90 end

-- green under 60, amber 60 to 79, red 80 and over (of the 90 limit).
function SnipeLog.Level(used)
  if used >= 80 then return "red" end
  if used >= 60 then return "amber" end
  return "green"
end
SnipeLog.RGB = { green = { 0.25, 0.85, 0.35 }, amber = { 1, 0.75, 0.15 }, red = { 1, 0.25, 0.25 } }

local function NotePeak()
  if cur then cur.peak = max(cur.peak or 0, SnipeLog.Used()) end
end

function SnipeLog.Close()
  if cur then
    NotePeak()
    cur.e = ns.Plan.Now()
  end
  cur, lastAt = nil, nil
end

function SnipeLog.Current() return cur end

local function Open(id)
  local _, sessions = Tables()
  if not sessions then return nil end
  local now = ns.Plan.Now()
  cur = { s = now, e = now, id = id, house = House(), book = Book(), presses = 0, refreshes = 0, throttled = 0, waits = 0,
    seen = 0, hits = 0, quotes = 0, confirms = 0, misses = 0, timeouts = 0, failed = 0, bought = 0, spent = 0, peak = 0 }
  sessions[#sessions + 1] = cur
  while #sessions > SnipeLog.SESSION_CAP do table.remove(sessions, 1) end
  return cur
end

-- Open (or continue) the session for this item. A different item or 300 s since the last press starts a new one.
local function Ensure(id)
  if cur and (cur.id ~= id or (lastAt and GetTime() - lastAt > SnipeLog.IDLE)) then SnipeLog.Close() end
  if not cur then Open(id) end
  return cur
end

-- One snipe press (any outcome follows as an Event). id nil (no snipe item set) opens nothing.
function SnipeLog.Press(id)
  if not id then return end
  if not Ensure(id) then return end
  cur.presses = cur.presses + 1
  cur.e = ns.Plan.Now()
  lastAt = GetTime()
end

-- 1 s tick: close an idle session, track the peak. Reads and counts only.
function SnipeLog.Tick()
  if not cur then return end
  if lastAt and GetTime() - lastAt > SnipeLog.IDLE then SnipeLog.Close() return end
  NotePeak()
end

function SnipeLog.Event(ev, id, extra)
  local log = Tables()
  if not (log and id) then return end
  local row = { t = ns.Plan.Now(), id = id, ev = ev, house = House(), book = Book() }
  if extra then for k, v in pairs(extra) do row[k] = v end end
  log[#log + 1] = row
  while #log > SnipeLog.LOG_CAP do table.remove(log, 1) end
  local s = Ensure(id)
  if not s then return end
  local c = COUNTER[ev]
  if c then s[c] = s[c] + 1 end
  if ev == "seen" and (row.avail or 0) > 0 then s.hits = s.hits + 1 end
  if ev == "bought" then s.bought, s.spent = s.bought + (row.qty or 0), s.spent + (row.total or 0) end
  NotePeak()
  s.e = row.t
end

-- "session 4m: 120 presses · 80 searches · 6 hits (7.5%) · 3 bought (1 miss, 0 timeout)"
function SnipeLog.SessionLine(s)
  s = s or cur
  if not s then return "" end
  local secs = max(0, ns.Plan.Now() - s.s)
  local span = secs >= 60 and (floor(secs / 60) .. "m") or (secs .. "s")
  local rate = s.seen > 0 and string.format("%.1f%%", 100 * s.hits / s.seen) or "-"
  return string.format(ns.L["session %s: %d presses · %d searches · %d hits (%s) · %d bought (%d miss, %d timeout)"], span,
    s.presses, s.seen, s.hits, rate, s.bought, s.misses, s.timeouts)
end
