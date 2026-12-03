-- Mail log (SPEC D-104): letters this character sends and gold it takes from players' letters, as ledger rows, so the
-- pipeline can follow the money flow between the bank alts (sale gold piles up at Blackwater, buys happen at the Horde
-- AH) and total the postage. A row names the other end by role only: bank:114 / bank:117 / bank / main / other.
--
-- Role map: each character with Wuwei writes its own name at login, WuweiDB.names[GUID] = "Name Surname"
-- (UnitName("player"): name and, on Forever, surname). With WuweiDB.roles (D-081) and WuweiDB.charHouse (D-098) a
-- typed or shown name resolves to a role. Names stay in the SavedVariables (like WuweiDB.partners, D-086); no ledger
-- row carries one and the pipeline never reads `names`.
--
-- Sent: a SendMail post-hook snapshots the send (money, COD, postage, attachments, the recipient's role); the row is
-- written on MAIL_SEND_SUCCESS within SEND_TIMEOUT (a money mail may wait on Blizzard's secure-transfer confirm).
-- MAIL_FAILED, SECURE_TRANSFER_CANCEL, a newer send or the timeout drop it: a failed send is never logged.
-- Taken: TakeInboxMoney / AutoLootMailItem post-hooks read that mail's header before the server answers and queue the
-- take; PLAYER_MONEY writes the row when the purse rises by exactly the queued money. AH invoices and system mail are
-- queued as ignored, so their money is consumed without a row (D-048 records invoices).
--
-- Never calls SendMail, TakeInboxMoney, AutoLootMailItem or any C_SecureTransfer function: post-hooks and getters only.
-- Writes WuweiDB.names and WuweiDB.ledger rows.
local _, ns = ...

local type, pairs, ipairs, pcall, tostring, floor = type, pairs, ipairs, pcall, tostring, math.floor
local hooksecurefunc = hooksecurefunc

local MailLog = {}
ns.MailLog = MailLog

MailLog.SEND_TIMEOUT = 120 -- s from SendMail to MAIL_SEND_SUCCESS (the stranger confirm has a 3 s timer of its own)
MailLog.TAKE_TIMEOUT = 120 -- s from a take to the purse rise
MailLog.ATTACH_MAX = 12    -- fallback for ATTACHMENTS_MAX_SEND (Blizzard_MailFrame/MailFrame.lua:4)
MailLog.QUEUE_MAX = 50

local pendingSend -- { at, money, cod, postage, attach, units, toRole }
local takes = {}  -- queued takes, oldest first: { at, money, fromRole, returned, ignore }
local purse       -- GetMoney() at the last read

local function Num(v)
  if issecretvalue and issecretvalue(v) then return nil end
  if type(v) ~= "number" or v ~= v or v < 0 or v >= 2 ^ 53 then return nil end
  return v
end

local function Str(v)
  if issecretvalue and issecretvalue(v) then return nil end
  return type(v) == "string" and v ~= "" and v or nil
end

local function Call(fn, ...)
  if type(fn) ~= "function" then return false end
  return pcall(fn, ...)
end

local function Money()
  local ok, m = Call(GetMoney)
  return ok and Num(m) or nil
end

----------------------------------------------------------------------------------------------------
-- Names and roles
----------------------------------------------------------------------------------------------------
-- "Name  Surname-Realm" -> "name surname"; nil for anything unusable.
function MailLog.Norm(name)
  name = Str(name)
  if not name then return nil end
  name = name:gsub("%-.*$", ""):gsub("%s+", " "):match("^ ?(.-) ?$"):lower()
  return name ~= "" and name or nil
end

local function Names()
  local db = ns.db
  if type(db) ~= "table" then return nil end
  if type(db.names) ~= "table" then db.names = {} end
  return db.names
end

-- Login: this character's own "Name Surname" under its GUID (secret or empty reads record nothing).
function MailLog.NoteSelf()
  local t, g = Names(), ns.Role and ns.Role.GUID()
  if not (t and g) then return nil end
  local ok, name, surname = Call(UnitName, "player")
  name = ok and Str(name) or nil
  if not name then return nil end
  surname = Str(surname)
  local full = surname and (name .. " " .. surname) or name
  t[g] = full
  return full
end

-- GUID of an own character by name, or nil. A bare first name matches only one own character with that first name.
function MailLog.GUIDOf(name)
  local n = MailLog.Norm(name)
  local t = ns.db and type(ns.db.names) == "table" and ns.db.names
  if not (n and t) then return nil end
  local first, hits = nil, 0
  for g, full in pairs(t) do
    local f = MailLog.Norm(full)
    if f == n then return g end
    if f and not n:find(" ", 1, true) and f:match("^(%S+)") == n then first, hits = g, hits + 1 end
  end
  return hits == 1 and first or nil
end

-- "bank:114" | "bank:117" | "bank" | "main" | "other"
function MailLog.RoleOf(name)
  local g = MailLog.GUIDOf(name)
  if not g then return "other" end
  local db = ns.db
  if type(db.roles) == "table" and db.roles[g] == "bank" then
    local h = type(db.charHouse) == "table" and Num(db.charHouse[g])
    if not h then
      local inv = type(db.inventory) == "table" and type(db.inventory.chars) == "table" and db.inventory.chars[g]
      h = type(inv) == "table" and Num(inv.house) or nil
    end
    return h and ("bank:" .. h) or "bank"
  end
  return "main"
end

----------------------------------------------------------------------------------------------------
-- Sent
----------------------------------------------------------------------------------------------------
-- "id:n;id:n" (attachments merged by item id, in slot order), units; nil, 0 without items.
local function Attachments()
  local max = Num(ATTACHMENTS_MAX_SEND) or MailLog.ATTACH_MAX
  local order, count = {}, {}
  for i = 1, max do
    local okh, has = Call(HasSendMailItem, i)
    if okh and has then
      local ok, _, id, _, n = Call(GetSendMailItem, i)
      id, n = ok and Num(id) or nil, ok and Num(n) or nil
      if id and id > 0 then
        n = (n and n > 0) and n or 1
        if not count[id] then order[#order + 1] = id count[id] = 0 end
        count[id] = count[id] + n
      end
    end
  end
  local parts, units = {}, 0
  for _, id in ipairs(order) do parts[#parts + 1] = id .. ":" .. count[id] units = units + count[id] end
  return #parts > 0 and table.concat(parts, ";") or nil, units
end

-- SendMail post-hook: what is being sent, now (MAIL_SEND_SUCCESS clears the send frame).
function MailLog.OnSend(recipient)
  if not ns.db then return end
  local okm, money = Call(GetSendMailMoney)
  local okc, cod = Call(GetSendMailCOD)
  local okp, price = Call(GetSendMailPrice)
  local attach, units = Attachments()
  money = okm and Num(money) or 0
  -- D-108: GetSendMailPrice is the letter's whole cost, postage plus the gold attached (Blizzard's MailFrame checks it
  -- against GetMoney); the postage is the difference.
  local postage = okp and Num(price) or nil
  if postage then postage = math.max(0, postage - money) end
  pendingSend = { at = GetTime(), money = money, cod = okc and Num(cod) or 0,
    postage = postage, attach = attach, units = units, toRole = MailLog.RoleOf(recipient) }
end

function MailLog.OnSendSuccess()
  local p = pendingSend
  pendingSend = nil
  if not p or GetTime() - p.at > MailLog.SEND_TIMEOUT then return nil end
  return ns.Ledger.AddMoney("mail", { money = p.money, cod = p.cod > 0 and p.cod or nil, postage = p.postage,
    attach = p.attach, units = p.units, toRole = p.toRole, src = "MAIL_SEND_SUCCESS" })
end

function MailLog.OnSendFailed() pendingSend = nil end

----------------------------------------------------------------------------------------------------
-- Taken
----------------------------------------------------------------------------------------------------
-- An AH mail (invoice or the D-048 subject patterns) or system mail (no reply, not a letter that came back).
local function IsSystem(i, subject, wasReturned, canReply)
  local ok, invoiceType = Call(GetInboxInvoiceInfo, i)
  if ok and Str(invoiceType) then return true end
  subject = Str(subject)
  if subject and ns.Mail and ns.Mail.Subjects then
    for _, pat in pairs(ns.Mail.Subjects()) do
      if pat and subject:match(pat) then return true end
    end
  end
  return canReply == false and not wasReturned
end

-- TakeInboxMoney / AutoLootMailItem post-hook: queue the take of mail i (read before the server answers).
function MailLog.OnTake(i)
  if not ns.db or type(i) ~= "number" then return end
  local ok, _, _, sender, subject, money, _, _, _, _, wasReturned, _, canReply = Call(GetInboxHeaderInfo, i)
  money = ok and Num(money) or nil
  if not money or money <= 0 then return end
  if #takes == 0 then purse = Money() end
  local returned = wasReturned and true or nil
  local t = { at = GetTime(), money = money, returned = returned }
  if IsSystem(i, subject, wasReturned, canReply) then
    t.ignore = true
  else
    t.fromRole = MailLog.RoleOf(sender)
  end
  takes[#takes + 1] = t
  while #takes > MailLog.QUEUE_MAX do table.remove(takes, 1) end
end

local function Expire(now)
  local keep = {}
  for _, t in ipairs(takes) do if now - t.at <= MailLog.TAKE_TIMEOUT then keep[#keep + 1] = t end end
  takes = keep
end

-- PLAYER_MONEY: a rise equal to one queued take, else to the oldest run of them, writes their rows.
function MailLog.OnMoney()
  local m = Money()
  if not m then return {} end
  local prev = purse
  purse = m
  Expire(GetTime())
  local out = {}
  if not prev or #takes == 0 then return out end
  local rise = m - prev
  if rise <= 0 then return out end
  local hit
  for k, t in ipairs(takes) do if t.money == rise then hit = { k } break end end
  if not hit then
    local sum = 0
    for k, t in ipairs(takes) do
      sum = sum + t.money
      if sum == rise then hit = {} for j = 1, k do hit[j] = j end break end
      if sum > rise then break end
    end
  end
  if not hit then return out end
  local landed = {}
  for x = #hit, 1, -1 do table.insert(landed, 1, table.remove(takes, hit[x])) end
  for _, t in ipairs(landed) do -- oldest first, so the ledger stays chronological
    if not t.ignore then
      out[#out + 1] = ns.Ledger.AddMoney("mail_in", { money = t.money, fromRole = t.fromRole, returned = t.returned,
        src = "PLAYER_MONEY" })
    end
  end
  return out
end

-- SECURE_TRANSFER_CANCEL: the confirm was refused (a send or a stranger's money take); drop both kinds of context.
function MailLog.OnCancel()
  if pendingSend then pendingSend = nil return end
  if #takes > 0 then table.remove(takes) end
end

----------------------------------------------------------------------------------------------------
-- Events and hooks
----------------------------------------------------------------------------------------------------
local H = {}
function H.PLAYER_ENTERING_WORLD() MailLog.NoteSelf() end
function H.MAIL_SEND_SUCCESS() MailLog.OnSendSuccess() end
function H.MAIL_FAILED() MailLog.OnSendFailed() end
function H.SECURE_TRANSFER_CANCEL() MailLog.OnCancel() end
function H.PLAYER_MONEY() MailLog.OnMoney() end

function MailLog.Init()
  if MailLog.frame or not CreateFrame then return end
  local f = CreateFrame("Frame")
  for name in pairs(H) do f:RegisterEvent(name) end
  f:SetScript("OnEvent", function(_, event, ...)
    if ns.db and H[event] then
      local ok, err = pcall(H[event], ...)
      if not ok then MailLog.lastError = tostring(err) end
    end
  end)
  local function guard(fn) return function(...) if ns.db then pcall(fn, ...) end end end
  for name, fn in pairs({ SendMail = MailLog.OnSend, TakeInboxMoney = MailLog.OnTake, AutoLootMailItem = MailLog.OnTake }) do
    if type(_G[name]) == "function" then pcall(hooksecurefunc, name, guard(fn)) end
  end
  MailLog.frame = f
end

-- Test seam
function MailLog.Reset() pendingSend, takes, purse = nil, {}, nil end
function MailLog.Pending() return pendingSend, takes end

MailLog.Init()
