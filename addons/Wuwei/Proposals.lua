-- Carry proposals (SPEC D-089, ADR 0005 of the analysis repo): the pipeline's suggested carry-list changes, shown with
-- Accept and Reject. Data: ns.PLAN.proposals = { generated, items = { { id, item, action, from?, to?, qty?, buyMax?,
-- ask?, min?, why } } } (copper; Data/Plan.lua is generated, so every field is foreign data and type-checked, D-062).
-- Accept goes through the carry-edit path (Carry.Add / Edit / Remove, D-073); Reject only records.
-- Decisions: WuweiDB.proposalDecisions[id] = { d = "accept"|"reject", at = serverTime }. No names anywhere.
local _, ns = ...
local L = ns.L

local type, ipairs, pairs, floor, format = type, ipairs, pairs, math.floor, string.format

local Proposals = {}
ns.Proposals = Proposals

Proposals.CAP = 5            -- open entries shown (the producer caps at 5 as well)
Proposals.KEEP = 30 * 86400  -- s: decisions older than this are pruned (the id carries its date)
local ACTIONS = { add = true, qty = true, ask = true, drop = true }
local FIELDS = { "qty", "buyMax", "ask", "min", "from", "to" }

local function Num(v) return type(v) == "number" and v == v and v >= 0 and v < 2 ^ 53 and v or nil end

local function Decisions()
  local db = ns.db
  if type(db) ~= "table" then return nil end
  if type(db.proposalDecisions) ~= "table" then db.proposalDecisions = {} end
  return db.proposalDecisions
end

local function Decided(id)
  local t = Decisions()
  local d = t and t[id]
  return type(d) == "table" and (d.d == "accept" or d.d == "reject")
end

-- The sanitised entry, or nil when it can't be used at all.
local function Clean(raw)
  if type(raw) ~= "table" then return nil end
  local id, item, action = raw.id, raw.item, raw.action
  if type(id) ~= "string" or #id < 1 or #id > 80 or id:find("[%c|]") then return nil end
  if type(item) ~= "number" or item ~= floor(item) or item <= 0 or item >= 2 ^ 31 then return nil end
  if type(action) ~= "string" or not ACTIONS[action] then return nil end
  local e = { id = id, item = item, action = action }
  for _, k in ipairs(FIELDS) do
    if raw[k] ~= nil then
      e[k] = Num(raw[k]) -- a field of the wrong type is dropped; one the action can't work without is checked below
    end
  end
  if action == "qty" and not e.qty then return nil end
  if action == "ask" and not (e.ask and e.ask > 0) then return nil end
  if action == "add" and not (e.ask and e.ask > 0) then return nil end -- a line without an ask is inert (Carry.Item)
  local why = type(raw.why) == "string" and raw.why or ""
  why = why:gsub("[%c|]", " ")
  e.why = why:sub(1, 120)
  return e
end

-- Every usable entry in file order, decided or not (a malformed one is skipped, the rest still count).
function Proposals.All()
  local p = ns.PLAN
  local pr = type(p) == "table" and p.proposals
  local items = type(pr) == "table" and pr.items
  local out = {}
  if type(items) ~= "table" then return out end
  local seen = {}
  for _, raw in ipairs(items) do
    local e = Clean(raw)
    if e and not seen[e.id] then seen[e.id] = true out[#out + 1] = e end
  end
  return out
end

function Proposals.On()
  if not ns.db or ns.db.suggest == false then return false end
  return not ns.Role or ns.Role.Trading()
end

-- The open (undecided) entries, at most CAP. Empty when off or on a non-trading character.
function Proposals.Open()
  local out = {}
  if not Proposals.On() then return out end
  for _, e in ipairs(Proposals.All()) do
    if not Decided(e.id) then
      out[#out + 1] = e
      if #out >= Proposals.CAP then break end
    end
  end
  return out
end

function Proposals.Decision(id)
  local t = Decisions()
  local d = t and t[id]
  return type(d) == "table" and d.d or nil
end

function Proposals.DecisionCount()
  local n = 0
  for _, d in pairs(Decisions() or {}) do if type(d) == "table" then n = n + 1 end end
  return n
end

local function Record(id, d)
  local t = Decisions()
  if not t then return false end
  t[id] = { d = d, at = ns.Plan.Now() }
  Proposals.recorded = (Proposals.recorded or 0) + 1 -- D-091: decisions made since load
  return true
end

local function OnList(id)
  local c = ns.Carry.Get()
  for _, raw in ipairs(c and c.items or {}) do
    if type(raw) == "table" and raw.id == id then return true end
  end
  return false
end

-- Apply the proposal through the carry-edit path. Returns true, or false and a reason (nothing recorded then).
function Proposals.Apply(e)
  local C = ns.Carry
  if e.action == "add" then
    local ok, why = C.Add(e.item)
    if not ok and why ~= "already" then return false, why end
    local f = {}
    for _, k in ipairs(FIELDS) do f[k] = e[k] end
    return C.Edit(e.item, f)
  end
  if not OnList(e.item) then return false, "not on the carry list" end
  if e.action == "drop" then return C.Remove(e.item) end
  if e.action == "qty" then return C.Edit(e.item, { qty = e.qty }) end
  return C.Edit(e.item, { ask = e.ask }) -- "ask"
end

local function Refresh()
  if ns.Suggest and ns.Suggest.Refresh then ns.Suggest.Refresh() end
  if ns.Keys and ns.Keys.Rebuild then ns.Keys.Rebuild() if ns.Keys.Banner then ns.Keys.Banner.Refresh() end end
  if ns.CarryList and ns.CarryList.Refresh then ns.CarryList.Refresh() end
end

-- Accept: apply, then record. Returns true, or false and a reason.
function Proposals.Accept(e)
  if not e or Decided(e.id) then return false, "decided" end
  local ok, why = Proposals.Apply(e)
  if not ok then return false, why or "failed" end
  Record(e.id, "accept")
  Refresh()
  return true
end

function Proposals.Reject(e)
  if not e or Decided(e.id) then return false, "decided" end
  if not Record(e.id, "reject") then return false, "no saved variables" end
  Refresh()
  return true
end

function Proposals.Prune()
  local t, now = Decisions(), ns.Plan.Now()
  if not t then return end
  for id, d in pairs(t) do
    if type(id) ~= "string" or type(d) ~= "table" or type(d.at) ~= "number" or now - d.at > Proposals.KEEP then t[id] = nil end
  end
end

local ACTION_LABEL = { add = "ADD", qty = "QTY", ask = "ASK", drop = "DROP" }

function Proposals.ItemName(id) return C_Item.GetItemNameByID(id) or ("item " .. id) end

-- One display line: the action, the item, the numbers it sets, the producer's reason.
function Proposals.Text(e)
  local M, parts = ns.Plan.Money, {}
  if e.qty then parts[#parts + 1] = "×" .. e.qty end
  if e.buyMax and e.buyMax > 0 then parts[#parts + 1] = format(L["buy ≤ %s"], M(e.buyMax)) end
  if e.ask then parts[#parts + 1] = format(L["ask %s"], M(e.ask)) end
  if e.min and e.min > 0 then parts[#parts + 1] = format(L["min %s"], M(e.min)) end
  local head = format("%s %s", ACTION_LABEL[e.action], Proposals.ItemName(e.item))
  if #parts > 0 then head = head .. " · " .. table.concat(parts, " ") end
  return e.why ~= "" and (head .. " · " .. e.why) or head
end

function Proposals.Lines()
  local out = {}
  for i, e in ipairs(Proposals.Open()) do out[#out + 1] = format("%d. %s", i, Proposals.Text(e)) end
  return out
end

-- /wuwei suggest [on|off|list|accept <n>|reject <n>]
function Proposals.Slash(rest)
  local sub, arg = (rest or ""):lower():match("^%s*(%S*)%s*(%S*)")
  if sub == "on" then ns.db.suggest = nil elseif sub == "off" then ns.db.suggest = false
  elseif sub == "accept" or sub == "reject" then
    local e = Proposals.Open()[tonumber(arg) or 0]
    if not e then return { L["no such open suggestion (/wuwei suggest lists them)"] } end
    local ok, why
    if sub == "accept" then ok, why = Proposals.Accept(e) else ok, why = Proposals.Reject(e) end
    if not ok then return { format(L["could not %s: %s"], sub, tostring(why)) } end
    return { format(sub == "accept" and L["accepted: %s"] or L["rejected: %s"], Proposals.Text(e)) }
  end
  if ns.Suggest and ns.Suggest.Refresh then ns.Suggest.Refresh() end
  if sub == "on" or sub == "off" then
    return { ns.db.suggest == false and L["suggested: off"] or L["suggested: on"] }
  end
  local lines = Proposals.Lines()
  if #lines == 0 then
    lines[1] = (ns.db.suggest == false) and L["suggested: off"]
      or ((ns.Role and not ns.Role.Trading()) and L["suggested: trading runs on the bank alt"] or L["suggested: nothing open"])
  end
  return lines
end
