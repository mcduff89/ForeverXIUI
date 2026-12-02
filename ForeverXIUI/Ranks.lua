-- Spell ranks: after you train a higher rank, every action button that still
-- has a lower rank of that spell gets the new one. Forever doesn't do this
-- itself. Changing action buttons isn't allowed in combat, so the swap waits
-- for combat to end (ns.AfterCombat), and it never runs while something is on
-- your cursor. Buttons you want to keep at a low rank on purpose: hover one
-- and type /fxiui ranks keep (that exact rank is then left alone everywhere).
--
-- Unverified on Forever: whether the spellbook lists every rank, and whether
-- C_Spell.GetSpellSubtext says "Rank N". /fxiui ranks check prints what the
-- game reports, so it can be fixed from that if a swap doesn't happen.
local _, ns = ...

local M = ns.AddModule("Ranks")

local failed = {}     -- [slot..":"..oldID] = true: tried once, the game kept the old one
local pending         -- a scan is waiting on a timer
local retries = 0

local function DB() return ns.db and ns.db.ranks end

local function SpellName(id)
  if C_Spell and C_Spell.GetSpellName then
    local ok, n = pcall(C_Spell.GetSpellName, id)
    if ok and ns.Readable(n) then return n end
  end
  if GetSpellInfo then
    local ok, n = pcall(GetSpellInfo, id)
    if ok and ns.Readable(n) then return n end
  end
end

local function RankNumber(text)
  if type(text) ~= "string" or text == "" then return nil end
  return tonumber(text:match("(%d+)"))
end

local function SubText(id)
  if C_Spell and C_Spell.GetSpellSubtext then
    local ok, s = pcall(C_Spell.GetSpellSubtext, id)
    if ok and ns.Readable(s) then return s end
  end
  if GetSpellSubtext then
    local ok, s = pcall(GetSpellSubtext, id)
    if ok and ns.Readable(s) then return s end
  end
end

local function RankOf(id) return RankNumber(SubText(id)) end

---------------------------------------------------------------------------
-- The spellbook: every learned, active spell, and the highest rank of each.
---------------------------------------------------------------------------
-- Calls fn(index, bank, spellID, name, subName) for each learned spell.
local function EachBookSpell(fn)
  if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines and C_SpellBook.GetSpellBookItemInfo then
    local bank = (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0
    local SPELL = Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.Spell
    for line = 1, C_SpellBook.GetNumSpellBookSkillLines() or 0 do
      local info = C_SpellBook.GetSpellBookSkillLineInfo(line)
      if info and not info.shouldHide then
        local first = (info.itemIndexOffset or 0) + 1
        for i = first, first + (info.numSpellBookItems or 0) - 1 do
          local ok, item = pcall(C_SpellBook.GetSpellBookItemInfo, i, bank)
          if ok and item and item.spellID and not item.isPassive and not item.isOffSpec
            and (SPELL == nil or item.itemType == SPELL) then
            fn(i, bank, item.spellID, item.name, item.subName)
          end
        end
      end
    end
    return
  end
  -- Classic-style spellbook, in case Forever still has it.
  if GetNumSpellTabs and GetSpellTabInfo and GetSpellBookItemName then
    local book = BOOKTYPE_SPELL or "spell"
    for tab = 1, GetNumSpellTabs() do
      local _, _, offset, count = GetSpellTabInfo(tab)
      for i = offset + 1, offset + count do
        local name, sub, id = GetSpellBookItemName(i, book)
        if id and not (IsPassiveSpell and IsPassiveSpell(i, book)) then
          fn(i, book, id, name, sub)
        end
      end
    end
  end
end

-- best[name] = { id, rank, index, bank }; inBook[id] = that spell's entry.
local function ReadBook()
  local best, inBook = {}, {}
  EachBookSpell(function(index, bank, id, name, sub)
    name = name or SpellName(id)
    if not name then return end
    local entry = { id = id, rank = RankNumber(sub) or RankOf(id), index = index, bank = bank }
    inBook[id] = entry
    local b = best[name]
    if not b then
      best[name] = entry
    elseif entry.rank and b.rank then
      if entry.rank > b.rank then best[name] = entry end
    elseif index > b.index then
      best[name] = entry    -- no rank text: later in the book is the newer rank
    end
  end)
  return best, inBook
end

-- The rank to put on this button instead, or nil to leave it.
local function Upgrade(id, best, inBook)
  local name = SpellName(id)
  local b = name and best[name]
  if not b or b.id == id then return nil end
  local keep = DB() and DB().keep
  if keep and keep[id] then return nil end
  local cur = inBook[id]
  local curRank = (cur and cur.rank) or RankOf(id)
  if curRank and b.rank then
    if b.rank > curRank then return b, name, curRank end
    return nil
  end
  if cur and b.index > cur.index then return b, name, curRank end
  return nil   -- can't tell which is higher: leave it alone
end

---------------------------------------------------------------------------
-- Swapping
---------------------------------------------------------------------------
local MAX_SLOT = 180

local function PickUp(b)
  if C_SpellBook and C_SpellBook.PickupSpellBookItem and type(b.bank) == "number" then
    pcall(C_SpellBook.PickupSpellBookItem, b.index, b.bank)
  elseif PickupSpellBookItem then
    pcall(PickupSpellBookItem, b.index, b.bank)
  end
  if GetCursorInfo() then return true end
  local fn = (C_Spell and C_Spell.PickupSpell) or PickupSpell
  if fn then pcall(fn, b.id) end
  return GetCursorInfo() ~= nil
end

local function Swap(slot, oldID, b)
  if not PickUp(b) then return false end
  PlaceAction(slot)
  ClearCursor()
  local kind, newID = GetActionInfo(slot)
  return kind == "spell" and newID ~= oldID
end

local function Plural(n, one, many) return n == 1 and one or many end

-- verbose: also say when there was nothing to do (the "Update now" button).
function M.Run(verbose)
  local db = DB()
  if not db then return end
  if not verbose and not db.enabled then return end
  if InCombatLockdown() then
    ns.AfterCombat("ranks", function() M.Run(verbose) end)
    if verbose then ns.Print("spell ranks: will update when combat ends.") end
    return
  end
  if GetCursorInfo() then
    -- Something is on the cursor (you're dragging a spell). Try again shortly.
    retries = retries + 1
    if retries <= 10 then C_Timer.After(2, function() M.Run(verbose) end) end
    return
  end
  retries = 0

  local best, inBook = ReadBook()
  local done, total, broke = {}, 0, 0
  for slot = 1, MAX_SLOT do
    if HasAction(slot) then
      local kind, id = GetActionInfo(slot)
      if kind == "spell" and type(id) == "number" and not failed[slot .. ":" .. id] then
        local b, name, curRank = Upgrade(id, best, inBook)
        if b then
          if Swap(slot, id, b) then
            local d = done[name] or { from = curRank, to = b.rank, n = 0 }
            d.n = d.n + 1
            done[name] = d
            total = total + 1
          else
            failed[slot .. ":" .. id] = true
            broke = broke + 1
          end
        end
      end
    end
  end

  if db.chat or verbose then
    for name, d in pairs(done) do
      local what = (d.from and d.to) and ("Rank %d to Rank %d"):format(d.from, d.to) or "new rank"
      ns.Print("%s: %s on %d %s.", name, what, d.n, Plural(d.n, "button", "buttons"))
    end
  end
  if broke > 0 then
    ns.Print("spell ranks: the game kept the old rank on %d %s. Type /fxiui ranks check and send the output to get it fixed.",
      broke, Plural(broke, "button", "buttons"))
  elseif verbose and total == 0 then
    ns.Print("spell ranks: every button already has your highest rank.")
  end
end

-- SPELLS_CHANGED comes in bursts at the trainer: wait a moment, scan once.
local function Soon()
  if pending then return end
  pending = true
  C_Timer.After(1, function()
    pending = nil
    M.Run(false)
  end)
end

---------------------------------------------------------------------------
-- /fxiui ranks keep: the button under the mouse keeps its exact rank.
---------------------------------------------------------------------------
local function ButtonUnderMouse()
  local f
  if GetMouseFoci then
    local list = GetMouseFoci()
    f = list and list[1]
  elseif GetMouseFocus then
    f = GetMouseFocus()
  end
  for _ = 1, 3 do
    if not f then return nil end
    local slot = f.action
    if type(slot) ~= "number" and f.GetAttribute then
      local ok, a = pcall(f.GetAttribute, f, "action")
      if ok then slot = tonumber(a) end
    end
    if type(slot) == "number" and slot > 0 then return slot end
    f = f.GetParent and f:GetParent()
  end
end

function M.ToggleKeep()
  local slot = ButtonUnderMouse()
  if not slot then
    ns.Print("put the mouse over an action button, then type /fxiui ranks keep.")
    return
  end
  local kind, id = GetActionInfo(slot)
  if kind ~= "spell" or type(id) ~= "number" then
    ns.Print("that button has no spell on it.")
    return
  end
  local keep = DB().keep
  local name = SpellName(id) or ("spell " .. id)
  local rank = RankOf(id)
  local label = rank and ("%s Rank %d"):format(name, rank) or name
  if keep[id] then
    keep[id] = nil
    ns.Print("%s will be swapped for new ranks again.", label)
  else
    keep[id] = true
    ns.Print("%s stays at this rank on every button. Same command again to undo.", label)
  end
end

---------------------------------------------------------------------------
-- /fxiui ranks check: what the game reports, for fixing this on Forever.
---------------------------------------------------------------------------
function M.Report()
  local best, inBook = ReadBook()
  local out, n = {}, 0
  for _ in pairs(inBook) do n = n + 1 end
  out[#out + 1] = ("ForeverXIUI %s spell ranks check, %d learned spells in the book"):format(ns.version, n)
  out[#out + 1] = ("API: C_SpellBook %s, GetSpellSubtext %s"):format(
    tostring(C_SpellBook ~= nil), tostring(C_Spell ~= nil and C_Spell.GetSpellSubtext ~= nil))
  out[#out + 1] = "Highest rank per spell (id, rank):"
  local names = {}
  for name in pairs(best) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do
    local b = best[name]
    out[#out + 1] = ("  %s %d %s"):format(name, b.id, b.rank and ("R" .. b.rank) or "R?")
  end
  out[#out + 1] = "Buttons with a spell (slot, spell, id, subtext):"
  for slot = 1, MAX_SLOT do
    if HasAction(slot) then
      local kind, id = GetActionInfo(slot)
      if kind == "spell" and type(id) == "number" then
        local b = Upgrade(id, best, inBook)
        out[#out + 1] = ("  %d %s %d \"%s\"%s%s%s%s"):format(slot, SpellName(id) or "?", id, SubText(id) or "nil",
          inBook[id] and " in book" or " not in book",
          b and (" -> " .. b.id) or "",
          DB().keep[id] and " (kept)" or "",
          failed[slot .. ":" .. id] and " (failed)" or "")
      end
    end
  end
  if ns.ShowCopy then
    ns.ShowCopy("Spell ranks check", out)
  else
    for _, l in ipairs(out) do ns.Print(l) end
  end
end

function M:Init()
  local f = CreateFrame("Frame")
  for _, ev in ipairs({ "SPELLS_CHANGED", "LEARNED_SPELL_IN_SKILL_LINE", "LEARNED_SPELL_IN_TAB" }) do
    pcall(f.RegisterEvent, f, ev)   -- not every event exists on every client
  end
  f:SetScript("OnEvent", function(_, event)
    if event ~= "SPELLS_CHANGED" then wipe(failed) end   -- a new spell: worth trying again
    Soon()
  end)
  -- Catch ranks trained before this was installed (or on another bar set).
  C_Timer.After(3, function() M.Run(false) end)
end

---------------------------------------------------------------------------
-- Ready-made macros: "#showtooltip /startattack /cast <spell>" for your
-- class's attack spells, so casting one also starts auto attack. Made per
-- character (in /macro's character tab) on login or /reload, out of combat,
-- and only for spells you know. Our macros start with "+" so your own are
-- never touched. They're real saved macros (the game keeps them, addon or
-- not); we only make missing ones once and update ours if this list changes.
-- "Make now" (/fxiui macros) brings back deleted ones and resets edited ones. No rank in the macro, so it always casts your highest rank.
---------------------------------------------------------------------------
local Mac = ns.AddModule("Macros")

local ATTACKS = {
  -- Every offensive Shaman spell, including later ones and the ones only
  -- some versions have; a macro is only made once you know the spell.
  SHAMAN = { "Lightning Bolt", "Earth Shock", "Flame Shock", "Frost Shock", "Chain Lightning",
    "Stormstrike", "Fire Nova", "Purge", "Lava Lash", "Lava Burst", "Primal Strike" },
  WARRIOR = { "Heroic Strike", "Rend", "Sunder Armor" },
  -- Ret and Prot (Forever): Holy Strike is baseline at 6; Crusader Strike
  -- isn't on any Forever guide yet (made only if the game knows it).
  -- Judgement has its own utility macro below.
  PALADIN = { "Holy Strike", "Crusader Strike", "Exorcism", "Holy Wrath", "Hammer of Wrath",
    "Consecration", "Holy Shield", "Swift Judgement" },
  HUNTER = { "Raptor Strike", "Wing Clip" },
  ROGUE = { "Sinister Strike", "Eviscerate" },
  DRUID = { "Wrath", "Moonfire" },
}

local function Known(name)
  local id
  if C_Spell and C_Spell.GetSpellInfo then
    local info = C_Spell.GetSpellInfo(name)
    id = info and info.spellID
  elseif GetSpellInfo then
    id = select(7, GetSpellInfo(name))
  end
  if id then
    if IsPlayerSpell and IsPlayerSpell(id) then return true end
    if IsSpellKnown and IsSpellKnown(id) then return true end
    if not IsPlayerSpell and not IsSpellKnown then return true end
  end
  -- A name can map to another spell with the same name (an NPC version,
  -- another rank), so look for it in your spellbook as well.
  local book = C_SpellBook
  local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player
  if book and book.GetNumSpellBookSkillLines and book.GetSpellBookSkillLineInfo and book.GetSpellBookItemName and bank then
    for line = 1, book.GetNumSpellBookSkillLines() do
      local info = book.GetSpellBookSkillLineInfo(line)
      if info and not info.shouldHide then
        for i = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
          if book.GetSpellBookItemName(i, bank) == name then return true end
        end
      end
    end
  end
  return false
end

local function Body(spell) return "#showtooltip\n/startattack\n/cast " .. spell end

-- Helpful-spell targets: Alt = you, then your mouseover friend, then your
-- friendly target, else you. mod ("shift") puts it behind a modifier.
local function Help(spell, mod)
  local p = mod and ("mod:" .. mod .. ",") or ""
  return "[" .. p .. "mod:alt,@player][" .. p .. "@mouseover,help,nodead][" .. p .. "help,nodead][" .. p .. "@player] " .. spell
end

-- Protection paladin? (spec 2 on the Mainline API). Unverified on Forever:
-- /dump GetSpecialization() should print 2 as Prot. Bodies are rebuilt when
-- you change spec.
local function PalTank()
  local get = GetSpecialization or (C_SpecializationInfo and C_SpecializationInfo.GetSpecialization)
  local ok, spec = pcall(function() return get and get() end)
  return ok and spec == 2
end

-- Utility macros: name, the spell they need (nil = always), and the text
-- (a function, so it can pick the best spell you have when it runs).
-- These take the place of the plain "+Spell" macro of the same name.
-- Conjured water and food, best first (vanilla names, unverified on Forever).
local MAGE_WATER = { "Conjured Crystal Water", "Conjured Sparkling Water", "Conjured Mineral Water",
  "Conjured Spring Water", "Conjured Purified Water", "Conjured Fresh Water", "Conjured Water" }
local MAGE_FOOD = { "Conjured Cinnamon Roll", "Conjured Sweet Roll", "Conjured Sourdough",
  "Conjured Pumpernickel", "Conjured Rye", "Conjured Bread", "Conjured Muffin" }

local UTILITY = {
  SHAMAN = {
    { name = "+Interrupt", needs = "Earth Shock", body = function()
      local s = Known("Wind Shear") and "Wind Shear" or "Earth Shock"
      return "#showtooltip " .. s .. "\n/cast [@focus,exists,harm,nodead] " .. s .. "; " .. s
    end },
    { name = "+Purge", needs = "Purge", body = function()
      return "#showtooltip Purge\n/cast [@mouseover,exists,harm,nodead] Purge; Purge"
    end },
    { name = "+Ankh", body = function()
      return "#showtooltip item:17030\n/run local n=(C_Item and C_Item.GetItemCount or GetItemCount)(17030) print(\"Ankhs: \"..n)"
    end },
  },  -- Mage (Arcane bars in guides/mage-macros.md): Ctrl = mouseover, no Shift
  -- (Shift+key is its own binding). No /startattack: a caster gains nothing
  -- from swinging its staff.
  MAGE = {
    { name = "+Counterspell", needs = "Counterspell", body = function()
      return "#showtooltip Counterspell\n/stopcasting\n/cast [mod:ctrl,@mouseover,harm,nodead][] Counterspell"
    end },
    { name = "+Blink", needs = "Blink", body = function()
      return "#showtooltip Blink\n/stopcasting\n/cast Blink"
    end },
    { name = "+Polymorph", needs = "Polymorph", body = function()
      return "#showtooltip Polymorph\n/cast [mod:ctrl,@mouseover,harm,nodead][] Polymorph"
    end },
    { name = "+Decurse", needs = { "Remove Lesser Curse", "Remove Curse" }, body = function()
      local s = Known("Remove Lesser Curse") and "Remove Lesser Curse" or "Remove Curse"
      return "#showtooltip " .. s .. "\n/cast [@mouseover,help,nodead][help,nodead][@player] " .. s
    end },
    { name = "+Blizzard", needs = "Blizzard", body = function()
      return "#showtooltip Blizzard\n/cast [@cursor] Blizzard"
    end },
    { name = "+Flamestrike", needs = "Flamestrike", body = function()
      return "#showtooltip Flamestrike\n/cast [@cursor] Flamestrike"
    end },
    { name = "+Ice Block", needs = "Ice Block", body = function()
      return "#showtooltip Ice Block\n/cancelaura [mod:ctrl] Ice Block\n/cast [nomod] Ice Block"
    end },
    { name = "+Conjure", needs = "Conjure Water", body = function()
      if not Known("Conjure Food") then return "#showtooltip Conjure Water\n/cast Conjure Water" end
      return "#showtooltip\n/cast [mod:ctrl] Conjure Food; Conjure Water"
    end },
    { name = "+Eat + Drink", needs = "Conjure Water", body = function()
      local function best(list)
        local count = C_Item and C_Item.GetItemCount or GetItemCount
        for _, n in ipairs(list) do
          local ok, c = pcall(count, n)
          if ok and c and c > 0 then return n end
        end
      end
      local w = best(MAGE_WATER) or "Conjured Water"
      local f = best(MAGE_FOOD) or "Conjured Muffin"
      return "#showtooltip " .. w .. "\n/use [nocombat] " .. w .. "\n/use [nocombat] " .. f
    end },
    { name = "+Mana Gem", needs = { "Conjure Mana Agate", "Conjure Mana Jade", "Conjure Mana Citrine", "Conjure Mana Ruby" }, body = function()
      return "#showtooltip\n/use Mana Ruby\n/use Mana Citrine\n/use Mana Jade\n/use Mana Agate"
    end },
    { name = "+Arcane Int", needs = "Arcane Intellect", body = function()
      return "#showtooltip Arcane Intellect\n/cast [mod:ctrl,@mouseover,help,nodead][help,nodead][@player] Arcane Intellect"
    end },
    { name = "+Slow Fall", needs = "Slow Fall", body = function()
      return "#showtooltip Slow Fall\n/cast [mod:ctrl,@mouseover,help,nodead][help,nodead][@player] Slow Fall"
    end },
    { name = "+Wand", needs = "Shoot", body = function()
      -- Your wand instead of /startattack. "!" means pressing it again never
      -- turns the wand off. On its own key: after a spell in the same macro
      -- the global cooldown would block it.
      return "#showtooltip Shoot\n/cast [mod:ctrl,@mouseover,harm,nodead][] !Shoot"
    end },
    { name = "+Set Focus", body = function()
      return "/focus [@mouseover,harm,nodead][]"
    end },
    { name = "+PoM Blast", needs = "Presence of Mind", body = function()
      if not Known("Arcane Blast") then return "#showtooltip Presence of Mind\n/cast Presence of Mind" end
      return "#showtooltip Presence of Mind\n/cast Presence of Mind\n/cast Arcane Blast"
    end },
    { name = "+Arcane Power", needs = "Arcane Power", body = function()
      return "#showtooltip Arcane Power\n/use 13\n/cast Arcane Power"
    end },
  },
  PALADIN = {
    -- Ctrl = your mouseover enemy, Shift/Ctrl pick a second spell, and Alt
    -- (or a mouseover friend, then your friendly target) aims helpful ones.
    { name = "+Judgement", needs = "Judgement", body = function()
      return "#showtooltip Judgement\n/startattack [nomod:ctrl]\n/cast [mod:ctrl,@mouseover,harm,nodead][] Judgement"
    end },
    { name = "+Seal", needs = "Seal of Righteousness", body = function()
      -- Plain = your main seal: Seal of Fury as Protection, else Seal of
      -- Command, else Seal of Righteousness. Shift = Seal of the Crusader
      -- (pre-pull), Ctrl = Seal of Righteousness (Unsealed Wrath swap).
      local main = "Seal of Righteousness"
      if PalTank() and Known("Seal of Fury") then main = "Seal of Fury"
      elseif Known("Seal of Command") then main = "Seal of Command" end
      local t = {}
      if Known("Seal of the Crusader") then t[#t + 1] = "[mod:shift] Seal of the Crusader" end
      if main ~= "Seal of Righteousness" then t[#t + 1] = "[mod:ctrl] Seal of Righteousness" end
      t[#t + 1] = main
      return "#showtooltip\n/cast " .. table.concat(t, "; ")
    end },
    { name = "+Heal", needs = "Holy Light", body = function()
      if Known("Flash of Light") then
        return "#showtooltip\n/cast " .. Help("Holy Light", "shift") .. "; " .. Help("Flash of Light")
      end
      return "#showtooltip Holy Light\n/cast " .. Help("Holy Light")
    end },
    { name = "+Lay on Hands", needs = "Lay on Hands", body = function()
      return "#showtooltip Lay on Hands\n/cast " .. Help("Lay on Hands")
    end },
    { name = "+Blessing", needs = "Blessing of Might", body = function()
      -- Plain = Might (Ret) or Kings as Protection; Shift = the other one
      -- (Wisdom before Kings is trained at 20).
      local alt = Known("Blessing of Kings") and "Blessing of Kings" or (Known("Blessing of Wisdom") and "Blessing of Wisdom")
      local main = "Blessing of Might"
      if PalTank() and alt then main, alt = alt, main end
      if not alt then return "#showtooltip\n/cast " .. Help(main) end
      return "#showtooltip\n/cast " .. Help(alt, "shift") .. "; " .. Help(main)
    end },
    { name = "+Cleanse", needs = "Purify", body = function()
      local s = Known("Cleanse") and "Cleanse" or "Purify"
      return "#showtooltip " .. s .. "\n/cast " .. Help(s)
    end },
    { name = "+Freedom/BoP", needs = "Blessing of Protection", body = function()
      -- Plain = Blessing of Freedom (once known), Shift = Blessing of Protection.
      if not Known("Blessing of Freedom") then
        return "#showtooltip Blessing of Protection\n/cast " .. Help("Blessing of Protection")
      end
      return "#showtooltip\n/cast " .. Help("Blessing of Protection", "shift") .. "; " .. Help("Blessing of Freedom")
    end },
    { name = "+Stun", needs = "Hammer of Justice", body = function()
      return "#showtooltip Hammer of Justice\n/cast [mod:ctrl,@mouseover,harm,nodead][@focus,harm,nodead][] Hammer of Justice"
    end },
    { name = "+Bubble", needs = "Divine Protection", body = function()
      local s = Known("Divine Shield") and "Divine Shield" or "Divine Protection"
      return "#showtooltip " .. s .. "\n/cast " .. s
    end },
    { name = "+Righteous Fury", needs = "Righteous Fury", body = function()
      -- Plain turns it on, Shift turns it off (for Ret after tanking).
      return "#showtooltip Righteous Fury\n/cancelaura [mod:shift] Righteous Fury\n/cast [nomod] Righteous Fury"
    end },
  },
}

-- What we last wrote, per character: name -> body. A macro we made that
-- is now gone was deleted by you, so it isn't made again; one whose text
-- you changed is left alone.
local function Mine()
  local who = (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "?")
  ns.db.macros.made = ns.db.macros.made or {}
  ns.db.macros.made[who] = ns.db.macros.made[who] or {}
  return ns.db.macros.made[who]
end

function Mac.Run(verbose, force)
  if type(CreateMacro) ~= "function" or type(GetMacroIndexByName) ~= "function" then
    if verbose then ns.Print("macros: this client doesn't let addons make macros.") end
    return
  end
  ns.AfterCombat("macros", function()
    local _, class = UnitClass("player")
    local mine = Mine()
    local made, fixed, full = {}, 0, false
    local todo, taken = {}, {}
    for _, u in ipairs(UTILITY[class] or {}) do
      taken[u.name] = true
      local needs = type(u.needs) == "table" and u.needs or { u.needs }
      local have = not u.needs
      for _, n in ipairs(needs) do if Known(n) then have = true end end
      if have then
        todo[#todo + 1] = { name = u.name, body = u.body() }
      elseif verbose then
        ns.Print("macros: %s skipped, the game doesn't list %s as known.", u.name, table.concat(needs, " or "))
      end
    end
    for _, spell in ipairs(ATTACKS[class] or {}) do
      local name = ("+" .. spell):sub(1, 16)
      if not taken[name] and Known(spell) then todo[#todo + 1] = { name = name, body = Body(spell) } end
    end
    for _, t in ipairs(todo) do
      do
        local name, want = t.name, t.body
        local idx = GetMacroIndexByName(name)
        if idx and idx > 0 then
          local _, _, body = GetMacroInfo(idx)
          body = body and body:gsub("%s+$", "")
          if body ~= want and (force or body == mine[name]) then
            pcall(EditMacro, idx, nil, nil, want)
            mine[name] = want
            fixed = fixed + 1
          end
        elseif force or mine[name] == nil then
          local ok, id = pcall(CreateMacro, name, "INV_Misc_QuestionMark", want, true)
          if ok and id then made[#made + 1] = name; mine[name] = want else full = true end
        end
      end
    end
    if #made > 0 then ns.Print("made macros %s (in /macro, character tab). Drag them onto your bars.", table.concat(made, ", ")) end
    if full then ns.Print("macros: couldn't make all of them (character macro slots full?).") end
    if verbose and #made == 0 and not full then ns.Print("macros: all up to date%s.", fixed > 0 and (" (" .. fixed .. " updated)") or "") end
  end)
end

function Mac:Init()
  if not (ns.db.macros and ns.db.macros.attack) then return end
  C_Timer.After(4, function() Mac.Run(false) end)
  -- A newly trained spell gets its macro right away (once).
  local f, waiting = CreateFrame("Frame"), false
  for _, ev in ipairs({ "LEARNED_SPELL_IN_SKILL_LINE", "LEARNED_SPELL_IN_TAB",
    "PLAYER_SPECIALIZATION_CHANGED", "ACTIVE_TALENT_GROUP_CHANGED" }) do pcall(f.RegisterEvent, f, ev) end
  -- Mages: the Eat + Drink macro follows the best conjured food and water
  -- in your bags.
  if select(2, UnitClass("player")) == "MAGE" then
    for _, ev in ipairs({ "BAG_UPDATE_DELAYED" }) do pcall(f.RegisterEvent, f, ev) end
  end
  f:SetScript("OnEvent", function()
    if waiting then return end
    waiting = true
    C_Timer.After(2, function() waiting = false; Mac.Run(false) end)
  end)
end
