-- Swing timer: a slim bar under your cast bar that fills from one main-hand
-- swing to the next, with the time left on the right. For Enhancement:
-- time Stormstrike and shocks between swings.
--
-- Where the swings come from: the combat log, if Forever lets addons read
-- it (your SWING_DAMAGE / SWING_MISSED resets the bar on the real swing).
-- Forever hands addons no readable swings, so mostly the bar works the
-- swings out the way the game does them:
--  * the first swing goes off when auto-attack is on AND the target is in
--    melee range (not when /startattack or a spell turns auto-attack on
--    from 30 yards away);
--  * a swing that comes due while you're out of range waits, full, and
--    goes off the moment you're back in range;
--  * casting a spell with a cast time holds the bar, and finishing it
--    starts a fresh swing (instants don't touch it).
-- /fxiui check says which source it's using.
local _, ns = ...

local M = ns.AddModule("SwingTimer")

local W, H = 260, 5

local state = { start = nil, speed = nil, attacking = false, source = "estimate", casting = false }

local AUTO_ATTACK = 6603

-- Melee range to the target: true, false, or nil when the game won't say.
local rangeHow
local function InMelee()
  if not UnitExists("target") or not UnitCanAttack("player", "target") then return false end
  if UnitIsDeadOrGhost("target") then return false end
  if C_Spell and C_Spell.IsSpellInRange then
    local ok, r = pcall(C_Spell.IsSpellInRange, AUTO_ATTACK, "target")
    if ok and r ~= nil and ns.Readable(r) then rangeHow = "auto attack"; return r == true or r == 1 end
  end
  if IsSpellInRange then
    local ok, r = pcall(IsSpellInRange, "Attack", "target")
    if ok and r ~= nil and ns.Readable(r) then rangeHow = "Attack"; return r == 1 or r == true end
  end
  if CheckInteractDistance then
    local ok, r = pcall(CheckInteractDistance, "target", 3)
    if ok and r ~= nil and ns.Readable(r) then rangeHow = "interact distance"; return r and true or false end
  end
  rangeHow = "none"
  return nil
end

-- Auto-attack really on (the events can lag behind a macro).
local function Attacking()
  if IsCurrentSpell then
    local ok, r = pcall(IsCurrentSpell, AUTO_ATTACK)
    if ok and ns.Readable(r) then return r and true or false end
  end
  return state.attacking
end

local function Speed()
  local ok, main = pcall(UnitAttackSpeed, "player")
  if ok and type(main) == "number" and ns.Readable(main) and main > 0 then return main end
  return nil
end

local function Swing()
  local speed = Speed()
  if not speed then return end
  state.start, state.speed = GetTime(), speed
end

-- Combat log: only if Forever lets addons register and read it.
local logWorks = false
local function TryCombatLog(f)
  if not CombatLogGetCurrentEventInfo then return end
  local ok = pcall(f.RegisterEvent, f, "COMBAT_LOG_EVENT_UNFILTERED")
  if ok then logWorks = true end
end

local function OnLog()
  local ok, _, sub, _, src = pcall(CombatLogGetCurrentEventInfo)
  if not ok or not ns.Readable(sub) or not ns.Readable(src) then return end
  if src ~= UnitGUID("player") then return end
  if sub == "SWING_DAMAGE" or sub == "SWING_MISSED" then
    -- Off-hand swings carry isOffHand; shamans have no off-hand here, but skip them anyway.
    local isOff
    if sub == "SWING_DAMAGE" then isOff = select(21, CombatLogGetCurrentEventInfo())
    else isOff = select(13, CombatLogGetCurrentEventInfo()) end
    if isOff == true then return end
    state.source = "combat log"
    Swing()
  end
end

function M:Init()
  if not ns.db.modules.swing then return end
  local f = CreateFrame("Frame", "ForeverXIUISwingTimer", UIParent)
  f:SetSize(W, H + 12)
  f.bar = ns.Style.Bar(f, W, H)
  f.bar:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 0, 1)
  f.bar:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 1)
  f.bar:SetStatusBarColor(0.85, 0.85, 0.85)
  f.bar:SetMinMaxValues(0, 1)
  f.label = ns.Style.Text(f, 9)
  f.label:SetPoint("BOTTOMLEFT", f.bar, "TOPLEFT", 2, 1)
  f.label:SetText("Swing")
  f.label:SetTextColor(ns.Style.Color("title"))
  f.time = ns.Style.Text(f, 9)
  f.time:SetPoint("BOTTOMRIGHT", f.bar, "TOPRIGHT", -2, 1)

  for _, e in ipairs({ "PLAYER_ENTER_COMBAT", "PLAYER_LEAVE_COMBAT", "PLAYER_REGEN_ENABLED",
    "UNIT_ATTACK_SPEED", "PLAYER_TARGET_CHANGED" }) do
    pcall(f.RegisterEvent, f, e)
  end
  for _, e in ipairs({ "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_FAILED",
    "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_SUCCEEDED" }) do
    pcall(f.RegisterUnitEvent, f, e, "player")
  end
  TryCombatLog(f)
  f:SetScript("OnEvent", function(self, event, unit)
    if event == "COMBAT_LOG_EVENT_UNFILTERED" then
      OnLog()
    elseif event == "PLAYER_ENTER_COMBAT" then      -- auto-attack on
      -- No swing yet: the first one goes off once you're in melee range.
      state.attacking = true
    elseif event == "UNIT_SPELLCAST_START" then
      state.casting = true
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
      -- Only a spell that had a cast time restarts the swing.
      if state.casting then
        state.casting = false
        if state.start and state.speed then state.start = GetTime() end
      end
    elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_FAILED"
      or event == "UNIT_SPELLCAST_INTERRUPTED" then
      if event ~= "UNIT_SPELLCAST_STOP" then state.casting = false end
      -- STOP comes just before SUCCEEDED on a finished cast; clear it a
      -- moment later so SUCCEEDED still sees the cast.
      if event == "UNIT_SPELLCAST_STOP" then
        C_Timer.After(0.1, function() state.casting = false end)
      end
    elseif event == "PLAYER_TARGET_CHANGED" then
      -- A new target doesn't reset the swing; nothing to do.
    elseif event == "PLAYER_LEAVE_COMBAT" then      -- auto-attack off
      state.attacking = false
    elseif event == "PLAYER_REGEN_ENABLED" then
      state.attacking = false
      state.casting = false
    elseif event == "UNIT_ATTACK_SPEED" and unit == "player" and state.start then
      -- Haste changed mid-swing: keep how far through the swing we are.
      local new = Speed()
      if new and state.speed then
        local done = (GetTime() - state.start) / state.speed
        state.speed = new
        state.start = GetTime() - done * new
      end
    end
  end)

  local acc = 0
  local function Show(self, p, text)
    self:SetAlpha(1)
    self.bar:SetValue(math.min(1, math.max(0, p)))
    self.time:SetText(text)
  end
  f:SetScript("OnUpdate", function(self, dt)
    acc = acc + dt
    if acc < 0.03 then return end
    acc = 0
    if self.previewing then return end
    local now = GetTime()
    local attacking = Attacking()
    local realSwings = logWorks and state.source == "combat log"

    -- No swing yet (or the last one long finished): wait for auto-attack
    -- plus melee range, then the first swing goes off.
    if not state.start or not state.speed then
      if attacking and not state.casting and InMelee() ~= false then
        if not realSwings then Swing() end
      end
      if not state.start then
        if attacking then
          self:SetAlpha(1)
          self.bar:SetValue(0)
          self.time:SetText(InMelee() == false and "range" or "")
        else
          self:SetAlpha(ns.db.swing.alwaysShow and 0.4 or 0)
          self.bar:SetValue(0)
          self.time:SetText("")
        end
        return
      end
    end

    local p = (now - state.start) / state.speed
    if state.casting then
      -- Casting: melee waits. Hold the bar where it is.
      state.start = now - math.min(p, 1) * state.speed
      Show(self, p, "cast")
      return
    end
    if p < 1 then
      Show(self, p, ("%.1f"):format(state.speed * (1 - p)))
      return
    end

    -- The swing is due.
    if not attacking then
      -- Auto-attack off and the swing ran out: done until it's back on.
      state.start = nil
      return
    end
    if realSwings then
      Show(self, 1, "0.0")              -- the combat log will reset it
      return
    end
    if InMelee() == false then
      Show(self, 1, "range")            -- swings the moment you're back in range
      return
    end
    -- In range: the next swing went off. Right on time if we were already
    -- in range, otherwise just now (coming back into range).
    local due = state.start + state.speed
    state.speed = Speed() or state.speed
    state.start = (now - due < 0.1) and due or now
    p = (now - state.start) / state.speed
    Show(self, p, ("%.1f"):format(state.speed * (1 - p)))
  end)

  self.frame = f
  ns.AddRoot(f, "swing")
  ns.Movers.Register("swing", "Swing timer", f, { "BOTTOM", "BOTTOM", 0, 296 })
end

function M.Source()
  InMelee()
  local range = " ; melee range from: " .. tostring(rangeHow or "not checked yet")
  if not CombatLogGetCurrentEventInfo then return "estimate (no combat log on this client)" .. range end
  return (logWorks and ("combat log (last: " .. state.source .. ")") or "estimate (combat log refused)") .. range
end

function M:Preview(on)
  local f = self.frame
  if not f then return end
  f.previewing = on and true or nil
  if on then
    f:SetAlpha(1)
    f.bar:SetValue(0.6)
    f.time:SetText("1.1")
  end
end
