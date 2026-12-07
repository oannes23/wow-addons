-- Camp log (SPEC D-078): which service the Durotar Logistics camp outside the Crossroads offers today (auctioneer,
-- mailbox or bank). Its auctioneer opens Blackwater, so on AH days a Horde -> Blackwater carry needs no trip to Booty Bay.
-- Sightings go into WuweiDB.campLog keyed by the daily-reset day; the pipeline exports them (data/camp.csv) and
-- wowf-ah-flow shades those days on Blackwater charts. The addon records facts (kind, house, map, position, zones);
-- telling the camp mailbox from the Crossroads town mailbox is the pipeline's job (position clusters).
local _, ns = ...

local Camp = {}
ns.Camp = Camp

local format, floor, time = string.format, math.floor, time
Camp.MAX = 500
Camp.PROBE_DELAY = 1 -- s after AUCTION_HOUSE_SHOW: the deposit probe needs the probe item's data

local function Say(msg) print(ns.Stamp() .. "|cff00ccffWuwei|r " .. msg) end
local function Log() ns.db.campLog = ns.db.campLog or {} return ns.db.campLog end

-- The reset that ends the current camp day (epoch seconds, rounded to the hour); nil if the API is missing.
function Camp.Day(now)
  local DT = C_DateAndTime
  local left = DT and DT.GetSecondsUntilDailyReset and DT.GetSecondsUntilDailyReset()
  if type(left) ~= "number" then return nil end
  return floor(((now or time()) + left) / 3600 + 0.5) * 3600
end

local function Where()
  local w = { zone = GetZoneText and GetZoneText() or "", sub = GetSubZoneText and GetSubZoneText() or "" }
  local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  if mapID then
    w.map = mapID
    local pos = C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(mapID, "player")
    if pos and pos.GetXY then
      local x, y = pos:GetXY()
      if x and y then w.x, w.y = floor(x * 10000 + 0.5) / 10000, floor(y * 10000 + 0.5) / 10000 end
    end
  end
  return w
end

local function InTown(w)
  local H = ns.House
  if H.BLACKWATER_ZONES[w.zone] or H.BLACKWATER_ZONES[w.sub] then return true end
  for _, caps in pairs(H.FACTION_CAPITALS) do
    if caps[w.zone] then return true end
  end
  return false
end

-- Appends one sighting. kind: "ah" | "mail" | "bank"; src: "auto" | "manual"; house: the AH's house (ah only).
function Camp.Record(kind, src, house, w)
  w = w or Where()
  local e = { ts = time(), day = Camp.Day(), kind = kind, src = src, house = house,
              map = w.map, x = w.x, y = w.y, zone = w.zone, sub = w.sub }
  local log = Log()
  log[#log + 1] = e
  while #log > Camp.MAX do table.remove(log, 1) end
  return e
end

-- True when this AH sighting is the camp auctioneer: a Blackwater house outside the Blackwater towns.
function Camp.IsCampAH(house, w)
  return house == ns.Plan.BLACKWATER and not InTown(w)
end

local announced -- day already announced this session
function Camp.OnAuctionShow()
  local w = Where()
  local house = ns.House.Probe()
  if not house then return end
  local camp = Camp.IsCampAH(house, w)
  if camp or not InTown(w) then Camp.Record("ah", "auto", house, w) end
  local day = Camp.Day()
  if camp and announced ~= day then
    announced = day
    Say("Crossroads camp: Blackwater auctioneer today.")
  end
end

function Camp.OnService(kind)
  local w = Where()
  if not InTown(w) then Camp.Record(kind, "auto", nil, w) end
end

local function Label(e)
  local what = e.kind == "ah" and (e.house == ns.Plan.BLACKWATER and "Blackwater AH" or ("AH " .. tostring(e.house)))
    or e.kind
  local pos = e.x and format(" %.1f,%.1f", e.x * 100, e.y * 100) or ""
  return format("%s %s (%s) · map %s%s %s%s", date("%m-%d %H:%M", e.ts), what, e.src, tostring(e.map), pos,
    e.zone or "", (e.sub and e.sub ~= "") and (" / " .. e.sub) or "")
end

function Camp.Show()
  local log, today = Log(), Camp.Day()
  local since = (today or time()) - 8 * 86400
  local n = 0
  for i = #log, 1, -1 do
    local e = log[i]
    if (e.day or e.ts) < since then break end
    if n == 0 then Say(today and "camp sightings (newest first; day = the reset that ends it):" or "camp sightings:") end
    Say(format("  %s%s", e.day == today and "TODAY " or "", Label(e)))
    n = n + 1
    if n >= 20 then break end
  end
  if n == 0 then Say("no camp sightings in the last 7 days. /wuwei camp ah|mail|bank records one.") end
end

-- Area POIs on the player's map and its parent: does the camp show up as a POI naming its service? (D-078 probe)
function Camp.ProbePOI()
  local A = C_AreaPoiInfo
  local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  if not (A and A.GetAreaPOIForMap and mapID) then Say("camp probe: no area POI API or no map") return end
  local maps, info = { mapID }, C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
  if info and info.parentMapID and info.parentMapID > 0 then maps[2] = info.parentMapID end
  for _, m in ipairs(maps) do
    local mi = C_Map.GetMapInfo and C_Map.GetMapInfo(m)
    local ids = A.GetAreaPOIForMap(m) or {}
    Say(format("map %d %s: %d area POIs", m, mi and mi.name or "?", #ids))
    for _, id in ipairs(ids) do
      local p = A.GetAreaPOIInfo(m, id)
      local left = A.GetAreaPOISecondsLeft and A.GetAreaPOISecondsLeft(id)
      if p then
        local x, y = 0, 0
        if p.position and p.position.GetXY then x, y = p.position:GetXY() end
        Say(format("  %d %s | %s | atlas %s | %.1f,%.1f | left %s", id, tostring(p.name), tostring(p.description),
          tostring(p.atlasName), x * 100, y * 100, tostring(left)))
      end
    end
  end
end

function Camp.Slash(rest)
  local arg = (rest or ""):lower():match("^%s*(%S*)")
  if arg == "" then Camp.Show()
  elseif arg == "probe" then Camp.ProbePOI()
  elseif arg == "ah" or arg == "mail" or arg == "bank" then
    local e = Camp.Record(arg, "manual", arg == "ah" and ns.Plan.BLACKWATER or nil)
    Say("recorded: " .. Label(e))
  else
    Say("usage: /wuwei camp [ah|mail|bank|probe]")
  end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:RegisterEvent("MAIL_SHOW")
ev:RegisterEvent("BANKFRAME_OPENED")
ev:SetScript("OnEvent", function(_, event)
  if not ns.db then return end
  if event == "AUCTION_HOUSE_SHOW" then
    if C_Timer and C_Timer.After then C_Timer.After(Camp.PROBE_DELAY, function() pcall(Camp.OnAuctionShow) end)
    else pcall(Camp.OnAuctionShow) end
  elseif event == "MAIL_SHOW" then pcall(Camp.OnService, "mail")
  else pcall(Camp.OnService, "bank") end
end)
