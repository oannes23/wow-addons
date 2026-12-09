-- Carry proposals (SPEC D-089, ADR 0005 of the analysis repo): the pipeline's suggested carry-list changes, shown with
-- Apply and Dismiss (D-116; Accept and Reject before, which shared a name with the `]` key).
-- Data: ns.PLAN.proposals = { generated, items = { { id, item, action, from?, to?, qty?, buyMax?, ask?, min?, why } } } (copper; Data/Plan.lua is generated, so every field is foreign data and type-checked, D-062).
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

-- D-116: the proposals' age (from their own `generated`), or nil when unknown.
function Proposals.Age(now)
  local p = ns.PLAN
  local pr = type(p) == "table" and type(p.proposals) == "table" and p.proposals
  local t = pr and ns.Plan.ParseTime(pr.generated)
  if not t then return nil end
  return math.max(0, (now or ns.Plan.Now()) - t)
end

-- D-116: proposals older than the carry list's own limit (Carry.STALE) were judged on books that are gone.
function Proposals.Stale(now)
  local age = Proposals.Age(now)
  return age ~= nil and age > ns.Carry.STALE
end

-- The open (undecided) entries, at most CAP. Empty when off, on a non-trading character or stale (D-116).
-- keep (optional, D-116): a filter applied before the cap (the Suggested frame's side filter).
function Proposals.Open(keep)
  local out = {}
  if not Proposals.On() or Proposals.Stale() then return out end
  for _, e in ipairs(Proposals.All()) do
    if not Decided(e.id) and (not keep or keep(e)) then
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

-- D-116: the first open proposal for `id` with this action, or nil (the post box's "pipeline proposes ask" line).
function Proposals.For(id, action)
  for _, e in ipairs(Proposals.Open(function(x) return x.item == id and (not action or x.action == action) end)) do
    return e
  end
  return nil
end

function Proposals.ItemName(id) return C_Item.GetItemNameByID(id) or ("item " .. id) end

-- D-116: the line as it stands on your carry list now (overlay applied), or nil.
function Proposals.Current(id)
  local c = ns.Carry.Get()
  for _, raw in ipairs(c and c.items or {}) do
    if type(raw) == "table" and raw.id == id then return raw end
  end
  return nil
end

local function HouseLabel(h) local lab = ns.Carry.LABEL[h] return lab and L[lab] or tostring(h) end
local function Have(id)
  local S = ns.Stock
  return S and S.Text(S.Have(id), true) or nil
end

-- D-116: one display line per action, before -> after, read against the current line:
--   ADD to carry: <item> · buy ≤ X ×N at Horde → sell at BW Y (min Z)
--   QTY <item>: 2 → 4 (have 3)
--   ASK <item>: 12g → 15g 99s 98c
--   DROP from carry: <item> (have 2: they stay where they are)
-- The producer's reason is Proposals.Why(e) (a second, grey line in the frame).
function Proposals.Text(e)
  local M, name = ns.Plan.Money, Proposals.ItemName(e.item)
  local cur = Proposals.Current(e.item)
  if e.action == "add" then
    local from, to = e.from or ns.Carry.FROM, e.to or ns.Carry.TO
    local buy = e.buyMax and e.buyMax > 0 and format(L["buy ≤ %s%s at %s → "], M(e.buyMax), e.qty and (" ×" .. e.qty) or "",
      HouseLabel(from)) or ""
    return format(L["ADD to carry: %s · %ssell at %s %s%s"], name, buy, HouseLabel(to), M(e.ask),
      (e.min and e.min > 0) and format(L[" (min %s)"], M(e.min)) or "")
  elseif e.action == "qty" then
    local before = cur and (tonumber(cur.qty) or 1)
    local have = Have(e.item)
    return format(L["QTY %s: %s → %d"], name, before and tostring(before) or "?", e.qty)
      .. (cur and "" or L[" (not on your list)"]) .. (have and (" (" .. have .. ")") or "")
  elseif e.action == "ask" then
    local before = cur and tonumber(cur.ask)
    return format(L["ASK %s: %s → %s"], name, before and before > 0 and M(before) or "?", M(e.ask))
      .. (cur and "" or L[" (not on your list)"])
  end
  local S = ns.Stock
  local h = S and S.Have(e.item)
  return format(L["DROP from carry: %s"], name)
    .. ((h and h.total > 0) and format(L[" (%s: they stay where they are)"], S.Text(h, true)) or "")
end

function Proposals.Why(e) return e.why or "" end

function Proposals.Lines()
  local out = {}
  for i, e in ipairs(Proposals.Open()) do
    out[#out + 1] = format("%d. %s", i, Proposals.Text(e)) .. (e.why ~= "" and (" · " .. e.why) or "")
  end
  return out
end

-- /wuwei suggest [on|off|list|apply <n>|dismiss <n>] (accept/reject still work)
function Proposals.Slash(rest)
  local sub, arg = (rest or ""):lower():match("^%s*(%S*)%s*(%S*)")
  if sub == "on" then ns.db.suggest = nil elseif sub == "off" then ns.db.suggest = false
  elseif sub == "apply" or sub == "dismiss" or sub == "accept" or sub == "reject" then -- D-116: apply/dismiss
    sub = (sub == "apply" or sub == "accept") and "accept" or "reject"
    local e = Proposals.Open()[tonumber(arg) or 0]
    if not e then return { L["no such open suggestion (/wuwei suggest lists them)"] } end
    local ok, why
    if sub == "accept" then ok, why = Proposals.Accept(e) else ok, why = Proposals.Reject(e) end
    if not ok then return { format(L["could not %s: %s"], sub == "accept" and L["apply"] or L["dismiss"], tostring(why)) } end
    return { format(sub == "accept" and L["applied: %s"] or L["dismissed: %s"], Proposals.Text(e)) }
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
