-- Shop tab (SPEC D-062): Athanor's profession shopping list, at the AH. Athanor (a separate addon) writes
--   AthanorDB.shopping = { at = <server time>, prof = <profession id>, name = "<profession name>",
--     items = { { id = itemID, qty = unitsToBuy, house = 114|117|nil, src = "ah"|"de"|"vendor", via = fodderItemID|nil } } }
-- Wuwei only reads it, as untrusted data from another addon: the global may be missing, any field may be nil or of the
-- wrong type, and strings are escaped before display. Rows for the house you stand at: src "ah" items, and for src
-- "de" the fodder item `via` to buy and disenchant. house nil = buy anywhere. Search uses Panel.Search (cancels a steals
-- scan first, D-057). Pure except the AthanorDB read and the character key.
-- `char = "Name-Realm"` (Athanor, additive): the list belongs to that character. Shown only on that character; on
-- another one the tab says whose list it is and lists nothing. No `char` (older Athanor) or an unreadable own name:
-- shown, as before.
local _, ns = ...
local L = ns.L

local type, ipairs, tostring, floor, format, concat = type, ipairs, tostring, math.floor, string.format, table.concat

local Shop = {}
ns.Shop = Shop

Shop.MAX_ITEMS = 200 -- entries read from the list (a runaway list can't stall the panel)

local function Int(v)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) == "number" and v == v and v > 0 and v < 2 ^ 31 then return floor(v) end
  return nil
end

-- Units to buy: rounded up (a planner's expected count can be fractional; buying one short stalls the levelling).
local function Qty(v)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) == "number" and v == v and v > 0 and v < 2 ^ 31 then return math.ceil(v - 1e-9) end
  return nil
end

-- Untrusted text: plain characters only (no |c colour, |H link or |T texture escapes from another addon's data).
local function Text(v, max)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) ~= "string" or v == "" then return nil end
  return (v:sub(1, max or 40):gsub("|", "||"))
end

-- This character's "Name-Realm", built as Athanor builds it (Athanor Scan.CharKey), or nil when the name is unreadable.
-- UnitName is SecretWhenUnitNameIdentityRestricted: tested before any use (P-017).
function Shop.CharKey()
  local ok, name = pcall(_G.UnitName, "player")
  if not ok or (issecretvalue and issecretvalue(name)) or type(name) ~= "string" or name == "" then return nil end
  local GetRealm = _G.GetNormalizedRealmName
  local realm
  if type(GetRealm) == "function" then realm = GetRealm() end -- no truth test before the secret check
  if (issecretvalue and issecretvalue(realm)) or type(realm) ~= "string" then realm = "" end
  return name .. "-" .. realm
end

-- Sanitized list { at, prof, name, char?, charText?, items = { { id, qty?, house?, src, via? } } } or nil (no list, or
-- not a table). `char` is the raw key for comparison, `charText` its escaped form for display.
function Shop.Read(db)
  if db == nil then db = _G.AthanorDB end
  if type(db) ~= "table" then return nil end
  local s = db.shopping
  if type(s) ~= "table" then return nil end
  local out = { at = Int(s.at), prof = Int(s.prof), name = Text(s.name), items = {} }
  if not (issecretvalue and issecretvalue(s.char)) and type(s.char) == "string" and s.char ~= "" then
    out.char, out.charText = s.char:sub(1, 80), Text(s.char, 80)
  end
  local items = type(s.items) == "table" and s.items or {}
  for i = 1, Shop.MAX_ITEMS do
    local e = items[i]
    if e == nil then break end
    if type(e) == "table" then
      local id = Int(e.id)
      local src = Text(e.src, 10)
      src = (src == "de" or src == "vendor") and src or "ah" -- unknown or missing src: an AH buy
      if id then
        out.items[#out.items + 1] = { id = id, qty = Qty(e.qty), house = Int(e.house), src = src, via = Int(e.via) }
      end
    end
  end
  return out
end

-- Whose list: "mine" (this character, or not checkable), "other" (Athanor wrote it on another character).
function Shop.Owner(list, me)
  if not (list and list.char) then return "mine" end
  if me == nil then me = Shop.CharKey() end
  if not me or me == list.char then return "mine" end
  return "other"
end

-- Rows for `house` (Panel row shape) plus counts: { rows, here (items to buy here, after merging), more (rows past
-- `limit`), elsewhere, vendor, skipped (list lines) }.
-- A "de" entry buys its fodder (`via`); entries for the same item to buy are merged (quantities added).
function Shop.Build(list, house, limit)
  local res = { rows = {}, here = 0, more = 0, elsewhere = 0, vendor = 0, skipped = 0 }
  if not list then return res end
  local byID = {}
  for _, e in ipairs(list.items) do
    if e.src == "vendor" then
      res.vendor = res.vendor + 1
    elseif e.house and e.house ~= house then
      res.elsewhere = res.elsewhere + 1
    else
      local buy = e.src == "de" and e.via or (e.src ~= "de" and e.id) or nil
      if not buy then
        res.skipped = res.skipped + 1 -- a "de" line without fodder: nothing to search for
      else
        local r = byID[buy]
        if not r then
          r = { id = buy, qty = 0, unknownQty = false, de = {} }
          byID[buy] = r
          res.rows[#res.rows + 1] = r
        end
        if e.qty then r.qty = r.qty + e.qty else r.unknownQty = true end
        if e.src == "de" then r.de[#r.de + 1] = e.id end
      end
    end
  end
  local Prices, Plan = ns.Prices, ns.Plan
  local out = {}
  res.here = #res.rows
  res.more = math.max(0, #res.rows - (limit or 20))
  for _, r in ipairs(res.rows) do
    if #out >= (limit or 20) then break end
    local parts = { r.qty > 0 and format("x%d%s", r.qty, r.unknownQty and "+" or "") or "x?" }
    if #r.de > 0 then
      local names = {}
      for _, m in ipairs(r.de) do names[#names + 1] = C_Item.GetItemNameByID(m) or ("item " .. m) end
      parts[#parts + 1] = L["DE → "] .. concat(names, ", ")
    end
    local dec = Prices and Prices.Decode(r.id)
    local d = dec and dec[house]
    if d and d.floor and r.qty > 0 then
      parts[#parts + 1] = format(L["~%s at the floor"], Prices.Money(d.floor * r.qty))
    elseif d and not d.floor then
      parts[#parts + 1] = L["none listed"]
    end
    out[#out + 1] = { id = r.id, signal = #r.de > 0 and Plan.Colorize("BUY", "DE") or Plan.Colorize("BUY", "BUY"),
      signalRaw = true, rule = concat(parts, " · "), gainText = "", button = L["Search"] }
  end
  res.rows = out
  return res
end

function Shop.Rows(house, limit)
  local list = Shop.Read()
  if Shop.Owner(list) ~= "mine" then return {} end
  return Shop.Build(list, house, limit).rows
end

-- Status line under the tabs.
function Shop.StatusText(house, now, limit)
  local list = Shop.Read()
  if not list then return L["Shop: no Athanor shopping list (Athanor writes one from its profession panel)."] end
  local age = list.at and ns.Plan.AgeText(math.max(0, (now or GetServerTime()) - list.at)) or "?"
  if Shop.Owner(list) ~= "mine" then
    return "|cffa0a0a0" .. format(L["Shop: the Athanor list is from %s (%s old); open Athanor's panel on this character for yours."],
      list.charText or "?", age) .. "|r"
  end
  local b = Shop.Build(list, house, limit or 20)
  local parts = { format(L["Shop: Athanor list%s · %d to buy here"], list.name and (" for " .. list.name) or "", b.here) }
  if b.more > 0 then parts[#parts + 1] = format(L["+%d more"], b.more) end
  if b.elsewhere > 0 then parts[#parts + 1] = format(L["%d at the other house"], b.elsewhere) end
  if b.vendor > 0 then parts[#parts + 1] = format(L["%d from vendors"], b.vendor) end
  parts[#parts + 1] = format(L["list %s old"], age)
  return concat(parts, " · ")
end

function Shop.EmptyText(house)
  local list = Shop.Read()
  if not list then return L["Open Athanor at your profession window to plan a shopping list."] end
  if Shop.Owner(list) ~= "mine" then
    return format(L["The Athanor list is %s's. Open Athanor's panel on this character to plan its own."], list.charText or "?")
  end
  return format(L["Nothing on the Athanor list to buy at %s."], ns.Plan.HouseName(house) .. " (" .. tostring(house) .. ")")
end
