-- Markets view (SPEC D-058): a stock-list read of the commodity market at this house, from the pipeline's
-- `ns.PLAN.marketsByHouse[house]` (wowf-ah-analysis markets.py). Pure: rows and texts only, no frames, no queries.
-- Top level: one row per sector (median 24 h change, 7 d change, breadth), then the biggest gainers and losers across
-- sectors. A sector row opens that sector's movers. The pipeline ranks movers by move size x sqrt(turnover).
local _, ns = ...
local L = ns.L

local type, ipairs, pairs, tonumber, pcall, format, floor, abs, log, sqrt, sort, max, concat =
  type, ipairs, pairs, tonumber, pcall, string.format, math.floor, math.abs, math.log, math.sqrt, table.sort, math.max,
  table.concat

local Markets = {}
ns.Markets = Markets

local GREEN, RED, GREY = "ff40e060", "ffff5050", "ffa0a0a0"

function Markets.Data(house)
  local p = ns.Plan.Get()
  local m = p and type(p.marketsByHouse) == "table" and p.marketsByHouse[house]
  if type(m) == "table" and type(m.sectors) == "table" then return m end
  return nil
end

-- "+4.2%", "-12%", ">+999%", "n/a"; green up, red down, grey flat (|v| < 1).
function Markets.Pct(v)
  if type(v) ~= "number" then return "|c" .. GREY .. L["n/a"] .. "|r" end
  local s
  if v >= 1000 then s = ">+999%"
  elseif abs(v) >= 100 then s = format("%+d%%", floor(v + (v >= 0 and 0.5 or -0.5)))
  else s = format("%+.1f%%", v) end
  local c = v >= 1 and GREEN or (v <= -1 and RED or GREY)
  return "|c" .. c .. s .. "|r"
end

function Markets.Volume(n)
  if type(n) ~= "number" then return "" end
  if n >= 10000 then return format("%dk/d", floor(n / 1000 + 0.5)) end
  if n >= 1000 then return format("%.1fk/d", n / 1000) end
  return format("%d/d", n)
end

-- The pipeline's score when present, else the same formula: |ln(1 + chg24)| x sqrt(units/day x price).
local function Score(it)
  if type(it.score) == "number" then return it.score end
  if type(it.chg24) ~= "number" or it.chg24 <= -100 then return 0 end
  return abs(log(1 + it.chg24 / 100)) * sqrt(max(0, (it.perDay or 0) * (it.price or 0)))
end

local function ItemRow(it, sectorName)
  return {
    id = it.id, price = it.price, signal = Markets.Pct(it.chg24), signalRaw = true,
    rule = ns.Plan.Money(it.price or 0) .. " · 7d " .. Markets.Pct(it.chg7) .. (sectorName and (" · " .. sectorName) or ""),
    gainText = Markets.Volume(it.perDay), button = L["Search"],
  }
end

local function Sector(m, key)
  for _, s in ipairs(m.sectors) do if s.key == key then return s end end
end

-- Rows for the panel (at most `limit`). sectorKey nil = overview; a key = that sector's movers.
function Markets.Rows(house, sectorKey, limit)
  local m = Markets.Data(house)
  local rows = {}
  if not m then return rows end
  if sectorKey then
    local s = Sector(m, sectorKey)
    for _, it in ipairs(s and s.items or {}) do
      if #rows >= limit then break end
      if type(it) == "table" and type(it.id) == "number" then rows[#rows + 1] = ItemRow(it) end
    end
    return rows
  end
  for _, s in ipairs(m.sectors) do
    if #rows >= limit then return rows end
    rows[#rows + 1] = {
      sector = s.key, signal = Markets.Pct(s.chg24), signalRaw = true, name = s.name or s.key,
      rule = "7d " .. Markets.Pct(s.chg7) .. " · " .. format(L["%d up / %d down"], s.up or 0, s.down or 0)
        .. (Markets.HoursShort(house, s.key) and (" · " .. Markets.HoursShort(house, s.key)) or ""), -- D-064
      gainText = format(L["%d items"], s.n or 0), button = L["Open"],
    }
  end
  -- Gainers and losers across sectors (an item in two sectors, e.g. the raid basket, counts once).
  local seen, ups, downs = {}, {}, {}
  for _, s in ipairs(m.sectors) do
    for _, it in ipairs(type(s.items) == "table" and s.items or {}) do
      if type(it) == "table" and type(it.id) == "number" and type(it.chg24) == "number" and not seen[it.id] then
        seen[it.id] = true
        local e = { it = it, sector = s.name, score = Score(it) }
        if it.chg24 >= 1 then ups[#ups + 1] = e elseif it.chg24 <= -1 then downs[#downs + 1] = e end
      end
    end
  end
  local function bysc(a, b) if a.score ~= b.score then return a.score > b.score end return a.it.id < b.it.id end
  sort(ups, bysc)
  sort(downs, bysc)
  local room = limit - #rows - 2 -- two label rows
  if room < 2 then return rows end
  local nUp = math.min(#ups, math.ceil(room / 2))
  local nDown = math.min(#downs, room - nUp)
  nUp = math.min(#ups, room - nDown) -- give unused loser rows back to gainers
  local function block(label, list, n)
    if n <= 0 then return end
    rows[#rows + 1] = { label = true, name = label }
    for i = 1, n do rows[#rows + 1] = ItemRow(list[i].it, list[i].sector) end
  end
  block(L["Top gainers 24h"], ups, nUp)
  block(L["Top losers 24h"], downs, nDown)
  return rows
end

-- Status line under the tabs.
function Markets.StatusText(house, sectorKey)
  local m = Markets.Data(house)
  if not m then return L["Markets: no data in the current plan (run export-addon)."] end
  local at = ns.Plan.ParseTime(m.at)
  local age = at and ns.Plan.AgeText(math.max(0, GetServerTime() - at)) or "?"
  if sectorKey then
    local s = Sector(m, sectorKey)
    if s then
      local hours = Markets.HoursText(house, sectorKey) -- D-064
      return format(L["%s · median 24h %s · 7d %s · %d up / %d down · prices %s old"], s.name or s.key,
        Markets.Pct(s.chg24), Markets.Pct(s.chg7), s.up or 0, s.down or 0, age) .. (hours and ("\n" .. hours) or "")
    end
  end
  local txt = format(L["Markets · 24h change (median of liquid items) · 7d · breadth · prices %s old"], age)
  local hd = Markets.HoursData(house)
  if hd then -- D-064: what "post" on the rows means
    local _, zone = Markets.HourRange(0, hd.window)
    txt = txt .. "\n" .. format(L["post = the %d-hour sales peak (%s time) over %d days of sales"], hd.window or 3, zone, hd.days or 0)
  end
  return txt
end

----------------------------------------------------------------------------------------------------
-- When to post (SPEC D-064): per-sector hour-of-day sales profiles from the pipeline (`ns.PLAN.postHoursByHouse`,
-- wowf-ah-analysis post_hours.py). Hours are UTC in the data; shown in your local time when the client's `date` works.
----------------------------------------------------------------------------------------------------
Markets.NOISY = 0.5 -- split-half correlation below this: the window is mostly noise, say so

function Markets.HoursData(house)
  local p = ns.Plan.Get()
  local h = p and type(p.postHoursByHouse) == "table" and p.postHoursByHouse[house]
  if type(h) == "table" and type(h.sectors) == "table" then return h end
  return nil
end

function Markets.Hours(house, key)
  local h = Markets.HoursData(house)
  local s = h and key and h.sectors[key]
  if type(s) == "table" and type(s.best) == "number" and type(s.lift) == "number" then return s, h end
  return nil
end

-- Minutes to add to UTC for local time (0-1439; half-hour zones included), or nil (no `date`, e.g. a stripped
-- client): then hours are shown as UTC. Both clocks are read from one timestamp so a minute rollover can't skew them.
function Markets.LocalOffset()
  local date, time = _G.date, _G.time
  if type(date) ~= "function" then return nil end
  local ok, lt, ut = pcall(function()
    local t = type(time) == "function" and time() or nil
    if t then return date("*t", t), date("!*t", t) end
    return date("*t"), date("!*t")
  end)
  if not (ok and type(lt) == "table" and type(ut) == "table" and type(lt.hour) == "number" and type(ut.hour) == "number") then
    return nil
  end
  local lm, um = type(lt.min) == "number" and lt.min or 0, type(ut.min) == "number" and ut.min or 0
  return ((lt.hour - ut.hour) * 60 + lm - um) % 1440
end

-- "21-00" (a window of `len` hours starting at UTC hour `start`, in local time when known; "21:30-00:30" in a
-- half-hour zone) and the zone label.
function Markets.HourRange(start, len)
  local off = Markets.LocalOffset()
  local a = (start * 60 + (off or 0)) % 1440
  local b = (a + (len or 3) * 60) % 1440
  local txt = a % 60 == 0 and format("%02d-%02d", a / 60, b / 60)
    or format("%02d:%02d-%02d:%02d", floor(a / 60), a % 60, floor(b / 60), b % 60)
  return txt, off and L["local"] or "UTC"
end

-- A window from too little or unstable evidence: no stability figure at all counts as noisy too.
function Markets.Noisy(s) return type(s.stab) ~= "number" or s.stab < Markets.NOISY end

-- Short form for a sector row: "post 21-00 (9d)" or "post 21-00 (9d, noisy)", or nil without data.
function Markets.HoursShort(house, key)
  local s, h = Markets.Hours(house, key)
  if not s then return nil end
  local days = s.days or h.days
  local tail = type(days) == "number" and format(L["%dd"], days) or nil
  if Markets.Noisy(s) then tail = tail and (tail .. ", " .. L["noisy"]) or L["noisy"] end
  return L["post"] .. " " .. (Markets.HourRange(s.best, h.window)) .. (tail and (" (" .. tail .. ")") or "")
end

-- The profile's index at the current UTC hour (1.0 = an average hour), or nil.
function Markets.NowIndex(s, now)
  if type(s.prof) ~= "string" then return nil end
  local hr = floor(((now or GetServerTime()) % 86400) / 3600)
  local i = 0
  for v in s.prof:gmatch("[^,]+") do
    if i == hr then return (tonumber(v) or 0) / 100 end
    i = i + 1
  end
  return nil
end

-- Long form: "sales peak HH-HH local (×lift), quiet HH-HH · now ×index · N days" (+ " · noisy"), or nil.
function Markets.HoursText(house, key, now)
  local s, h = Markets.Hours(house, key)
  if not s then return nil end
  local best, zone = Markets.HourRange(s.best, h.window)
  local parts = { format(L["sales peak %s %s (×%.1f)"], best, zone, s.lift) }
  if type(s.low) == "number" then parts[1] = parts[1] .. format(L[", quiet %s"], (Markets.HourRange(s.low, h.window))) end
  local idx = Markets.NowIndex(s, now)
  if idx then parts[#parts + 1] = format(L["now ×%.1f"], idx) end
  parts[#parts + 1] = format(L["%d days"], s.days or h.days or 0)
  if Markets.Noisy(s) then parts[#parts + 1] = L["noisy"] end
  return concat(parts, " · ")
end

-- The post-hours group an item belongs to: a sector whose class and subclass match, else a class-only group (recipes,
-- gear), else "all". Item class from C_Item.GetItemInfoInstant (returns 6, 7: classID, subClassID).
function Markets.SectorFor(house, itemID)
  local h = Markets.HoursData(house)
  if not h then return nil end
  local ok, _, _, _, _, _, cls, sub = pcall(C_Item.GetItemInfoInstant, itemID)
  if not ok or (issecretvalue and (issecretvalue(cls) or issecretvalue(sub))) then cls, sub = nil, nil end
  local function has(list, v)
    if type(list) ~= "table" then return false end
    for _, x in ipairs(list) do if x == v then return true end end
    return false
  end
  local classOnly
  if type(cls) == "number" then
    for key, s in pairs(h.sectors) do
      if type(s) == "table" and has(s.cls, cls) then
        if s.subs == nil then classOnly = classOnly or key
        elseif has(s.subs, sub) then return key end
      end
    end
  end
  if classOnly then return classOnly end
  return h.sectors.all and "all" or nil
end

-- One line for the post box: "When to post (Herbs): sales peak ... ", or nil.
function Markets.PostHint(house, itemID, now)
  local key = Markets.SectorFor(house, itemID)
  local txt = key and Markets.HoursText(house, key, now)
  if not txt then return nil end
  local s = Markets.Hours(house, key)
  return format(L["When to post (%s): %s"], s.name or key, txt)
end
