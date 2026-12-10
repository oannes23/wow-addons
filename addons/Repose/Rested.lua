-- Repose · the rested XP model and its calibration (SPEC D-001). Pure: no frames, no game calls; Core.lua passes in
-- what it read. Every number here is a model until a logout measures it.
local _, ns = ...

local type, ipairs, floor, max, min, sort = type, ipairs, math.floor, math.max, math.min, table.sort

local R = {}
ns.Rested = R

R.CAP_BASE = 1.5     -- levels of XP the pool can hold without Well Rested [WIKI: guides; Blizzard publishes none]
R.RATE_BASE = 0.05   -- levels per 8 h in a rest area, logged out [WIKI]
R.OUTSIDE = 0.25     -- outside a rest area: this share of the inn rate [WIKI, weak]
R.PER_RANK = 0.04    -- Well Rested: +4% rate and +4% cap per rank, 5 ranks [SRC: DB2 1.60.1.71346 curves]
R.MAX_RANK = 5
R.PERIOD = 8 * 3600  -- the rate's unit of time, seconds
R.MIN_GAP = 3600     -- a logout shorter than this measures nothing
R.MIN_SAMPLES = 3    -- measured rates needed before the median replaces the model
R.MAX_SAMPLES = 20   -- rates kept per resting state
R.NEAR_CAP = 0.95    -- a sample this close to the model cap may have been clipped by it
R.PLATEAU_GAIN = 0.1 -- a long inn logout gaining under this share of the expected amount hit the cap
R.PLATEAU_FROM = 0.9 -- ... when it started at least this close to the model cap

-- Well Rested's multiplier for a rank (nil = unknown = 0).
function R.Bonus(rank)
  rank = type(rank) == "number" and max(0, min(R.MAX_RANK, rank)) or 0
  return 1 + R.PER_RANK * rank
end

local function Median(list)
  local t = {}
  for _, v in ipairs(list or {}) do if type(v) == "number" then t[#t + 1] = v end end
  if #t == 0 then return nil end
  sort(t)
  local m = floor((#t + 1) / 2)
  return #t % 2 == 1 and t[m] or (t[m] + t[m + 1]) / 2
end
R.Median = Median

-- Base rate (levels per 8 h, before Well Rested) for a resting state: the measured median once there are enough
-- samples, else the model. Returns rate, n (0 = model).
function R.BaseRate(rec, resting)
  local list = rec and rec.rate and rec.rate[resting and "inn" or "out"]
  local n = type(list) == "table" and #list or 0
  if n >= R.MIN_SAMPLES then return Median(list), n end
  if not resting then
    local inn, nInn = R.BaseRate(rec, true)
    return inn * R.OUTSIDE, nInn > 0 and -nInn or 0 -- negative n: derived from measured inn rates
  end
  return R.RATE_BASE, 0
end

-- Cap in levels: a plateau seen at this rank wins over the model.
function R.CapLevels(rec, rank)
  local seen = rec and rec.capSeen
  if type(seen) == "table" and seen.rank == (rank or 0) and type(seen.levels) == "number" then return seen.levels, true end
  return R.CAP_BASE * R.Bonus(rank), false
end

-- The full reading. s = { pool, max (UnitXPMax), rank (nil = unknown), resting, rec (this character's record) }.
-- Returns nil when there is no level to measure against.
function R.Read(s)
  local xpMax = type(s.max) == "number" and s.max or 0
  if xpMax <= 0 then return nil end
  local pool = type(s.pool) == "number" and max(0, s.pool) or 0
  local capLv, capSeen = R.CapLevels(s.rec, s.rank)
  local cap = capLv * xpMax
  local bonus = R.Bonus(s.rank)
  local innBase, nInn = R.BaseRate(s.rec, true)
  local outBase, nOut = R.BaseRate(s.rec, false)
  local innPerSec = innBase * bonus * xpMax / R.PERIOD
  local outPerSec = outBase * bonus * xpMax / R.PERIOD
  local left = max(0, cap - pool)
  return {
    pool = pool, levels = pool / xpMax, max = xpMax, cap = cap, capLevels = capLv, capSeen = capSeen,
    pct = cap > 0 and min(1, pool / cap) or 0, full = left <= 0,
    rank = s.rank, bonus = bonus, resting = s.resting and true or false,
    innSecs = left > 0 and left / innPerSec or 0, outSecs = left > 0 and left / outPerSec or 0,
    nInn = nInn, nOut = nOut,
  }
end

local function Push(list, v)
  list[#list + 1] = v
  while #list > R.MAX_SAMPLES do table.remove(list, 1) end
end

-- A login after a logout: prev = the logout sample { t, pool, max, level, resting, rank }, now = { t, pool, max, level }.
-- Updates rec (rate lists, capSeen) and returns what it recorded: "inn" | "out" | "cap" | nil, plus a reason.
function R.Calibrate(rec, prev, now)
  if type(prev) ~= "table" or type(now) ~= "table" then return nil, "no sample" end
  local dt = (now.t or 0) - (prev.t or 0)
  if dt < R.MIN_GAP then return nil, "short" end
  if prev.level ~= now.level or prev.max ~= now.max or not prev.max or prev.max <= 0 then return nil, "level" end
  local xpMax, bonus = prev.max, R.Bonus(prev.rank)
  local capModel = R.CAP_BASE * bonus * xpMax
  local gain = (now.pool or 0) - (prev.pool or 0)
  if gain < 0 then return nil, "spent" end -- the pool can't drop while logged out: XP was gained in between
  rec.rate = rec.rate or {}
  local key = prev.resting and "inn" or "out"
  local base = R.BaseRate(rec, prev.resting)
  local expected = base * bonus * xpMax * dt / R.PERIOD
  if prev.resting and dt >= R.PERIOD and (prev.pool or 0) >= R.PLATEAU_FROM * capModel and gain < R.PLATEAU_GAIN * expected then
    rec.capSeen = { levels = (now.pool or 0) / xpMax, rank = prev.rank or 0 }
    return "cap", "plateau"
  end
  if (prev.pool or 0) >= R.NEAR_CAP * capModel or (now.pool or 0) >= R.NEAR_CAP * capModel then return nil, "near cap" end
  local rate = gain / xpMax / (dt / R.PERIOD) / bonus
  if rate <= 0 or rate > 10 * R.RATE_BASE then return nil, "outlier" end
  rec.rate[key] = rec.rate[key] or {}
  Push(rec.rate[key], rate)
  return key, "ok"
end

-- "3d 4h", "5h 20m", "12m", "<1m".
function R.Duration(secs)
  if type(secs) ~= "number" or secs ~= secs then return "?" end
  if secs < 60 then return "<1m" end
  local m = floor(secs / 60)
  local d, h = floor(m / 1440), floor(m % 1440 / 60)
  if d > 0 then return h > 0 and (d .. "d " .. h .. "h") or (d .. "d") end
  m = m % 60
  if h > 0 then return m > 0 and (h .. "h " .. m .. "m") or (h .. "h") end
  return m .. "m"
end
