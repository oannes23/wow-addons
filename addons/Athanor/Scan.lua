-- Reads the client: the open profession (skill, cap, known recipes), trainer services (learn levels: not in the
-- client tables, D-003), merchants (which reagents vendors really sell), a craft log to fit the skill-up rate
-- (D-004), and when each character's recipe cooldowns are ready (D-009). Read-only; no protected calls.
local _, ns = ...

local type, pairs, ipairs, next, floor, max, time, format, pcall = type, pairs, ipairs, next, math.floor, math.max, time, string.format, pcall

local Scan = {}
ns.Scan = Scan

Scan.LOG_MAX = 5000
Scan.CAST_GRACE = 10 -- seconds after a cast in which a "ready" read is taken as the client lagging (D-009)

local function Ladder() return ns.LADDER end

-- Parent profession id of a ProfessionInfo (Forever recipes skill a child line, e.g. 2940 under Enchanting 333).
local function ProfOf(info)
  local Ld = Ladder()
  if not (Ld and type(info) == "table") then return nil end
  if Ld.professions[info.professionID] then return info.professionID end
  if Ld.professions[info.parentProfessionID] then return info.parentProfessionID end
  return nil
end

-- Skill of a profession from the character's profession list (GetProfessions / GetProfessionInfo: C globals that the
-- Camelot ProfessionsFrame itself calls). Used for Enchanting's skill while another profession is open.
function Scan.SkillOf(profID)
  if not (GetProfessions and GetProfessionInfo) then return nil end
  for _, idx in ipairs({ GetProfessions() }) do
    if idx then
      local _, _, rank, _, _, _, skillLine = GetProfessionInfo(idx)
      if skillLine == profID and type(rank) == "number" then return rank end
    end
  end
  return nil
end

local learnedCache = {} -- [prof] = { [spell] = true }, refreshed on TRADE_SKILL_LIST_UPDATE

local function RecipeIDs()
  local T = C_TradeSkillUI
  if T.GetAllRecipeIDs then return T.GetAllRecipeIDs() or {} end
  return T.GetFilteredRecipeIDs and T.GetFilteredRecipeIDs() or {}
end

local function RefreshLearned(prof)
  local known = {}
  for _, id in ipairs(RecipeIDs()) do
    local info = C_TradeSkillUI.GetRecipeInfo(id)
    if type(info) == "table" and info.learned then known[id] = true end
  end
  learnedCache[prof] = known
  return known
end

-- Is the profession window showing someone else's recipes: a linked profession, a guild's list, or an NPC's crafting
-- (D-012)? Such a view writes no cooldowns, shopping list or craft log. The four are undocumented C functions (P-009)
-- that Blizzard's own Blizzard_ProfessionsTemplates calls; each is feature-detected, pcalled and secret-tested.
local FOREIGN = { "IsTradeSkillLinked", "IsTradeSkillGuild", "IsTradeSkillGuildMember", "IsNPCCrafting" }
function Scan.Foreign()
  local T = C_TradeSkillUI
  for _, fn in ipairs(FOREIGN) do
    local f = T and T[fn]
    if f then
      local ok, v = pcall(f)
      if ok and not (issecretvalue and issecretvalue(v)) and v == true then return true end
    end
  end
  return false
end

-- The open profession: { prof, skill, max, learned, enchanting, foreign } or nil when no profession window is open.
function Scan.State()
  local T = C_TradeSkillUI
  if not (T and T.GetBaseProfessionInfo) then return nil end
  local child = T.GetChildProfessionInfo and T.GetChildProfessionInfo()
  local base = T.GetBaseProfessionInfo()
  local info = (type(child) == "table" and (child.skillLevel or 0) > 0 and ProfOf(child)) and child or base
  local prof = ProfOf(info) or ProfOf(base)
  if not prof then return nil end
  local learned = learnedCache[prof] or RefreshLearned(prof)
  local enchanting = prof == 333 and info.skillLevel or Scan.SkillOf(333)
  return { prof = prof, skill = info.skillLevel or 0, max = info.maxSkillLevel or 0, learned = learned,
           enchanting = enchanting, name = Ladder().professions[prof], foreign = Scan.Foreign() }
end

-- Where an unlearned recipe comes from, in the game's words (D-018): C_TradeSkillUI.GetRecipeSourceText, what Blizzard's
-- "unlearned recipe" tooltip shows (Blizzard_ProfessionsRecipeSchematicForm.lua:640). Undocumented (P-009): feature-
-- detected, pcalled, secret-tested first (P-017); line breaks folded to " · ". An answer is cached per recipe for the
-- session; a miss is asked again next time (the client may answer only while the recipe's profession is open).
local sourceCache = {}
function Scan.SourceText(spell)
  if type(spell) ~= "number" then return nil end
  if sourceCache[spell] then return sourceCache[spell] end
  local T = C_TradeSkillUI
  local f = T and T.GetRecipeSourceText
  local text
  if f then
    local ok, v = pcall(f, spell)
    if ok and not (issecretvalue and issecretvalue(v)) and type(v) == "string" and v ~= "" then
      text = v:gsub("|n", " · "):gsub("\n", " · ")
    end
  end
  sourceCache[spell] = text
  return text
end

-- Trainer: map each service to a recipe by name within the trainer's profession; keep its learn skill and cost.
function Scan.Trainer()
  local Ld, db = Ladder(), ns.db
  if not (Ld and db and GetNumTrainerServices) then return 0 end
  local byName = {}
  for spell, r in pairs(Ld.recipes) do
    byName[(Ld.professions[r.p] or "") .. "\0" .. r.n] = spell
  end
  local n = 0
  for i = 1, GetNumTrainerServices() or 0 do
    local name, _, _, level = GetTrainerServiceInfo(i)
    local skillName, rank = GetTrainerServiceSkillReq(i)
    local spell = type(name) == "string" and type(skillName) == "string" and byName[skillName .. "\0" .. name]
    if spell then
      local sk = type(rank) == "number" and rank or 0
      db.trainer[spell] = { skill = sk, cost = GetTrainerServiceCost(i), level = level, at = time() }
      local p = Ld.recipes[spell].p
      db.trainerSeen[p] = max(db.trainerSeen[p] or 0, sk) -- this trainer lists recipes up to here (D-003)
      n = n + 1
    end
  end
  return n
end

-- Merchant: every unlimited, plain-money item the ladder knows becomes vendor-priced (per unit).
function Scan.Merchant()
  local Ld, db = Ladder(), ns.db
  if not (Ld and db and GetMerchantNumItems and C_MerchantFrame and C_MerchantFrame.GetItemInfo) then return 0 end
  local n = 0
  for i = 1, GetMerchantNumItems() or 0 do
    local id = GetMerchantItemID(i)
    local info = C_MerchantFrame.GetItemInfo(i)
    if id and Ld.items[id] and type(info) == "table" and type(info.price) == "number" and info.price > 0
        and not info.hasExtendedCost and (info.numAvailable == nil or info.numAvailable < 0) then
      db.vendor[id] = max(1, floor(info.price / max(1, info.stackCount or 1) + 0.5))
      n = n + 1
    end
  end
  return n
end

-- This character's key ("Name-Realm": UnitName("player") .. "-" .. GetNormalizedRealmName(), the key Wuwei matches
-- AthanorDB.shopping.char with), name and realm, or nil when either can't be read. UnitName is
-- SecretWhenUnitNameIdentityRestricted: both are tested with issecretvalue before any use (P-017).
local function Readable(v)
  return not (issecretvalue and issecretvalue(v)) and type(v) == "string" and v ~= ""
end
function Scan.CharKey()
  local ok, name = pcall(UnitName, "player")
  if not (ok and Readable(name)) then return nil end
  local ok2, realm = false, nil
  if GetNormalizedRealmName then ok2, realm = pcall(GetNormalizedRealmName) end
  if not (ok2 and Readable(realm)) then return nil end
  return name .. "-" .. realm, name, realm
end

local function Char()
  local db = ns.db
  local key, name, realm = Scan.CharKey()
  if not (db and key) then return nil end
  local c = db.chars[key]
  if not c then
    c = { name = name, realm = realm, cd = {} }
    db.chars[key] = c
  end
  return c, key
end
Scan.Char = Char

-- Seconds until a recipe's cooldown is ready, from the client: 0 = ready, nil = unreadable; second return: the
-- answer came from a number (a running cooldown or charges), not from a bare nil. GetRecipeCooldown is undocumented
-- (P-009): signature from Blizzard_ProfessionsTemplates (cooldown, isDayCooldown, charges, maxCharges; cooldown nil
-- when ready), secrecy unknown, so it is pcalled and every return is tested for secrets before any comparison.
Scan.numberSeen = false -- GetRecipeCooldown has returned a running cooldown this session (D-009)

function Scan.ReadCooldown(spell)
  local T = C_TradeSkillUI
  if not (T and T.GetRecipeCooldown) then return nil end
  local ok, cd, _, charges, maxCharges = pcall(T.GetRecipeCooldown, spell)
  if not ok then return nil end
  if issecretvalue and (issecretvalue(cd) or issecretvalue(charges) or issecretvalue(maxCharges)) then return nil end
  if type(maxCharges) == "number" and maxCharges > 0 and type(charges) == "number" and charges > 0 then return 0, true end
  if cd == nil then return 0, false end
  if type(cd) ~= "number" then return nil end
  Scan.numberSeen = true
  return max(0, cd), true
end

-- Is the open profession's data loaded (undocumented, P-009; Blizzard_Professions.lua:285 calls it)?
local function TradeSkillReady()
  local f = C_TradeSkillUI and C_TradeSkillUI.IsTradeSkillReady
  if not f then return false end
  local ok, v = pcall(f)
  return ok and not (issecretvalue and issecretvalue(v)) and v == true
end

local castAt = {} -- [spell] = server time this session's cast put it on cooldown

-- Cooldown recipes of the open profession that this character knows: when each is ready, in server time (-1: known,
-- the read failed). A read from a number always counts. A bare "ready" (nil) read may move a stored future time
-- earlier only once the API has shown a running cooldown this session or the profession's data is loaded
-- (IsTradeSkillReady), and never within CAST_GRACE seconds of a cast. Records of this profession's recipes missing from a non-empty `learned` are dropped
-- (unlearned, or another character's list). Returns the number of cooldown recipes read.
function Scan.Cooldowns(prof, learned)
  local Ld = Ladder()
  local c = Char()
  if not (Ld and c and learned) then return 0 end
  if next(learned) then
    for spell in pairs(c.cd) do
      local r = Ld.recipes[spell]
      if r and r.p == prof and not learned[spell] then c.cd[spell] = nil end
    end
  end
  local now, n = GetServerTime(), 0
  local trusted = Scan.numberSeen or TradeSkillReady()
  for spell in pairs(learned) do
    local r = Ld.recipes[spell]
    if r and r.cd and r.p == prof then
      local left, number = Scan.ReadCooldown(spell)
      if left then
        local stored = c.cd[spell] or -1
        local fresh = castAt[spell] and now - castAt[spell] < Scan.CAST_GRACE
        local shortens = stored > now and now + left < stored
        if not shortens or number or (trusted and not fresh) then c.cd[spell] = now + left end
      elseif c.cd[spell] == nil then
        c.cd[spell] = -1
      end
      n = n + 1
    end
  end
  return n
end

-- /athanor cd forget <name>: drop a character's cooldown records (name or Name-Realm, any case). Returns how many.
function Scan.Forget(name)
  local db = ns.db
  if not (db and type(name) == "string" and name ~= "") then return 0 end
  name = name:lower()
  local n = 0
  for key, c in pairs(db.chars) do
    if key:lower() == name or (type(c.name) == "string" and c.name:lower() == name) then
      db.chars[key] = nil
      n = n + 1
    end
  end
  return n
end

-- A cast of a cooldown recipe: it, and every known recipe sharing its category, is ready after the cast spell's
-- cooldown (DB2 SpellCategories; the client read replaces this when the window next updates).
function Scan.CooldownCast(spell)
  local Ld = Ladder()
  local r = Ld and Ld.recipes[spell]
  if not (r and r.cd) then return end
  local s = Scan.State()
  if s and s.foreign then return end -- an NPC's or another player's recipe, not this character's cooldown (D-012)
  local c = Char()
  if not c then return end
  local now = GetServerTime()
  local at = now + r.cd
  castAt[spell], c.cd[spell] = now, at
  if r.cc then
    for other, t in pairs(c.cd) do
      local o = Ld.recipes[other]
      if other ~= spell and o and o.cc == r.cc then
        castAt[other], c.cd[other] = now, max(t, at)
      end
    end
  end
end

-- Craft log (D-004): one line per completed craft, "time spell skillAtBegin skillAtSuccess". Whether a craft gave a
-- point is resolved offline from the next line's skill; the pipeline fits the yellow/green rate from it.
local pending

function Scan.CraftBegin(spell)
  local s = Scan.State()
  if (issecretvalue and issecretvalue(spell)) or type(spell) ~= "number" or not s or s.foreign then pending = nil return end
  pending = { spell = spell, skill = s.skill }
end

function Scan.CraftSucceeded(unit, spell)
  if issecretvalue and (issecretvalue(unit) or issecretvalue(spell)) then return end -- test secrets first (P-017)
  if unit ~= "player" then return end
  if type(spell) == "number" then Scan.CooldownCast(spell) end
  if not pending or spell ~= pending.spell then return end
  local s = Scan.State()
  local log = ns.db.log
  log[#log + 1] = format("%d %d %d %d", time(), spell, pending.skill, s and s.skill or -1)
  if #log > Scan.LOG_MAX then table.remove(log, 1) end
  if s then pending.skill = s.skill end -- "Create All": the next cast starts from here
end

function Scan.Init()
  if Scan.frame then return end
  local f = CreateFrame("Frame")
  Scan.frame = f
  for _, e in ipairs({ "TRADE_SKILL_LIST_UPDATE", "SKILL_LINES_CHANGED", "TRAINER_SHOW", "TRAINER_UPDATE",
                       "MERCHANT_SHOW", "MERCHANT_UPDATE", "TRADE_SKILL_CRAFT_BEGIN" }) do
    f:RegisterEvent(e)
  end
  f:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player") -- only our own casts (crafts), not the whole group
  f:SetScript("OnEvent", function(_, event, a1, _, a3)
    if event == "TRADE_SKILL_LIST_UPDATE" or event == "SKILL_LINES_CHANGED" then
      for k in pairs(learnedCache) do learnedCache[k] = nil end
      local s = Scan.State()
      if s and not s.foreign then
        Scan.Cooldowns(s.prof, s.learned)
        if ns.Panel then ns.Panel.Remember(s) end
      end
      if ns.Panel then ns.Panel.Refresh() end
    elseif event == "TRAINER_SHOW" or event == "TRAINER_UPDATE" then
      Scan.Trainer()
    elseif event == "MERCHANT_SHOW" or event == "MERCHANT_UPDATE" then
      Scan.Merchant()
    elseif event == "TRADE_SKILL_CRAFT_BEGIN" then
      Scan.CraftBegin(a1)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
      Scan.CraftSucceeded(a1, a3)
    end
  end)
end
