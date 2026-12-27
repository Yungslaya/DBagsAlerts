-- DBagsAlerts: Protection Warrior alerts for WoW Forever.
--
-- DISPLAY ONLY. This addon never casts, targets or presses anything. It lights
-- an icon when something important is ready or needed; you press the button.
--
-- WHY it looks the way it does: Forever runs the retail "secret values" system.
-- In combat many numbers (rage, health, cooldown times, auras) become secret:
-- an addon may SHOW them but not compare or do math with them. So:
--   * Plain values (readable) are checked normally in Lua.
--   * Secret values are never compared. A secret yes/no or a secret percent is
--     turned into a frame alpha by Blizzard's own curve helpers, and frames are
--     nested so the icon only shows when every condition is true (alphas
--     multiply). That is the intended, allowed way to display secret data.
--   * Our own casts stay readable in combat, so buff/debuff timers come from
--     "I cast it at time X, it lasts Y" (Y learned out of combat or from the
--     tooltip).
-- Every possibly-secret read is wrapped so a locked value never throws errors.

local ADDON = ...
local secret = issecretvalue or function() return false end
local function sectable(t) return issecrettable and issecrettable(t) or false end
local function plain(v, default) if secret(v) then return default end return v end
-- Forever moved IsCurrentSpell into C_Spell; the old global is nil there.
local IsCurrentSpell = (C_Spell and C_Spell.IsCurrentSpell) or _G.IsCurrentSpell or function() return false end

local RAGE = (Enum and Enum.PowerType and Enum.PowerType.Rage) or 1
local MANA = (Enum and Enum.PowerType and Enum.PowerType.Mana) or 0
local POWER = RAGE        -- rage (warrior), mana (paladin), druid: follows your form
local CLASS               -- "WARRIOR", "PALADIN", "DRUID" or "WARLOCK"
-- Druid bits live in one table (Lua allows only 200 top-level locals)
local DRU = {
    ENERGY = (Enum and Enum.PowerType and Enum.PowerType.Energy) or 3,
    COMBO = (Enum and Enum.PowerType and Enum.PowerType.ComboPoints) or 4,
    dotAt = {},          -- dot name -> target key -> time we cast it
    anyRange = false,    -- caster form: count mobs at any range, not only melee
    DOTS = { ["Moonfire"] = true, ["Insect Swarm"] = true, ["Rake"] = true, ["Rip"] = true,
             ["Faerie Fire"] = true, ["Faerie Fire (Feral)"] = true,
             -- warlock (Forever calls Curse of Agony "Bane of Agony")
             ["Corruption"] = true, ["Bane of Agony"] = true, ["Curse of Agony"] = true, ["Immolate"] = true,
             ["Siphon Life"] = true, ["Curse of the Elements"] = true, ["Curse of Weakness"] = true },
    passive = {},        -- passive spells / talents in the spellbook (name -> true)
    icons = {},          -- non-spell icons for alerts (bag items like Healthstone)
    -- GetShapeshiftFormID -> what we call it (moonkin / tree count as caster)
    FORM = { [1] = "cat", [5] = "bear", [8] = "bear", [3] = "travel", [4] = "travel",
             [27] = "travel", [29] = "travel", [2] = "caster", [31] = "caster", [36] = "caster" },
}
local ALERTS, CD_SPELLS   -- picked at login from the class tables below
local spendLine           -- function, defined with the advice code below
local tankingHard         -- function, defined with the advice code below
local DB
local function say(fmt, ...) print("|cffff7d0aBattle|r |cffc79c6eBuddy|r: " .. string.format(fmt, ...)) end

local DEFAULTS = {
    point = { "CENTER", "CENTER", 0, -170 },
    scale = 1,
    targetOfTarget = false,
    customSizes = false,
    targetWidth = 280, targetHeight = 9, targetX = 0, targetY = 0,
    geometry = {},
    partSizes = {target=1, player=1, alerts=1, dots=1, casts=1, cooldowns=1, helpers=1},
    locked = true,
    off = {},            -- alert key -> true when turned off
    sunderGoal = 2,      -- Sunder stacks wanted on normal mobs (elites/bosses always 5)
    dumpAt = 70,         -- rage % to start telling you to Heroic Strike / Cleave
    lowHp = 35,          -- health % for the LOW HP warning
    sound = false,       -- raid-warning sound on danger alerts (only when not secret)
    voice = false,       -- say the danger alert out loud with the game's own text-to-speech
    durations = {},      -- learned buff/debuff lengths, by spell name
    tank = true,         -- paladin: tanking setup (Righteous Fury, Seal of Fury, Sanctuary)
    lux = true,          -- standard floating HUD
    stack = true,        -- big-icon mode (one "press this" icon) instead of a row of icons
    names = false,       -- spell names under the big icon
    advice = false,      -- rage tip line under the rage bar
    target = false,       -- our target frame (name, health, who it's hitting)
    casts = false,        -- our cast bars (yours + your target's)
    hideBlizz = false,    -- hide Blizzard's player frame, target frame and cast bar
    style = "classic",   -- "classic" = WoW gold frames + glossy bars, "clean" = thin black lines
    cursor = false,       -- ring around the mouse cursor
    cursorSize = 48,
    characterRing = false,
    characterRingSize = 80,
    characterRingZoom = true,
    characterRingHeight = -45,
    cursorCombat = false,
    buffNag = true,      -- missing Battle Shout reminder, also out of combat
    softBuffs = true,    -- missing upkeep buffs: small and dim until you target an enemy or a fight starts
    stanceNag = false,    -- flashing "DEFENSIVE" in combat when you are in another stance
    stanceGhost = true,   -- Warrior: the wrong stance you are sitting in, screen-sized and very faint
    stanceGhostAlpha = 0.12,  -- ...how faint (0.05 to 0.40)
    foodNag = false,      -- "EAT" button when Well Fed (+5% XP in Forever) is missing and you carry food
    stoneNag = false,     -- weapon stone button when your main hand has no stone on it
    stoneNeed = false,    -- ...and a grey "no stone" icon when you have none
    range = false,       -- optional aggro dots over enemy nameplates
    targetArrow = true,  -- big gold arrow over your target's nameplate
    targetArrowSize = 1, -- ...its size
    cdmInvisible = false, -- Blizzard's Cooldown Manager on but see-through (Battle Buddy still reads it)
    flurry = true,       -- warrior/shaman: Flurry charges left of the next-spell cue
    lowMana = 20,        -- paladin: mana % for the LOW MANA warning
    dumpTank = 90,       -- warrior: spend line while you are getting hit a lot
    shardGoal = 5,       -- warlock: Soul Shards to keep (Drain Soul alert below this)
    drainFill = false,   -- Affliction from 30: Drain Life as the filler (Wowhead) instead of wand / Shadow Bolt
    dotBig = true,       -- big DoT icon in the middle of the screen when one needs recasting
    dotBigSound = true,  -- ...with a sound when it first shows
    dotBigY = 160,       -- how high above screen center it sits
    dotBigX = 0,         -- ...and how far left or right
    dotBigSize = 1,      -- its own size, on top of the HUD size
    dotBigAlpha = 1,     -- 1 = solid, lower = see-through
    attackNag = true,    -- big "ATTACK!" when you are in a fight and not auto-attacking
    attackBigY = 250,    -- where it sits, its size and opacity (same idea as the big DoT icon)
    attackBigX = 0,
    attackBigSize = 1,
    attackBigAlpha = 1,
    totemBar = true,     -- shaman: your totems with time left; red FAR when you are out of a buff totem's range
    totemFar = true,     -- ...and a big TOTEMS FAR in a fight when you leave them behind
    totemBarX = 0,       -- the bar sits under the HUD; these move it from there. Its size and opacity
    totemBarY = 0,
    totemBarSize = 1,
    totemBarAlpha = 1,
    trinkets = true,     -- your trinkets with a Use: gold = ready, dark with seconds = cooling down
    trinketSound = false, -- ...and a soft sound when one comes back in a fight
    trinketX = 0,        -- they sit under the HUD; these move them from there. Size and opacity
    trinketY = 0,
    trinketSize = 1,
    trinketAlpha = 1,
}

function DRU.partScale(key)
    local db=DB or DBagsAlertsDB
    if not db or not db.customSizes then return 1 end
    return math.max(0.6, math.min(2, tonumber(db.partSizes and db.partSizes[key]) or 1))
end
-- Where a piece was moved to is kept per layout: the Suite layout has its own set ("suite_" in front), so a
-- place tuned for the floating HUD never drags a piece out of the suite block, and the other way round.
-- Sizes are shared. Without another add-on using BattleBuddyHUD this is always the plain key.
function DRU.pk(key)
    if DRU.suiteOn and DRU.suiteOn() then return "suite_" .. key end
    return key
end
-- Geometry is separate from font/icon scale and from the shared HUD anchor.
function DRU.targetGeometry(defaultWidth, defaultHeight)
    if not DB or not DB.customSizes then return defaultWidth, defaultHeight, 0, 0 end
    return math.max(120, math.min(600, tonumber(DB[DRU.pk("targetWidth")]) or defaultWidth)),
        math.max(3, math.min(80, tonumber(DB[DRU.pk("targetHeight")]) or defaultHeight)),
        math.max(-800, math.min(800, tonumber(DB[DRU.pk("targetX")]) or 0)),
        math.max(-600, math.min(600, tonumber(DB[DRU.pk("targetY")]) or 0))
end
function DRU.geometry(key, width, height)
    local db=DB or DBagsAlertsDB
    local all=db and db.customSizes and db[DRU.pk("geometry")]
    local g=type(all)=="table" and all[key]
    if type(g)~="table" then return width,height,0,0 end
    return width and math.max(120,math.min(600,tonumber(g.width) or width)),
        height and math.max(3,math.min(80,tonumber(g.height) or height)),
        math.max(-800,math.min(800,tonumber(g.x) or 0)),
        math.max(-600,math.min(600,tonumber(g.y) or 0))
end
function DRU.placePart(frame,key,width,height,x,y,scale)
    local w,h,dx,dy=DRU.geometry(key,width,height)
    frame:ClearAllPoints();frame:SetScale(scale);frame:SetSize(w,h)
    frame:SetPoint("TOPLEFT",DBagsAlertsState.main,"TOPLEFT",(x+dx)/scale,(-y+dy)/scale)
    return h
end
-- Fallback lengths when neither the aura nor the tooltip tells us.
local DEFAULT_DURATION = {
    ["Shield Block"] = 5, ["Battle Shout"] = 120, ["Demoralizing Shout"] = 30,
    ["Thunder Clap"] = 10, ["Sunder Armor"] = 30, ["Rend"] = 21,     -- Icy Veins: Rend lasts 21 sec
    ["Righteous Fury"] = 1800, ["Holy Shield"] = 10, ["Consecration"] = 8,
}
for _, s in ipairs({ "Seal of Fury", "Seal of Righteousness", "Seal of Command", "Seal of the Crusader",
    "Seal of Wisdom", "Seal of Light", "Seal of Justice" }) do DEFAULT_DURATION[s] = 30 end
for _, b in ipairs({ "Blessing of Sanctuary", "Blessing of Kings", "Blessing of Might", "Blessing of Wisdom" }) do
    DEFAULT_DURATION[b] = 300; DEFAULT_DURATION["Greater " .. b] = 900
end

for k, v in pairs({ ["Moonfire"] = 12, ["Insect Swarm"] = 12, ["Rake"] = 9, ["Rip"] = 12,
    ["Faerie Fire"] = 40, ["Faerie Fire (Feral)"] = 40, ["Demoralizing Roar"] = 30, ["Thorns"] = 600,
    ["Mark of the Wild"] = 1800, ["Gift of the Wild"] = 3600, ["Rejuvenation"] = 12,
    ["Regrowth"] = 21, ["Renew"] = 15 }) do
    DEFAULT_DURATION[k] = v
end
for k, v in pairs({ ["Corruption"] = 18, ["Bane of Agony"] = 24, ["Curse of Agony"] = 24, ["Immolate"] = 15,
    ["Siphon Life"] = 30, ["Curse of the Elements"] = 300, ["Curse of Weakness"] = 120, ["Demon Skin"] = 1800,
    ["Demon Armor"] = 1800, ["Demonic Sacrifice"] = 7200, ["Searing Pain"] = 10 }) do
    DEFAULT_DURATION[k] = v
end

-- Buffs we follow by our own casts. A group means "any one of these counts"
-- (one seal at a time, one blessing on you, one aura).
local GROUPS = {
    ["Shield Block"] = { "Shield Block" },
    ["Battle Shout"] = { "Battle Shout" },
    ["Demoralizing Shout"] = { "Demoralizing Shout" },
    ["Thunder Clap"] = { "Thunder Clap" },
    ["Righteous Fury"] = { "Righteous Fury" },
    ["Holy Shield"] = { "Holy Shield" },
    ["Consecration"] = { "Consecration" },
    MOTW = { "Mark of the Wild", "Gift of the Wild" },
    ["Thorns"] = { "Thorns" },
    ["Rejuvenation"] = { "Rejuvenation" },
    ["Demoralizing Roar"] = { "Demoralizing Roar" },
    ARMOR = { "Demon Armor", "Demon Skin", "Fel Armor" },
    -- Demonic Sacrifice buffs (Imp / Voidwalker / Succubus / Felhunter), or our own cast of it
    SACRIFICE = { "Demonic Sacrifice", "Touch of Shadow", "Fel Stamina", "Burning Wish", "Fel Energy" },
    SOULLINK = { "Soul Link" },
    BRAND = { "Searing Pain" },        -- Demonic Brand: Searing Pain brands the target for 10 sec
    SEAL = { "Seal of Fury", "Seal of Righteousness", "Seal of Command", "Seal of the Crusader",
             "Seal of Wisdom", "Seal of Light", "Seal of Justice" },
    BLESSING = { "Blessing of Sanctuary", "Blessing of Kings", "Blessing of Might", "Blessing of Wisdom",
                 "Greater Blessing of Sanctuary", "Greater Blessing of Kings", "Greater Blessing of Might",
                 "Greater Blessing of Wisdom" },
    AURA = { "Devotion Aura", "Retribution Aura", "Concentration Aura", "Crusader Aura",
             "Fire Resistance Aura", "Frost Resistance Aura", "Shadow Resistance Aura" },
}
local GROUP_OF = {}
for key, names in pairs(GROUPS) do for _, n in ipairs(names) do GROUP_OF[n] = key end end
local PERMANENT = { AURA = true, SOULLINK = true }       -- auras last until changed
-- Which groups to re-read from real aura data whenever it is readable.
local READ = {
    WARRIOR = { "Battle Shout", "Shield Block" },
    PALADIN = { "Righteous Fury", "SEAL", "BLESSING", "AURA", "Holy Shield" },
    DRUID = { "MOTW", "Thorns", "Rejuvenation" },
    WARLOCK = { "ARMOR", "SACRIFICE", "SOULLINK" },
}

---------------------------------------------------------------------------
-- Spellbook: name -> highest learned rank's spellID
---------------------------------------------------------------------------
local spell = {}
local function rankOf(id)
    local sub = C_Spell and C_Spell.GetSpellSubtext and C_Spell.GetSpellSubtext(id)
    if type(sub) ~= "string" or secret(sub) then return 0 end
    return tonumber(sub:match("%d+")) or 0
end

local function buildSpells()
    wipe(spell)
    wipe(DRU.passive)
    if not (C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines) then return end
    local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0
    local SPELL = Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.Spell
    local best = {}
    for line = 1, C_SpellBook.GetNumSpellBookSkillLines() do
        local info = C_SpellBook.GetSpellBookSkillLineInfo(line)
        if info then
            for i = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
                local item = C_SpellBook.GetSpellBookItemInfo(i, bank)
                if item and item.spellID and not item.isPassive and type(item.name) == "string"
                    and not secret(item.name) and (SPELL == nil or item.itemType == SPELL) then
                    local r = rankOf(item.spellID)
                    if not best[item.name] or r >= best[item.name] then
                        best[item.name] = r
                        spell[item.name] = item.spellID
                    end
                elseif item and item.isPassive and type(item.name) == "string" and not secret(item.name) then
                    DRU.passive[item.name] = true      -- talents like Shadow and Flame
                end
            end
        end
    end
end

local durCache = {}       -- tooltip-parsed lengths; reading tooltips every tick is slow
local function durationOf(name)
    if DB.durations[name] then return DB.durations[name] end
    if durCache[name] then return durCache[name] end
    local id = spell[name]
    local d = id and C_Spell.GetSpellDescription and C_Spell.GetSpellDescription(id)
    local n
    if type(d) == "string" and not secret(d) then
        n = tonumber(d:match("for (%d+) sec") or d:match("over (%d+) sec") or d:match("[Ll]asts (%d+) sec"))
    end
    n = n or DEFAULT_DURATION[name] or 10
    local fix = DRU.durFix and DRU.durFix[name]     -- a talent the spell text may not count
    if fix then n = fix(n) or n end
    durCache[name] = n
    return n
end

---------------------------------------------------------------------------
-- Readers that never throw. They return a plain boolean, or a secret one.
---------------------------------------------------------------------------
-- Cooldowns we time ourselves from your own casts. In combat the game can hide cooldown numbers,
-- and a hidden cooldown used to count as "ready", so Taunt / Mocking Blow showed while on cooldown.
local OWN_CD = { ["Taunt"] = 10, ["Mocking Blow"] = 120, ["Challenging Shout"] = 600 }
DRU.usedAt = {}
local function ownCooldown(name)
    local id = spell[name]
    if id and GetSpellBaseCooldown then
        local ok, ms = pcall(GetSpellBaseCooldown, id)
        if ok and type(ms) == "number" and not secret(ms) and ms > 1500 then return ms / 1000 end
    end
    return OWN_CD[name]
end
local function ready(name)
    local id = spell[name]
    if not id then return false end
    local used = DRU.usedAt[name]
    if used then
        if GetTime() - used < (ownCooldown(name) or 0) - 0.1 then return false end
        DRU.usedAt[name] = nil
    end
    local ok, c = pcall(C_Spell.GetSpellCooldown, id)
    if not ok or type(c) ~= "table" or sectable(c) then return true end
    if not secret(c.isOnGCD) and c.isOnGCD == true then return true end
    if secret(c.isActive) then return { secretInv = true, v = c.isActive } end -- secret: "ready" = not active
    if c.isActive ~= nil then return not c.isActive end
    if secret(c.duration) then return true end
    return (c.duration or 0) <= 1.5
end

local function usable(name)
    local id = spell[name]
    if not id then return false end
    local ok, u = pcall(C_Spell.IsSpellUsable, id)
    if not ok then return true end
    return u
end

---------------------------------------------------------------------------
-- Condition gates. A state collects plain checks (all must be true) and
-- secret alphas (handed to nested frames, never inspected).
---------------------------------------------------------------------------
local function need(st, v, invert)
    if not st.ok then return end
    if type(v) == "table" and not sectable(v) and rawget(v, "secretInv") == true then -- wrapped secret from ready()
        v, invert = v.v, not invert
    end
    if secret(v) then
        if C_CurveUtil and C_CurveUtil.EvaluateColorValueFromBoolean then
            local ok, a = pcall(C_CurveUtil.EvaluateColorValueFromBoolean, v, invert and 0 or 1, invert and 1 or 0)
            if ok then st.n = st.n + 1; st[st.n] = a end
        end
        return
    end
    local b = v and true or false
    if invert then b = not b end
    if not b then st.ok = false end
end

local function needAlpha(st, a)
    if not st.ok then return end
    if not a then return end
    if secret(a) then st.n = st.n + 1; st[st.n] = a return end
    if a < 0.5 then st.ok = false end
end

local curves = {}
local function stepCurve(key, below, frac)
    if curves[key] ~= nil then return curves[key] or nil end
    local ok, c = pcall(function()
        local cv = C_CurveUtil.CreateCurve()
        cv:SetType(Enum.LuaCurveType.Step)
        if below then cv:AddPoint(0, 1); cv:AddPoint(frac, 0)
        else cv:AddPoint(0, 0); cv:AddPoint(frac, 1) end
        return cv
    end)
    curves[key] = ok and c or false
    return ok and c or nil
end

-- power (rage or mana) >= pct%  (below=false)  or  < pct%  (below=true)
local function needRage(st, pct, below)
    if not st.ok then return end
    local r, m = UnitPower("player", POWER), UnitPowerMax("player", POWER)
    if not secret(r) and not secret(m) then
        local frac = (m and m > 0) and r / m or 0
        if below then need(st, frac < pct / 100) else need(st, frac >= pct / 100) end
        return
    end
    local cv = UnitPowerPercent and stepCurve("rage" .. pct .. tostring(below), below, pct / 100)
    if not cv then return end
    local ok, a = pcall(UnitPowerPercent, "player", POWER, false, cv)
    if ok then needAlpha(st, a) end
end

local function needLowHealth(st, pct)
    if not st.ok then return end
    local h, m = UnitHealth("player"), UnitHealthMax("player")
    if not secret(h) and not secret(m) then
        need(st, m and m > 0 and h / m < pct / 100)
        return
    end
    local cv = UnitHealthPercent and stepCurve("hp" .. pct, true, pct / 100)
    if not cv then st.ok = false return end
    local ok, a = pcall(UnitHealthPercent, "player", false, cv)
    if ok then needAlpha(st, a) else st.ok = false end
end

-- Target health above pct% (Icy Veins: don't Sunder/Rend a mob that's about to die).
-- If it can't be read at all, don't block the alert.
local function needTargetAbove(st, pct)
    if not st.ok then return end
    local h, m = UnitHealth("target"), UnitHealthMax("target")
    if not secret(h) and not secret(m) then
        if m and m > 0 then need(st, h / m >= pct / 100) end
        return
    end
    local cv = UnitHealthPercent and stepCurve("thp" .. pct, false, pct / 100)
    if not cv then return end
    local ok, a = pcall(UnitHealthPercent, "target", false, cv)
    if ok then needAlpha(st, a) end
end

---------------------------------------------------------------------------
-- Our own casts -> timers (readable in combat)
---------------------------------------------------------------------------
local expires = {}       -- buff/aoe debuff name -> GetTime() it runs out
local sunder = {}        -- target key -> { n = stacks, last = time }
local rendAt = {}        -- target key -> time cast

local lastDebuff             -- { name, at, key } of our last Rend / Sunder cast
local function unitKey(unit)
    local g = UnitGUID(unit)
    if g ~= nil and not secret(g) then return g end
    -- In combat the game can hide mob IDs. The target's nameplate still tells mobs apart,
    -- so Rend on two mobs stays two separate timers when you tab between them.
    if C_NamePlate and C_NamePlate.GetNamePlateForUnit then
        local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
        if ok and type(plate) == "table" then
            local unit = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
            if type(unit) == "string" and not secret(unit) then return "np:" .. unit end
        end
    end
    return "?"
end
local function targetKey() return unitKey("target") end
DRU.targetKey = targetKey

-- Where a DoT went: the live enemy under the mouse (mouseover macros / mouseover cast),
-- else your target. Warlock only (its macros cast DoTs on mouseover).
local function castKey()
    if CLASS ~= "WARLOCK" then return targetKey() end
    -- Shift + a DoT macro casts on your focus (Wowhead: handle the feared mob without switching)
    if IsShiftKeyDown and plain(IsShiftKeyDown(), false) and plain(UnitExists("focus"), false)
        and plain(UnitCanAttack("player", "focus"), true) ~= false and not plain(UnitIsDead("focus"), false) then
        if plain(UnitIsUnit("focus", "target"), false) then return targetKey() end
        local k = unitKey("focus")
        if k ~= "?" then return k end
    end
    -- in combat the game may hide these answers: hidden = assume an enemy (the macro has [harm])
    if not plain(UnitExists("mouseover"), false) then return targetKey() end
    if plain(UnitCanAttack("player", "mouseover"), true) == false then return targetKey() end
    if plain(UnitIsDead("mouseover"), false) then return targetKey() end
    if plain(UnitIsUnit("mouseover", "target"), false) then return targetKey() end
    local k = unitKey("mouseover")
    if k == "?" then return targetKey() end   -- can't tell that mob apart: old behaviour
    return k
end
DRU.castKey = castKey
DRU.pendingKey = {}   -- castGUID -> where the mouse was when a cast-time DoT started

-- A nameplate that goes away (mob died or left view) may come back on a different mob:
-- forget what we remembered for it, so the new mob starts clean.
function DRU.forgetPlate(unit)
    if type(unit) ~= "string" or secret(unit) then return end
    local k = "np:" .. unit
    rendAt[k], sunder[k] = nil, nil
    if DRU.scorchOn then DRU.scorchOn[k] = nil end
    for _, t in pairs(DRU.dotAt or {}) do t[k] = nil end
end

function DRU.dotTrace(line) if DBagsAlertsDebug and DBagsAlertsDebug.dot then DBagsAlertsDebug.dot(line) end end
local function onCast(spellID, dotKey)
    if spellID == nil or secret(spellID) then DRU.dotTrace("cast seen, spell id hidden: not counted") return end
    local name = C_Spell.GetSpellName and C_Spell.GetSpellName(spellID)
    if type(name) ~= "string" or secret(name) then DRU.dotTrace("cast seen, spell name hidden: not counted") return end
    local now = GetTime()
    if OWN_CD[name] then DRU.usedAt[name] = now end
    local group = GROUP_OF[name]
    if group then
        expires[group] = PERMANENT[group] and math.huge or now + durationOf(name)
        DRU.buffCastAt[group], DRU.buffOther[group] = now, nil
    end
    if name == "Sunder Armor" then
        local k = targetKey()
        local s = sunder[k]
        if not s or now - s.last > durationOf("Sunder Armor") then s = { n = 0 } end
        s.n, s.last = math.min(5, s.n + 1), now
        sunder[k] = s
        lastDebuff = { name = name, at = now, key = k }
    elseif name == "Rend" then
        local k = targetKey()
        rendAt[k] = now
        lastDebuff = { name = name, at = now, key = k }
    elseif DRU.DOTS[name] then
        local k = dotKey
        if k == nil then k = castKey() end
        if not k then DRU.dotTrace("cast " .. name .. ": no place to file it") return end
        DRU.dotAt[name] = DRU.dotAt[name] or {}
        DRU.dotAt[name][k] = now
        DRU.dotTrace("cast " .. name .. " filed under " .. tostring(k) .. " (target is " .. tostring(targetKey()) .. ", given key " .. tostring(dotKey) .. ")")
        if DBagsAlertsDebug and DBagsAlertsDebug.dot then
            -- what the game said about the thing under the mouse at that moment ("hidden" = it would not say)
            local function say(v) if secret(v) then return "hidden" end return tostring(v) end
            DRU.dotTrace("  mouse: exists=" .. say(UnitExists("mouseover")) .. " enemy=" .. say(UnitCanAttack("player", "mouseover"))
                .. " dead=" .. say(UnitIsDead("mouseover")) .. " is target=" .. say(UnitIsUnit("mouseover", "target"))
                .. " mouse key=" .. tostring(unitKey("mouseover")))
        end
        if k == targetKey() then lastDebuff = { name = name, at = now, key = k } end
    end
end

-- The game counts a dodged / parried / missed Rend or Sunder as "cast". If the
-- target dodges, parries or is immune right after our cast, take it back so the
-- alert comes back instead of waiting out a timer for a debuff that isn't there.
local MISSED = { DODGE = true, PARRY = true, MISS = true, IMMUNE = true, EVADE = true, RESIST = true, DEFLECT = true }
-- the magic school of each DoT (1 physical, 4 fire, 8 nature, 32 shadow, 64 arcane)
DRU.DOT_SCHOOL = { ["Corruption"] = 32, ["Bane of Agony"] = 32, ["Curse of Agony"] = 32, ["Siphon Life"] = 32,
    ["Curse of the Elements"] = 32, ["Curse of Weakness"] = 32, ["Immolate"] = 4, ["Moonfire"] = 64,
    ["Insect Swarm"] = 8, ["Faerie Fire"] = 64, ["Faerie Fire (Feral)"] = 64, ["Rake"] = 1, ["Rip"] = 1 }
local function onTargetCombat(action, amount, school)
    local ld = lastDebuff
    if not ld or secret(action) or not MISSED[action] then return end
    if GetTime() - ld.at > 0.35 then lastDebuff = nil return end
    if ld.name == "Rend" then
        rendAt[ld.key] = nil
    elseif ld.name == "Sunder Armor" and sunder[ld.key] then
        sunder[ld.key].n = math.max(0, sunder[ld.key].n - 1)
    elseif DRU.dotAt[ld.name] then
        -- A DoT is a spell: it cannot be dodged, parried or missed. Those words right after your
        -- cast come from your pet's (or a friend's) swing on the same mob, and used to wipe the
        -- timer of a DoT that had landed (the tile went grey with the DoT still on the mob).
        if action == "DODGE" or action == "PARRY" or action == "MISS" or action == "DEFLECT" then return end
        -- A full resist does no damage. Damage with "Resist" is a partial resist of some other hit,
        -- and a resist of another school is your pet's spell or another DoT's tick: neither means
        -- this DoT missed. (Corruption went grey with 9 seconds left after a pet hit was resisted.)
        if secret(amount) or (type(amount) == "number" and amount > 0) then return end
        local want = DRU.DOT_SCHOOL[ld.name]
        if want and (secret(school) or (type(school) == "number" and school ~= want)) then return end
        DRU.dotAt[ld.name][ld.key] = nil
        if DRU.dotTrace then DRU.dotTrace("took back " .. ld.name .. ": the mob reported " .. action) end
    end
    lastDebuff = nil
end

-- Seconds left by our own cast timer, put right by the game's Cooldown Manager when it shows this buff.
local function timeLeft(name) return (DRU.cdmLeft(name, (expires[name] or 0) - GetTime())) end

-- Is OUR debuff really on the target? "on" (+ aura data), "off", or nil when the
-- game won't say (combat lock). When it does say, it beats our timers.
function DRU.debuffRead(name)
    if not (C_UnitAuras and C_UnitAuras.GetAuraDataBySpellName) then return nil end
    local restricted
    if C_Secrets and C_Secrets.ShouldAurasBeSecret then
        local okR
        okR, restricted = pcall(C_Secrets.ShouldAurasBeSecret)
        if not okR or secret(restricted) then return nil end
        if restricted then
            local id = spell[name]
            local okS, s = false, nil
            if id and C_Secrets.ShouldSpellAuraBeSecret then okS, s = pcall(C_Secrets.ShouldSpellAuraBeSecret, id) end
            if not (okS and not secret(s) and s == false) then return nil end
        end
    end
    local ok, a = pcall(C_UnitAuras.GetAuraDataBySpellName, "target", name, "HARMFUL|PLAYER")
    if not ok or secret(a) or sectable(a) then return nil end
    if a then return "on", a end
    -- In combat (auras restricted) a blank answer can mean "won't say", not "gone":
    -- Immolate was wiped this way while still on the mob. Only trust "off" when unrestricted.
    if restricted then return nil end
    return "off"
end

---------------------------------------------------------------------------
-- The game's Cooldown Manager. In a fight the game hides auras from add-ons, but its own Cooldown
-- Manager still shows your buffs and your debuffs on the target. CooldownManagerAuras.lua watches the
-- ones listed below; a real answer from it beats our cast timers. No answer (the aura is not in the
-- player's Cooldown Manager) = our timers, as before.
---------------------------------------------------------------------------
DRU.buffCastAt = {}      -- buff group -> time of our last cast (it takes a moment to land)
DRU.buffOther = {}       -- buff group -> true when the buff last seen on us was someone else's cast
DRU.cdmExtra = {}        -- auras asked for by the class cues, added to the list at the next quiet moment
DRU.cdmAuras = {}        -- reused "aura" tables for targetDebuff
DRU.CDM_TARGET = { ["Demoralizing Shout"] = true, ["Thunder Clap"] = true, ["Demoralizing Roar"] = true }
-- What each class cares about. t = our debuff on the target. sec = seconds that matter, part = shares of
-- its length that matter (both become the "time left" edges read from Tracked Bars). group: "known" = one
-- watch per member you know, "all" = every member (other players can put them on you), "alias" = other
-- names of one aura. gone = false: only "it is up" is believed. with = a proc, listed when you know that spell.
DRU.CDM_CARE = {
    WARRIOR = {
        { "Battle Shout", sec = { 10 } }, { "Shield Block" },
        { "Rend", t = true, part = { 0.3 } }, { "Sunder Armor", t = true, sec = { 5 }, stacks = 5 },
        { "Demoralizing Shout", t = true, sec = { 5 }, part = { 0.3 } }, { "Thunder Clap", t = true, sec = { 1 } },
    },
    PALADIN = {
        { "Righteous Fury", sec = { 10 } }, { "SEAL", label = "Seal", group = "known", sec = { 2 } },
        { "BLESSING", label = "Blessing", group = "all", sec = { 10 } },
        { "AURA", label = "Aura", group = "known" }, { "Holy Shield" },
    },
    DRUID = {
        { "MOTW", label = "Mark of the Wild", group = "all", sec = { 60 } }, { "Thorns", sec = { 30 } },
        { "Rejuvenation" }, { "Demoralizing Roar", t = true, part = { 0.3 } },
        { "Moonfire", t = true, part = { 0.3 } }, { "Insect Swarm", t = true, part = { 0.3 } },
        { "Rake", t = true }, { "Rip", t = true },
        { "Faerie Fire", t = true, part = { 0.1 } }, { "Faerie Fire (Feral)", t = true, part = { 0.1 } },
        { "Eclipse", with = "Starfire", gone = false },
    },
    WARLOCK = {
        { "ARMOR", label = "Armor", group = "known", sec = { 60 } },
        { "SACRIFICE", label = "Demonic Sacrifice", group = "alias", gone = false },
        { "SOULLINK", label = "Soul Link", group = "known" },
        { "TRANCE", label = "Shadow Trance", names = { "Shadow Trance", "Nightfall" }, gone = false },
        { "Corruption", t = true, part = { 0.1, 0.3 } }, { "Bane of Agony", t = true }, { "Curse of Agony", t = true },
        { "Immolate", t = true, part = { 0.1, 0.3 } }, { "Siphon Life", t = true, part = { 0.1, 0.3 } },
        { "Curse of the Elements", t = true, part = { 0.1 } }, { "Curse of Weakness", t = true, part = { 0.1 } },
    },
    HUNTER = { { "Hunter's Mark", t = true }, { "Serpent Sting", t = true, part = { 0.1 } } },
    SHAMAN = { { "Flame Shock", t = true, part = { 0.1 } },
               { "Maelstrom Weapon", with = "Lightning Bolt", stacks = 5, gone = false } },
    MAGE = { { "Mana Shield" }, { "Fingers of Frost", with = "Ice Lance", gone = false },
             { "Missile Barrage", with = "Arcane Missiles", gone = false },
             { "Heating Up", with = "Pyroblast", stacks = 3, gone = false } },
    ROGUE = { { "Slice and Dice" }, { "Rupture", t = true, part = { 0.1 } } },
    PRIEST = { { "Shadow Word: Pain", t = true, part = { 0.1 } }, { "Devouring Plague", t = true, part = { 0.1 } } },
}

-- Hand the list to CooldownManagerAuras.lua. Login, spell changes, after a fight: never per frame.
function DRU.cdmSetup()
    DRU.cdmDirty = nil
    local A = DBagsAlertsState.auras
    if not (A and A.Set and CLASS and DB) then return end
    local list = {}
    local function one(name) return { names = { name }, ids = { spell[name] } } end
    for _, c in ipairs(DRU.CDM_CARE[CLASS] or {}) do
        local key = c[1]
        local s = { key = key, unit = c.t and "target" or "player", label = c.label, stacks = c.stacks,
                    gone = c.gone, members = {}, edges = {} }
        local names = GROUPS[key] or { key }
        if c.names then
            s.members[1] = { names = c.names }
        elseif c.group == "alias" then
            if spell[names[1]] then s.members[1] = { names = names, ids = { spell[names[1]] } } end
        elseif c.group == "all" then
            local any = false
            for _, n in ipairs(names) do any = any or spell[n] ~= nil end
            if any then for _, n in ipairs(names) do s.members[#s.members + 1] = one(n) end end
        elseif c.group == "known" then
            for _, n in ipairs(names) do if spell[n] then s.members[#s.members + 1] = one(n) end end
        elseif spell[key] or (c.with and spell[c.with]) then
            s.members[1] = one(key)
        end
        if #s.members > 0 then
            for _, sec in ipairs(c.sec or {}) do s.edges[#s.edges + 1] = sec end
            local d = durationOf(c.group and names[1] or key)
            for _, share in ipairs(c.part or {}) do s.edges[#s.edges + 1] = math.floor(d * share * 100 + 0.5) / 100 end
            list[#list + 1] = s
        end
    end
    for _, x in pairs(DRU.cdmExtra) do
        list[#list + 1] = { key = x.key, unit = x.unit, stacks = x.stacks,
                            members = { { names = x.names or { x.key }, ids = x.ids or { spell[x.key] } } } }
    end
    A.Set(list)
end

-- true = the game hides auras from add-ons right now (any fight counts: we only re-read buffs out of one)
function DRU.auraLock()
    if InCombatLockdown() then return true end
    if C_Secrets and C_Secrets.ShouldAurasBeSecret then
        local ok, r = pcall(C_Secrets.ShouldAurasBeSecret)
        return not ok or secret(r) or r == true
    end
    return false
end

-- What the Cooldown Manager says about one aura: true = up, false = gone, nil = it does not say.
-- Plain values. The second value is the entry (e.lo / e.hi / e.seconds / e.count). add = a class cue asks
-- for an aura that is not on the list yet: it is watched from the next quiet moment.
function DRU.cdmUp(key, unit, add, stacks)
    local A = DBagsAlertsState.auras
    if not A then return nil end
    unit = unit or "player"
    local up, e = A.Get(unit, key)
    if not e then
        local id = unit .. ":" .. key
        if add and not DRU.cdmExtra[id] then
            DRU.cdmExtra[id] = { key = key, unit = unit, stacks = stacks }
            DRU.cdmDirty = true
        end
        return nil
    end
    if up == false and e.gone == false then return nil, e end
    return up, e
end

-- Seconds left on an aura the Cooldown Manager shows as up: the plain seconds, else our own timer kept
-- inside the band Tracked Bars gives, else our own timer, else nil (up, time not known).
function DRU.cdmSeconds(e, own)
    if e.seconds then return e.seconds end
    if e.lo then
        local lo, hi = e.lo + 0.01, e.hi - 0.01
        return math.max(lo, math.min(hi, own or (e.lo > 0 and lo or hi)))
    end
    return own
end

-- A buff / shout we time ourselves (the "expires" timers). Returns the seconds left, and true / false when
-- the Cooldown Manager decided it (up / gone).
function DRU.cdmLeft(key, own)
    local unit = DRU.CDM_TARGET[key] and "target" or "player"
    if unit == "player" and not DRU.auraLock() then return own end     -- readable: readBuff keeps the timer true
    local up, e = DRU.cdmUp(key, unit)
    if up == nil then return own end
    if up == false then
        local cast = DRU.buffCastAt[key]
        if cast and GetTime() - cast < 1.5 then return own end          -- just cast: it is still landing
        if unit == "player" then
            -- someone else's buff was on us: the Cooldown Manager may only show our own cast
            if DRU.buffOther[key] and own > 0 then return own end
            expires[key] = 0                                             -- gone: drop our timer at once
        end
        return 0, false
    end
    return DRU.cdmSeconds(e, own > 0 and own or nil) or math.huge, true
end

-- A buff on you, for the class cues, when the game hides the buff itself: true / false / nil, and the
-- entry (applications = stacks when known). Only auras that can be yours are asked for.
DRU.CDM_SELF = { ["Mana Shield"] = true, ["Slice and Dice"] = true }
function DRU.cdmHas(name, count, always)
    if not (always or count or spell[name] or DRU.passive[name]) then return nil end
    local up, e = DRU.cdmUp(name, "player", true, count)
    if e then e.applications = up == true and e.count or nil end
    return up, e
end
function DRU.cdmFed()
    local up = DRU.cdmUp("Well Fed", "player", true)
    if up == true then return true, "Well Fed (Cooldown Manager)" end
    if up == false then return false, "not fed (Cooldown Manager)" end
    return nil, "buffs hidden"
end

-- Our debuff on the target, from the Cooldown Manager: "on" + a small aura table (expirationTime and
-- applications when known), "off", or nil. "off" also drops our own timer for this mob.
function DRU.cdmDebuff(name)
    local up, e = DRU.cdmUp(name, "target")
    if up == nil then return nil end
    local now, k, d = GetTime(), targetKey(), durationOf(name)
    local t = DRU.dotAt[name]
    local at
    if name == "Rend" then at = rendAt[k]
    elseif name == "Sunder Armor" then at = sunder[k] and sunder[k].last
    elseif t then at = t[k]
    elseif expires[name] then at = expires[name] - d end
    if up == false then
        local cast = DRU.classCastAt and DRU.classCastAt[name]
        if (at and now - at <= 1) or (cast and now - cast <= 1) then return nil end   -- still landing
        if name == "Rend" then rendAt[k] = nil
        elseif name == "Sunder Armor" then sunder[k] = nil
        elseif t and at and now - at < d + 1 then t[k] = now - d - 1 end   -- ran out early; "was on this mob" stays
        return "off"
    end
    local own = at and d - (now - at) or nil
    if own and own <= 0 then own = nil end
    local left = DRU.cdmSeconds(e, own)
    if left and (e.seconds or e.lo) and (not own or math.abs(own - left) > 0.05) then
        -- Tracked Bars knows better than our timer: set the timer by it, so the countdown runs on from there
        if name == "Rend" then rendAt[k] = now - (d - left)
        elseif name == "Sunder Armor" then if sunder[k] then sunder[k].last = now - (d - left) end
        elseif t then t[k] = now - (d - left) end
    end
    if name == "Sunder Armor" and e.count and sunder[k] then sunder[k].n = math.min(5, e.count) end
    local a = DRU.cdmAuras[name]
    if not a then a = { fromCooldownManager = true }; DRU.cdmAuras[name] = a end
    a.expirationTime, a.applications = left and now + left or nil, e.count
    return "on", a
end

local function targetDebuff(name)
    local real, a = DRU.debuffRead(name)
    if real ~= nil then return real, a end
    return DRU.cdmDebuff(name)
end

-- Out of combat the buff itself is readable: correct our timers and learn lengths.
local function readBuff(key)
    if InCombatLockdown() or not (C_UnitAuras and C_UnitAuras.GetAuraDataBySpellName) then return end
    for _, name in ipairs(GROUPS[key] or { key }) do
        local ok, a = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", name, "HELPFUL")
        if not ok or secret(a) or sectable(a) then return end   -- unreadable: keep our cast timer
        if a then
            if secret(a.expirationTime) or secret(a.duration) then return end
            if (a.duration or 0) > 0 then
                expires[key] = a.expirationTime
                DB.durations[name] = a.duration
            else
                expires[key] = math.huge
            end
            local who = a.sourceUnit
            DRU.buffOther[key] = (not secret(who) and type(who) == "string" and who ~= "player") or nil
            return
        end
    end
    expires[key] = 0   -- readable, and none of them is on you
    DRU.buffOther[key] = nil
end

local function readAll()
    for _, key in ipairs(READ[CLASS] or {}) do readBuff(key) end
end

-- any power type >= pct% (or < pct% with below); secret values go through a curve
function DRU.needPower(st, ptype, pct, below)
    if not st.ok then return end
    local r, m = UnitPower("player", ptype), UnitPowerMax("player", ptype)
    if not secret(r) and not secret(m) then
        local frac = (m and m > 0) and r / m or 0
        if below then need(st, frac < pct / 100) else need(st, frac >= pct / 100) end
        return
    end
    local cv = UnitPowerPercent and stepCurve("pw" .. ptype .. "_" .. pct .. tostring(below), below, pct / 100)
    if not cv then return end
    local ok, a = pcall(UnitPowerPercent, "player", ptype, false, cv)
    if ok then needAlpha(st, a) end
end
-- at least n combo points (cat form)
function DRU.needCP(st, n)
    if not st.ok then return end
    local c = UnitPower("player", DRU.COMBO)
    if not secret(c) then need(st, (c or 0) >= n) return end
    DRU.needPower(st, DRU.COMBO, n / 5 * 100 - 1, false)
end
-- our dot needs (re)applying: the real debuff when the game shares it, else our cast
-- timer. refresh = part of the duration left when it's worth refreshing (0 = let it end).
function DRU.dotGone(name, refresh)     -- plain true/false
    local t = DRU.dotAt[name]
    local at = t and t[targetKey()]
    local real, aura = targetDebuff(name)
    local d = durationOf(name)
    local now = GetTime()
    if real == "on" then
        local exp = aura and plain(aura.expirationTime, nil)
        return (exp and exp > 0 and exp - now <= d * refresh) and true or false
    elseif real == "off" then return not at or now - at > 1   -- 1s: it lands just after the cast
    end
    return not at or now - at > d * (1 - refresh)
end
function DRU.needDot(st, name, refresh)
    if not st.ok then return end
    need(st, DRU.dotGone(name, refresh))
end
-- unit health above pct% (below=false) or under pct% (below=true); unreadable = no block
function DRU.needUnitHP(st, unit, pct, below, requireKnown)
    if not st.ok then return end
    local h, m = UnitHealth(unit), UnitHealthMax(unit)
    if not secret(h) and not secret(m) then
        if m and m > 0 then
            if below then need(st, h / m < pct / 100) else need(st, h / m >= pct / 100) end
        elseif requireKnown then
            st.ok = false
        end
        return
    end
    local cv = UnitHealthPercent and stepCurve("uhp" .. unit .. pct .. tostring(below), below, pct / 100)
    if not cv then if requireKnown then st.ok = false end; return end
    local ok, a = pcall(UnitHealthPercent, unit, false, cv)
    if ok and (secret(a) or type(a) == "number") then needAlpha(st, a) elseif requireKnown then st.ok = false end
end

---------------------------------------------------------------------------
-- Rage gain per hit (only while rage is readable)
---------------------------------------------------------------------------
local lastRage, gains = nil, {}
local function onRage()
    local r = UnitPower("player", RAGE)
    if secret(r) then lastRage = nil return end
    if lastRage and r > lastRage then
        table.insert(gains, r - lastRage)
        if #gains > 8 then table.remove(gains, 1) end
    end
    lastRage = r
end
local function avgGain()
    if #gains == 0 then return nil end
    local s = 0
    for _, g in ipairs(gains) do s = s + g end
    return s / #gains
end

---------------------------------------------------------------------------
-- Enemy count + loose mobs from nameplates (turn enemy nameplates on: V)
---------------------------------------------------------------------------
local scanAt, scanN, scanLoose = 0, nil, nil
local scanMates = {}        -- reused list of group unit tokens
local scanEnemiesNow
local function scanEnemies()   -- counting nameplates 3x a second is plenty
    local now = GetTime()
    if now - scanAt >= 0.3 then scanAt = now; scanN, scanLoose = scanEnemiesNow() end
    return scanN, scanLoose
end
scanEnemiesNow = function()
    DRU.mockPlate, DRU.mockUnit, DRU.mockLabel, DRU.shoutCount = nil, nil, nil, 0
    DRU.mockHint = nil
    DRU.recoveryPlate, DRU.recoveryUnit = nil, nil
    if not (C_NamePlate and C_NamePlate.GetNamePlates) then return nil, nil end
    local ok, plates = pcall(C_NamePlate.GetNamePlates)
    if not ok or type(plates) ~= "table" or sectable(plates) then return nil, nil end
    local melee = spell["Sunder Armor"] or spell["Heroic Strike"] or spell["Holy Strike"] or spell["Crusader Strike"]
        or spell["Claw"] or spell["Maul"]
    if DRU.anyRange then melee = nil end
    local grouped = IsInGroup()
    -- your group, without you (for "is this mob hitting a friend?")
    local mates = scanMates
    wipe(mates)
    if grouped then
        if IsInRaid() then
            for i = 1, GetNumGroupMembers() do
                local m = "raid" .. i
                if not plain(UnitIsUnit(m, "player"), false) then mates[#mates + 1] = m end
            end
        else
            for i = 1, 4 do mates[#mates + 1] = "party" .. i end
        end
    end
    local rescue = CLASS == "WARRIOR" and grouped and plain(UnitAffectingCombat("player"), false)
        and ready("Taunt") ~= true
    local mock = rescue and not DB.off.mocking and spell["Mocking Blow"]
        and ready("Mocking Blow") ~= false
    local mockLabel
    if mock then
        if plain(usable("Mocking Blow")) ~= false then
            mockLabel = "MOCKING BLOW"
        else
            local stance = GetShapeshiftForm and plain(GetShapeshiftForm())
            local rage = plain(UnitPower("player", RAGE))
            if type(stance) == "number" and stance > 1 then
                mockLabel = "BATTLE STANCE"
            elseif type(rage) == "number" and rage < 10 then
                mockLabel = "NEED 10 RAGE"
            else
                mockLabel = "CHECK STANCE / RAGE"
            end
        end
    end
    local shout = rescue and not DB.off.rescueShout and spell["Challenging Shout"]
        and ready("Challenging Shout") ~= false and plain(usable("Challenging Shout")) ~= false
    local n, loose, unknown = 0, 0, false
    for _, p in ipairs(plates) do
        local u = p.namePlateUnitToken or (p.UnitFrame and p.UnitFrame.unit)
        if u and not secret(u) then
            local atk, dead = UnitCanAttack("player", u), UnitIsDead(u)
            if secret(atk) or secret(dead) then
                unknown = true
            elseif atk and not dead then
                -- Only mobs fighting YOU: you're on their threat list (you hit them or
                -- they're hitting you). Mobs fighting other players don't count.
                local s = UnitThreatSituation("player", u)
                local mine
                if secret(s) then
                    local cmb = UnitAffectingCombat(u)      -- locked: best guess
                    if secret(cmb) then unknown = true; mine = false else mine = cmb and true or false end
                else
                    mine = s ~= nil
                end
                if mine then
                    local inRange = true
                    if melee and C_Spell.IsSpellInRange then
                        local okR, r = pcall(C_Spell.IsSpellInRange, melee, u)
                        if okR and not secret(r) and r == false then inRange = false end
                    end
                    if inRange then n = n + 1 end
                end
                -- Loose = attacking someone in your group (they have its aggro), not you.
                if grouped then
                    for _, m in ipairs(mates) do
                        local ms = plain(UnitThreatSituation(m, u))
                        local victim = plain(UnitIsUnit(u .. "target", m)) == true
                        if not victim and plain(UnitIsUnit(u, "target")) == true then
                            victim = plain(UnitIsUnit("targettarget", m)) == true
                        end
                        if victim or (ms and ms >= 2) then
                            loose = loose + 1
                            if CLASS == "WARRIOR" and (victim or (not secret(s) and (s == nil or s < 2))) then
                                if not DRU.recoveryPlate or plain(UnitIsUnit(u, "target")) == true then
                                    DRU.recoveryPlate, DRU.recoveryUnit = p, u
                                end
                            end
                            if rescue and (victim or (not secret(s) and (s == nil or s < 2))) then
                                if mockLabel then
                                    DRU.mockHint = mockLabel == "MOCKING BLOW" and "CHECK MELEE RANGE" or mockLabel
                                end
                                if mockLabel and C_Spell.IsSpellInRange then
                                    local okRange, inRange = pcall(C_Spell.IsSpellInRange, spell["Mocking Blow"], u)
                                    local inMelee = okRange and plain(inRange) == true
                                    if not inMelee and melee and mockLabel ~= "MOCKING BLOW" then
                                        local okMelee, result = pcall(C_Spell.IsSpellInRange, melee, u)
                                        inMelee = okMelee and plain(result) == true
                                    end
                                    if inMelee and
                                        (not DRU.mockPlate or plain(UnitIsUnit(u, "target")) == true) then
                                        DRU.mockPlate, DRU.mockUnit, DRU.mockLabel = p, u, mockLabel
                                    end
                                end
                                if shout then
                                    local okDistance, squared, checked = pcall(UnitDistanceSquared, u)
                                    squared, checked = plain(squared), plain(checked)
                                    local close = okDistance and checked == true and type(squared) == "number"
                                        and squared >= 0 and squared <= 100
                                    if not (okDistance and checked == true and type(squared) == "number")
                                        and melee and C_Spell.IsSpellInRange then
                                        local okMelee, inMelee = pcall(C_Spell.IsSpellInRange, melee, u)
                                        close = okMelee and plain(inMelee) == true
                                    end
                                    if close then
                                        DRU.shoutCount = DRU.shoutCount + 1
                                    end
                                end
                            end
                            break
                        end
                    end
                end
            end
        end
    end
    if CLASS == "WARRIOR" and DBagsAlertsDebug and DBagsAlertsDebug.warriorScan and InCombatLockdown() then
        DBagsAlertsDebug.warriorScan(plates, loose, DRU.mockPlate ~= nil, DRU.shoutCount, rescue,
            spell, ready, usable, DB)
    end
    if unknown and n == 0 then return nil, nil end
    return n, grouped and loose or 0
end

---------------------------------------------------------------------------
-- Alerts. Order inside a row = priority (left = most important).
---------------------------------------------------------------------------
local ctx = {}
DBagsAlertsState = { ctx = ctx, partScale = DRU.partScale, geometry = DRU.geometry, ready = ready }
DBagsAlertsState.dru = DRU   -- read-only peek for /bb debug and testing
DBagsAlertsState.tankSetup = function()
    if CLASS == "PALADIN" then return DB and DB.tank ~= false end
    if CLASS == "DRUID" then return ctx.form == "bear" end
    if CLASS == "WARRIOR" then
        return spell["Shield Slam"] ~= nil or DRU.passive["Defiance"] == true
            or DRU.passive["Improved Revenge"] == true or DRU.passive["Shield Specialization"] == true
    end
    return false
end
-- Warrior damage spec (Fury or Arms talents, no tank talents). With dual spec the
-- spellbook changes on a swap, so this follows the spec you are in right now.
DRU.warDps = function()
    if CLASS ~= "WARRIOR" then return false end
    local dps = spell["Bloodthirst"] or spell["Death Wish"] or spell["Reckless Swings"]
        or spell["Mortal Strike"] or spell["Sweeping Strikes"]
    return dps and not DBagsAlertsState.tankSetup() and true or false
end
DRU.tankOnly = function(st) need(st, not DRU.warDps()) end   -- (no new top-level local: 200 limit)
-- Arms (Mortal Strike, or Sweeping Strikes without Bloodthirst) lives in Battle Stance: Overpower,
-- Sweeping Strikes and Rend need it (Icy Veins / Wowhead Forever Arms guides). Fury lives in Berserker.
DRU.warArms = function()
    -- Mortal Strike can stay in the spellbook without the talent (Blizzard, Nov 23 2026), so a Warrior
    -- with Bloodthirst is Fury whatever else the book says.
    return CLASS == "WARRIOR" and not spell["Bloodthirst"]
        and (spell["Mortal Strike"] or spell["Sweeping Strikes"]) and true or false
end
-- the stance the damage macros go back to
DRU.dpsStance = function()
    if spell["Berserker Stance"] and not DRU.warArms() then return "Berserker Stance" end
    return "Battle Stance"
end

local WARRIOR_ALERTS = {
    -- DANGER ROW
    { key = "lowhp", row = 1, label = "LOW HP", danger = true, icon = "Shield Wall",
      test = function(st)
          need(st, ctx.combat)
          -- Icy Veins: Shield Wall BEFORE the big hits, so warn earlier (50%) while getting hit a lot
          needLowHealth(st, (tankingHard and tankingHard()) and math.max(DB.lowHp, 50) or DB.lowHp)
          if st.ok and DRU.warDps() then
              -- no shield tools in a damage spec: Victory Rush heals 10% when it is up
              if spell["Victory Rush"] and ready("Victory Rush") == true and plain(usable("Victory Rush")) == true then
                  return "Victory Rush", "LOW HP: VICTORY RUSH"
              end
              return nil, "LOW HP"
          end
          if st.ok then
              local r = ready("Shield Wall")
              if spell["Shield Wall"] and r == true then return "Shield Wall", "SHIELD WALL" end
              r = ready("Last Stand")
              if spell["Last Stand"] and r == true then return "Last Stand", "LAST STAND" end
          end
      end },
    { key = "taunt", row = 1, label = "TAUNT", danger = true, icon = "Taunt",
      test = function(st)
          DRU.tankOnly(st)
          need(st, ctx.combat and ctx.group and ctx.hostile)
          need(st, ready("Taunt")); need(st, usable("Taunt"))
          if not st.ok then return end
          local isTanking = UnitDetailedThreatSituation("player", "target")
          need(st, isTanking, true)
      end },
    { key = "mocking", row = 1, label = "MOCKING BLOW", danger = true, icon = "Mocking Blow",
      test = function(st)
          DRU.tankOnly(st)
          need(st, ctx.combat and ctx.group and DRU.mockHint ~= nil)
          need(st, ready("Taunt"), true)
          need(st, ready("Mocking Blow"))
          if DRU.mockLabel == "MOCKING BLOW" then need(st, usable("Mocking Blow")) end
          if st.ok then return "Mocking Blow", DRU.mockLabel or DRU.mockHint end
      end },
    { key = "rescueShout", row = 1, label = "CHALLENGING SHOUT", danger = true, icon = "Challenging Shout",
      test = function(st)
          DRU.tankOnly(st)
          need(st, ctx.combat and ctx.group
              and (DRU.shoutCount or 0) >= (DB.shoutMinimum or 3))
          need(st, ready("Taunt"), true)
          need(st, ready("Challenging Shout"))
          need(st, usable("Challenging Shout"))
          if DRU.mockPlate and DRU.mockLabel == "MOCKING BLOW" then need(st, ready("Mocking Blow"), true) end
      end },
    { key = "kick", row = 1, label = "INTERRUPT", danger = true, icon = "Shield Bash",
      test = function(st)
          local k = spell["Shield Bash"] and "Shield Bash" or (spell["Pummel"] and "Pummel")
          need(st, k and ctx.combat and ctx.hostile)
          if not st.ok then return end
          need(st, ready(k)); need(st, usable(k))
          if not st.ok then return end
          local cname, _, _, _, _, _, _, notInt = UnitCastingInfo("target")
          if not cname then cname, _, _, _, _, _, notInt = UnitChannelInfo("target") end
          need(st, cname and true or false)
          need(st, notInt, true)
          return k
      end },
    { key = "loose", row = 1, label = "LOOSE", danger = true, icon = "Taunt",
      test = function(st)
          DRU.tankOnly(st)
          need(st, ctx.combat and ctx.group and (ctx.loose or 0) > 0)
          if st.ok then return nil, "LOOSE MOBS " .. ctx.loose end
      end },

    -- ACTION ROW
    { key = "block", row = 2, label = "SHIELD BLOCK", icon = "Shield Block",
      test = function(st)
          DRU.tankOnly(st)
          -- Off the GCD: a separate cue, not a replacement for your next attack.
          need(st, ctx.combat and ctx.hostile)
          need(st, UnitIsUnit("targettarget", "player"))
          need(st, ready("Shield Block")); need(st, usable("Shield Block"))
          if DRU.lux then return nil, "BLOCK" end
      end },
    { key = "revenge", row = 2, label = "REVENGE", icon = "Revenge",
      test = function(st)
          DRU.tankOnly(st)
          need(st, ctx.combat and ctx.hostile); need(st, ready("Revenge")); need(st, usable("Revenge"))
      end },
    { key = "slam", row = 2, label = "SHIELD SLAM", icon = "Shield Slam",
      test = function(st)
          DRU.tankOnly(st)
          need(st, ctx.combat and ctx.hostile); need(st, ready("Shield Slam")); need(st, usable("Shield Slam"))
      end },
    { key = "vrush", row = 2, label = "VICTORY RUSH", icon = "Victory Rush",
      test = function(st)
          need(st, ctx.hostile); need(st, ready("Victory Rush")); need(st, usable("Victory Rush"))
      end },
    { key = "clap", row = 2, label = "THUNDER CLAP", icon = "Thunder Clap",
      test = function(st)
          DRU.tankOnly(st)
          -- Icy Veins tank page: "Use it when ready" - one mob or a pack
          need(st, ctx.combat and ctx.hostile)
          need(st, ready("Thunder Clap")); need(st, usable("Thunder Clap"))
      end },
    { key = "demo", row = 2, label = "DEMO SHOUT", icon = "Demoralizing Shout",
      test = function(st)
          DRU.tankOnly(st)
          need(st, ctx.combat and ctx.hostile)
          if not st.ok then return end
          local real, aura = targetDebuff("Demoralizing Shout")
          local left = timeLeft("Demoralizing Shout")
          if real == "on" then
              local exp = plain(aura.expirationTime, nil)
              need(st, exp and exp > 0 and exp - GetTime() <= 5)
          elseif real == "off" then
              -- Allow the aura to land before showing the reminder again.
              need(st, left < durationOf("Demoralizing Shout") - 1)
          else need(st, left <= 5) end
          need(st, usable("Demoralizing Shout"))
          if (ctx.enemies or 0) < 2 and not ctx.elite then needTargetAbove(st, 40) end
      end },
    { key = "execute", row = 2, label = "EXECUTE", icon = "Execute",
      test = function(st)
          need(st, ctx.combat and ctx.hostile); need(st, ready("Execute")); need(st, usable("Execute"))
      end },
    { key = "cleave", row = 2, label = "CLEAVE", icon = "Cleave",
      test = function(st)
          need(st, ctx.combat and ctx.hostile and spell["Cleave"] and (ctx.enemies or 0) >= 2)
          if not st.ok then return end
          need(st, usable("Cleave"))
          need(st, IsCurrentSpell(spell["Cleave"]), true)
          -- Extra threat on two enemies; leave a buffer for Block and core attacks.
          -- Fury: Cleave above 60 rage (Wowhead Forever fury rotation).
          local reserve = (DRU.warDps() or spell["Shield Slam"] or (tankingHard and tankingHard())) and 60 or 40
          needRage(st, reserve, false)
      end },
    { key = "dump", row = 2, label = "SPEND RAGE", icon = "Heroic Strike",
      test = function(st)
          local name = "Heroic Strike"
          need(st, ctx.combat and ctx.hostile and spell[name])
          need(st, (ctx.enemies or 0) < 2 or not spell["Cleave"])
          if not st.ok then return end
          local queued = IsCurrentSpell(spell[name])
          need(st, queued, true)          -- already queued? then stay quiet
          need(st, usable(name))
          needRage(st, spendLine and spendLine() or DB.dumpAt, false)
          return name, "HEROIC STRIKE"
      end },
    { key = "sunder", row = 2, label = "SUNDER", icon = "Sunder Armor",
      test = function(st)
          DRU.tankOnly(st)
          need(st, ctx.combat and ctx.hostile)
          if not st.ok then return end
          local s = sunder[targetKey()]
          local stacks = (s and GetTime() - s.last < durationOf("Sunder Armor")) and s.n or 0
          local left = s and durationOf("Sunder Armor") - (GetTime() - s.last)
          local real, aura = targetDebuff("Sunder Armor")          -- real stacks when readable
          if real == "off" then stacks, left = 0, nil
          elseif real == "on" then
              stacks = plain(aura.applications, stacks) or stacks
              local exp = plain(aura.expirationTime, nil)
              if exp then left = exp > 0 and exp - GetTime() or nil end
          end
          local goal = ctx.elite and 5 or DB.sunderGoal
          local refresh = stacks >= goal and left and left > 0 and left <= 5
          need(st, stacks < goal or refresh)
          need(st, usable("Sunder Armor"))
          needTargetAbove(st, 30)
          if st.ok then return nil, refresh and "REFRESH SUNDER" or "SUNDER " .. stacks .. "/" .. goal end
      end },
    { key = "rend", row = 2, label = "REND", icon = "Rend",
      test = function(st)
          -- tanks, and Arms: Bloodthrill lets your swings on a bleeding enemy light Overpower
          need(st, not DRU.warDps() or DRU.warArms())
          need(st, ctx.combat and ctx.hostile and not ctx.bleedImmune)
          if not st.ok then return end
          local at = rendAt[targetKey()]
          local real, aura = targetDebuff("Rend")                 -- the truth, when the game shares it
          local d = durationOf("Rend")
          if real == "on" then                                     -- refresh in the pandemic window (30% left)
              local exp = aura and plain(aura.expirationTime, nil)
              need(st, exp and exp > 0 and exp - GetTime() <= d * 0.3)
          elseif real == "off" then need(st, not at or GetTime() - at > 1)   -- 1s: it lands just after the cast
          else need(st, not at or GetTime() - at > d * 0.7) end
          need(st, usable("Rend"))
          needTargetAbove(st, 40)        -- not on a mob that is about to die
      end },
    { key = "shout", row = 2, label = "BATTLE SHOUT", icon = "Battle Shout",
      test = function(st)
          need(st, DB.buffNag == false)   -- the buff reminder icon shows it instead (no doubles)
          need(st, spell["Battle Shout"] and timeLeft("Battle Shout") <= 10 and not IsMounted())
          need(st, usable("Battle Shout"))
      end },
    { key = "bloodrage", row = 2, label = "BLOODRAGE", icon = "Bloodrage",
      test = function(st)
          -- It costs health. Keep the prompt quiet at the player's low-health threshold.
          DRU.needUnitHP(st, "player", math.max(35, DB.lowHp), false, true)
          need(st, ready("Bloodrage")); need(st, usable("Bloodrage"))
          if not st.ok then return end
          if ctx.combat then needRage(st, DRU.goreOut() and 80 or 20, true) else need(st, ctx.hostile) end
      end },

    -- FURY (Icy Veins WoW Forever fury-warrior rotation + leveling pages, Wowhead Forever
    -- fury rotation, read 2026-11-26). Single target: Whirlwind on cooldown, Bloodthirst,
    -- Execute under 20%, Overpower only when low on rage. Off the GCD: Death Wish on tough
    -- fights, Reckless Swings above 30% health, Berserker Rage when you need rage.
    { key = "fWhirl", row = 2, label = "WHIRLWIND", icon = "Whirlwind",
      test = function(st)
          need(st, DRU.warDps() and ctx.combat and ctx.hostile and spell["Whirlwind"])
          -- Arms leaves Battle Stance for it only on 3 or more (Icy Veins Arms, Dec 17 2026)
          need(st, not DRU.warArms() or (ctx.enemies or 0) >= 3)
          need(st, ready("Whirlwind")); need(st, usable("Whirlwind"))
      end },
    { key = "fBlood", row = 2, label = "BLOODTHIRST", icon = "Bloodthirst",
      test = function(st)
          need(st, DRU.warDps() and ctx.combat and ctx.hostile and spell["Bloodthirst"])
          need(st, ready("Bloodthirst")); need(st, usable("Bloodthirst"))
      end },
    { key = "fOver", row = 2, label = "OVERPOWER", icon = "Overpower",
      test = function(st)
          -- Only when the game lights the button (a dodge, or Bloodthrill). Fury: also under 25 rage.
          need(st, DRU.warDps() and ctx.combat and ctx.hostile and spell["Overpower"])
          need(st, (DRU.classGlow and DRU.classGlow["Overpower"]) or plain(usable("Overpower")) == true)
          need(st, ready("Overpower"))
          if not DRU.warArms() then needRage(st, 25, true) end
      end },
    -- ARMS (Icy Veins Arms rotation Dec 17 2026, Wowhead Arms rotation Dec 21 2026). Rend, then Spearing
    -- Strike (gives 15 rage since Dec 15), Overpower, Mortal Strike, Execute, Slam. Packs: Sweeping Strikes.
    { key = "aSpear", row = 2, label = "SPEARING STRIKE", icon = "Spearing Strike",
      test = function(st)
          need(st, DRU.warDps() and ctx.combat and ctx.hostile and spell["Spearing Strike"])
          need(st, ready("Spearing Strike")); need(st, usable("Spearing Strike"))
          needRage(st, DRU.warArms() and 81 or 25, true)      -- it makes rage: not when you are full
      end },
    { key = "aMortal", row = 2, label = "MORTAL STRIKE", icon = "Mortal Strike",
      test = function(st)
          need(st, DRU.warDps() and DRU.warArms() and ctx.combat and ctx.hostile and spell["Mortal Strike"])
          need(st, ready("Mortal Strike")); need(st, usable("Mortal Strike"))
      end },
    { key = "aSlam", row = 2, label = "SLAM", icon = "Slam",
      test = function(st)
          need(st, DRU.warDps() and DRU.warArms() and ctx.combat and ctx.hostile and spell["Slam"])
          need(st, not DRU.kit.moving())                      -- it has a cast time
          need(st, ready("Slam")); need(st, usable("Slam"))
      end },
    { key = "aSweep", row = 2, label = "SWEEPING STRIKES", icon = "Sweeping Strikes",
      test = function(st)
          need(st, DRU.warDps() and DRU.warArms() and ctx.combat and ctx.hostile and spell["Sweeping Strikes"])
          need(st, (ctx.enemies or 0) >= 2)
          need(st, ready("Sweeping Strikes")); need(st, usable("Sweeping Strikes"))
      end },
    { key = "fDeath", row = 2, label = "DEATH WISH", icon = "Death Wish",
      test = function(st)
          need(st, DRU.warDps() and ctx.combat and ctx.hostile and spell["Death Wish"])
          need(st, ctx.elite or (ctx.enemies or 0) >= 2)
          need(st, ready("Death Wish")); need(st, usable("Death Wish"))
      end },
    { key = "fReck", row = 2, label = "RECKLESS SWINGS", icon = "Reckless Swings",
      test = function(st)
          -- it costs health: only above 30% (Wowhead Forever fury leveling tips)
          need(st, DRU.warDps() and ctx.combat and ctx.hostile and spell["Reckless Swings"])
          DRU.needUnitHP(st, "player", math.max(30, DB.lowHp), false, true)
          need(st, ready("Reckless Swings")); need(st, usable("Reckless Swings"))
          if DRU.warArms() then needRage(st, 40, true) end    -- Arms: only when you need the rage
      end },
    { key = "fBerserk", row = 2, label = "BERSERKER RAGE", icon = "Berserker Rage",
      test = function(st)
          -- with Improved Berserker Rage it gives rage: press it when you are low
          -- (Gore Drinker: at any rage, when its healing hits are used up)
          local gore = DRU.goreOut()
          need(st, DRU.warDps() and ctx.combat and ctx.hostile and spell["Berserker Rage"]
              and (gore or DRU.passive["Improved Berserker Rage"] == true))
          need(st, ready("Berserker Rage")); need(st, usable("Berserker Rage"))
          if not gore then needRage(st, 30, true) end
      end },
}

-- A talent you took: by its name in the spellbook, else by its spell id.
function DRU.talent(name, id)
    if DRU.passive[name] then return true end
    local known = (C_SpellBook and C_SpellBook.IsSpellKnown) or IsPlayerSpell
    local ok, has = pcall(known or function() end, id)
    return ok and plain(has, false) == true
end
-- Fury's Gore Drinker: these buttons make your next 3 hits heal you, for 8 seconds at most. True when none of
-- them was pressed lately, so Bloodrage or Berserker Rage brings it back (Wowhead Fury leveling, Dec 2026).
-- 6 seconds is ours: three hits are usually gone by then.
function DRU.goreOut()
    if not (DRU.warDps() and not DRU.warArms() and DRU.talent("Gore Drinker", 1323967)) then return false end
    for _, n in ipairs({ "Bloodthirst", "Bloodrage", "Berserker Rage", "Death Wish", "Reckless Swings" }) do
        local at = DRU.classCastAt[n]
        if at and GetTime() - at < 6 then return false end
    end
    return true
end

-- First spell in the list that you know (and, if wanted, that is ready right now).
local function firstKnown(list, mustBeReady)
    for _, n in ipairs(list) do
        if spell[n] and (not mustBeReady or ready(n) == true) then return n end
    end
end

local SEAL_TANK = { "Seal of Fury", "Seal of Righteousness" }
local SEAL_DPS = { "Seal of Righteousness", "Seal of Command", "Seal of Fury" }
local BLESS_TANK = { "Blessing of Sanctuary", "Blessing of Kings", "Blessing of Might" }
local BLESS_DPS = { "Blessing of Might", "Blessing of Kings", "Blessing of Sanctuary" }
local AURAS = { "Devotion Aura", "Retribution Aura" }
local PALLY_SAVES = { "Templar's Bulwark", "Divine Protection", "Divine Shield", "Lay on Hands" }
local PALLY_TAUNTS = { "Hand of Reckoning", "Righteous Defense" }
local PALLY_KICKS = { "Rebuke", "Hammer of Justice" }

local PALADIN_ALERTS = {
    -- DANGER ROW
    { key = "lowhp", row = 1, label = "LOW HP", danger = true, icon = "Templar's Bulwark",
      test = function(st)
          need(st, ctx.combat)
          needLowHealth(st, DB.lowHp)
          if st.ok then
              local n = firstKnown(PALLY_SAVES, true)
              if n then return n, n:upper() end
          end
      end },
    { key = "taunt", row = 1, label = "TAUNT", danger = true, icon = "Judgement",
      test = function(st)
          -- Righteous Defense / Hand of Reckoning if you have them, else Judgement (taunts with Seal of Fury).
          local t = firstKnown(PALLY_TAUNTS)
          local judge = not t
          t = t or "Judgement"
          -- Icy Veins: Swift Judgement is the backup taunt while Judgement is on cooldown
          if judge and ready("Judgement") ~= true and spell["Swift Judgement"] and ready("Swift Judgement") == true then
              t = "Swift Judgement"
          end
          need(st, ctx.combat and ctx.group and ctx.hostile and spell[t])
          if judge then need(st, timeLeft("SEAL") > 0) end
          need(st, ready(t)); need(st, usable(t))
          if not st.ok then return end
          local isTanking = UnitDetailedThreatSituation("player", "target")
          need(st, isTanking, true)
          return t, judge and "TAUNT (JUDGE)" or "TAUNT"
      end },
    { key = "kick", row = 1, label = "STUN IT", danger = true, icon = "Hammer of Justice",
      test = function(st)
          local k = firstKnown(PALLY_KICKS)
          need(st, k and ctx.combat and ctx.hostile)
          if not st.ok then return end
          need(st, ready(k)); need(st, usable(k))
          if not st.ok then return end
          local cname, _, _, _, _, _, _, notInt = UnitCastingInfo("target")
          if not cname then cname, _, _, _, _, _, notInt = UnitChannelInfo("target") end
          need(st, cname and true or false)
          need(st, notInt, true)
          return k, k == "Rebuke" and "INTERRUPT" or "STUN IT"
      end },
    { key = "loose", row = 1, label = "LOOSE", danger = true, icon = "Judgement",
      test = function(st)
          need(st, ctx.combat and ctx.group and (ctx.loose or 0) > 0)
          if st.ok then return nil, "LOOSE MOBS " .. ctx.loose end
      end },

    -- ACTION ROW
    { key = "rfury", row = 2, label = "RIGHTEOUS FURY", icon = "Righteous Fury",
      test = function(st)
          -- before a pull: 5 minutes left is too little, it is most of your threat (Method Prot, Dec 2026)
          local low = (not ctx.combat and ctx.hostile) and 300 or 10
          need(st, DB.tank and spell["Righteous Fury"] and timeLeft("Righteous Fury") <= low and not IsMounted())
          need(st, usable("Righteous Fury"))
      end },
    { key = "seal", row = 2, label = "SEAL", icon = "Seal of Righteousness",
      test = function(st)
          local s = firstKnown(DB.tank and SEAL_TANK or SEAL_DPS)
          need(st, s and timeLeft("SEAL") <= 2 and (ctx.combat or ctx.hostile))
          if not st.ok then return end
          need(st, usable(s))
          return s, s == "Seal of Fury" and "SEAL (FURY)" or "SEAL"
      end },
    { key = "holyshield", row = 2, label = "HOLY SHIELD", icon = "Holy Shield",
      test = function(st)
          need(st, ctx.combat and ctx.hostile and timeLeft("Holy Shield") <= 0.5)
          need(st, ready("Holy Shield")); need(st, usable("Holy Shield"))
      end },
    { key = "swift", row = 2, label = "SWIFT JUDGE", icon = "Swift Judgement",
      test = function(st)
          need(st, ctx.combat and ctx.hostile); need(st, ready("Swift Judgement")); need(st, usable("Swift Judgement"))
      end },
    { key = "judge", row = 2, label = "JUDGE", icon = "Judgement",
      test = function(st)
          need(st, ctx.combat and ctx.hostile and timeLeft("SEAL") > 0)
          need(st, ready("Judgement")); need(st, usable("Judgement"))
      end },
    { key = "consecrate", row = 2, label = "CONSECRATE", icon = "Consecration",
      test = function(st)
          -- Icy Veins: as much as mana allows. Packs: from 25% mana. One mob: from 50%.
          need(st, ctx.combat and ctx.hostile and timeLeft("Consecration") <= 0)
          need(st, ready("Consecration")); need(st, usable("Consecration"))
          needRage(st, ((ctx.enemies or 0) >= 2 or ctx.elite) and 25 or 50, false)
      end },
    { key = "holystrike", row = 2, label = "HOLY STRIKE", icon = "Holy Strike",
      test = function(st)
          need(st, ctx.combat and ctx.hostile); need(st, ready("Holy Strike")); need(st, usable("Holy Strike"))
      end },
    { key = "exorcism", row = 2, label = "EXORCISM", icon = "Exorcism",
      test = function(st)
          need(st, ctx.combat and ctx.hostile and (ctx.ctype == "Undead" or ctx.ctype == "Demon"))
          need(st, ready("Exorcism")); need(st, usable("Exorcism"))
      end },
    { key = "wrath", row = 2, label = "HAMMER OF WRATH", icon = "Hammer of Wrath",
      test = function(st)
          -- has a cast time: Icy Veins says only when you're not tanking
          need(st, ctx.combat and ctx.hostile and not DB.tank)
          need(st, ready("Hammer of Wrath")); need(st, usable("Hammer of Wrath"))
      end },
    { key = "lowmana", row = 2, label = "LOW MANA", icon = "Seal of Wisdom",
      test = function(st)
          need(st, ctx.combat)
          needRage(st, DB.lowMana, true)
      end },
    { key = "bless", row = 2, label = "BLESSING", icon = "Blessing of Might",
      test = function(st)
          local b = firstKnown(DB.tank and BLESS_TANK or BLESS_DPS)
          need(st, b and timeLeft("BLESSING") <= 10 and not IsMounted())
          if not st.ok then return end
          need(st, usable(b))
          return b
      end },
    { key = "aura", row = 2, label = "AURA", icon = "Devotion Aura",
      test = function(st)
          local a = firstKnown(AURAS)
          need(st, a and timeLeft("AURA") <= 0)
          return a
      end },
    -- Holy: one ally carries your Oath for an hour. Only between fights, in a group, when nobody has it.
    { key = "oath", row = 2, label = "OATH OF LIGHT", icon = "Oath of Light",
      test = function(st)
          need(st, spell["Oath of Light"] and ctx.group and not ctx.combat and not IsMounted())
          if not st.ok then return end
          need(st, DRU.oathMissing()); need(st, usable("Oath of Light"))
      end },
}
-- true only when every group member could be read and none has your Oath (read every 2 seconds)
do
    local at, missing = -10, false
    local function read()
        local raid = IsInRaid()
        for i = 0, raid and GetNumGroupMembers() or 4 do
            local unit = i == 0 and "player" or (raid and "raid" or "party") .. i
            if i == 0 or plain(UnitExists(unit)) == true then
                -- someone far away can't be read: then we don't know, so no reminder
                if i > 0 and plain(UnitIsVisible(unit)) ~= true then return false end
                if DRU.kit.aura(unit, "Oath of Light", "HELPFUL|PLAYER") ~= false then return false end
            end
        end
        return true
    end
    function DRU.oathMissing()
        local now = GetTime()
        if now - at >= 2 then at, missing = now, read() end
        return missing
    end
end

-- Druid: every alert checks your form, so Bear / Cat / caster each get their own
-- rotation. Order and rules: Icy Veins WoW Forever Feral, Balance and Restoration
-- leveling guides (Nov 2026).
local function inForm(f) return ctx.form == f end
local function castingTarget(st)
    local cname, _, _, _, _, _, _, notInt = UnitCastingInfo("target")
    if not cname then cname, _, _, _, _, _, notInt = UnitChannelInfo("target") end
    need(st, cname and true or false)
    need(st, notInt, true)
end
local DRUID_ALERTS = {
    -- DANGER ROW
    { key = "lowhp", row = 1, label = "LOW HP", danger = true, icon = "Barkskin",
      test = function(st)
          need(st, ctx.combat)
          needLowHealth(st, (inForm("bear") and tankingHard and tankingHard()) and math.max(DB.lowHp, 50) or DB.lowHp)
          if st.ok then
              local list = inForm("bear") and { "Frenzied Regeneration", "Barkskin" }
                  or inForm("cat") and { "Barkskin" } or { "Barkskin", "Regrowth" }
              local n = firstKnown(list, true)
              if n then return n, n:upper() end
          end
      end },
    { key = "kick", row = 1, label = "STOP CAST", danger = true, icon = "Bash",
      test = function(st)
          local k = firstKnown({ "Bash", "Feral Charge" }, true)
          need(st, inForm("bear") and k and ctx.combat and ctx.hostile)
          if not st.ok then return end
          need(st, usable(k))
          castingTarget(st)
          return k, "STOP CAST"
      end },
    { key = "taunt", row = 1, label = "GROWL", danger = true, icon = "Growl",
      test = function(st)
          need(st, inForm("bear") and ctx.combat and ctx.group and ctx.hostile and spell["Growl"])
          need(st, ready("Growl")); need(st, usable("Growl"))
          if not st.ok then return end
          local isTanking = UnitDetailedThreatSituation("player", "target")
          need(st, isTanking, true)
      end },
    { key = "loose", row = 1, label = "LOOSE", danger = true, icon = "Growl",
      test = function(st)
          need(st, inForm("bear") and ctx.combat and ctx.group and (ctx.loose or 0) > 0)
          if st.ok then return nil, "LOOSE MOBS " .. ctx.loose end
      end },

    -- CAT: open from Prowl, Rip at 4+ points, keep Rake up, Claw (Shred when behind)
    { key = "copen", row = 2, label = "OPENER", icon = "Ravage",
      test = function(st)
          local n = firstKnown({ "Ravage", "Shred" })
          need(st, inForm("cat") and ctx.stealth and ctx.hostile and n)
          if not st.ok then return end
          need(st, usable(n))
          return n, n:upper()
      end },
    { key = "rip", row = 2, label = "RIP", icon = "Rip",
      test = function(st)
          need(st, inForm("cat") and ctx.combat and ctx.hostile and spell["Rip"] and not ctx.bleedImmune)
          DRU.needCP(st, 4)
          DRU.needDot(st, "Rip", 0)
          need(st, usable("Rip"))
          if not ctx.elite then needTargetAbove(st, 40) end    -- only if the mob will live a while
      end },
    { key = "rake", row = 2, label = "RAKE", icon = "Rake",
      test = function(st)
          need(st, inForm("cat") and ctx.combat and ctx.hostile and spell["Rake"] and not ctx.bleedImmune)
          DRU.needDot(st, "Rake", 0)                           -- don't refresh it early
          need(st, usable("Rake"))
          if not ctx.elite then needTargetAbove(st, 30) end
      end },
    { key = "fbite", row = 2, label = "BITE", icon = "Ferocious Bite",
      test = function(st)
          -- 5 points and Rip is already on: spend them so they aren't wasted
          need(st, inForm("cat") and ctx.combat and ctx.hostile and spell["Ferocious Bite"])
          DRU.needCP(st, 5)
          need(st, usable("Ferocious Bite"))
      end },
    { key = "cfill", row = 2, label = "CLAW", icon = "Claw",
      test = function(st)
          -- Shred needs you behind the mob: only when someone else tanks (in a group)
          local n = (ctx.group and spell["Shred"]) and "Shred" or (spell["Claw"] and "Claw") or nil
          need(st, inForm("cat") and ctx.combat and ctx.hostile and n)
          if not st.ok then return end
          need(st, usable(n))
          return n, n:upper()
      end },
    { key = "shift", row = 2, label = "SHIFTING POWER", icon = "Shifting Power",
      test = function(st)
          need(st, inForm("cat") and ctx.combat and spell["Shifting Power"])
          need(st, ready("Shifting Power")); need(st, usable("Shifting Power"))
          DRU.needPower(st, DRU.ENERGY, 50, true)              -- on cooldown below 50 energy
      end },

    -- BEAR: Primal Bite on cooldown, Lacerate (one mob) / Swipe (packs), Maul for extra rage
    { key = "primal", row = 2, label = "PRIMAL BITE", icon = "Primal Bite",
      test = function(st)
          need(st, inForm("bear") and ctx.combat and ctx.hostile and spell["Primal Bite"])
          need(st, ready("Primal Bite")); need(st, usable("Primal Bite"))
      end },
    { key = "bfill", row = 2, label = "SWIPE", icon = "Swipe",
      test = function(st)
          local many = (ctx.enemies or 0) >= 2
          -- Lacerate is a bleed: Swipe on enemies that cannot bleed
          local n = (not many and spell["Lacerate"] and not ctx.bleedImmune) and "Lacerate" or (spell["Swipe"] and "Swipe") or nil
          need(st, inForm("bear") and ctx.combat and ctx.hostile and n)
          if not st.ok then return end
          need(st, ready(n)); need(st, usable(n))
          return n, n:upper()
      end },
    { key = "maul", row = 2, label = "MAUL", icon = "Maul",
      test = function(st)
          need(st, inForm("bear") and ctx.combat and ctx.hostile and spell["Maul"])
          if not st.ok then return end
          need(st, IsCurrentSpell(spell["Maul"]), true)        -- not already queued
          need(st, usable("Maul"))
          -- 35 rage on one enemy, 50 on a pack (Icy Veins, Wowhead and Method bear pages)
          needRage(st, (ctx.enemies or 0) >= 2 and 50 or 35, false)
      end },
    { key = "enrage", row = 2, label = "ENRAGE", icon = "Enrage",
      test = function(st)
          need(st, inForm("bear") and spell["Enrage"] and (ctx.combat or ctx.hostile))
          need(st, ready("Enrage")); need(st, usable("Enrage"))
          if st.ok and ctx.combat then needRage(st, 30, true) end
      end },
    { key = "roar", row = 2, label = "DEMO ROAR", icon = "Demoralizing Roar",
      test = function(st)
          need(st, inForm("bear") and ctx.combat and ctx.hostile and ((ctx.enemies or 0) >= 2 or ctx.elite))
          need(st, spell["Demoralizing Roar"] and timeLeft("Demoralizing Roar") <= durationOf("Demoralizing Roar") * 0.3)
          need(st, usable("Demoralizing Roar"))
      end },
    { key = "ffire", row = 2, label = "FAERIE FIRE", icon = "Faerie Fire",
      test = function(st)
          local n = spell["Faerie Fire (Feral)"] and "Faerie Fire (Feral)" or "Faerie Fire"
          need(st, (inForm("bear") or inForm("cat")) and ctx.combat and ctx.hostile and spell[n] and not ctx.stealth)
          DRU.needDot(st, n, 0.1)
          need(st, ready(n)); need(st, usable(n))
          needTargetAbove(st, 30)
          return n, "FAERIE FIRE"
      end },

    -- CASTER (Balance / Restoration while leveling): Moonfire + Insect Swarm, Wrath filler
    { key = "hurricane", row = 2, label = "HURRICANE", icon = "Hurricane",
      test = function(st)
          -- Balance (Eclipse) from 4 enemies (Wowhead); others from 3
          need(st, inForm("caster") and ctx.combat and ctx.hostile and spell["Hurricane"]
              and (ctx.enemies or 0) >= (DRU.passive["Eclipse"] and 4 or 3))
          need(st, ready("Hurricane")); need(st, usable("Hurricane"))
      end },
    { key = "moonfire", row = 2, label = "MOONFIRE", icon = "Moonfire",
      test = function(st)
          need(st, inForm("caster") and ctx.combat and ctx.hostile and spell["Moonfire"])
          DRU.needDot(st, "Moonfire", 0.3)
          need(st, usable("Moonfire"))
          needTargetAbove(st, 25)
      end },
    { key = "insect", row = 2, label = "INSECT SWARM", icon = "Insect Swarm",
      test = function(st)
          need(st, inForm("caster") and ctx.combat and ctx.hostile and spell["Insect Swarm"])
          DRU.needDot(st, "Insect Swarm", 0.3)
          need(st, ready("Insect Swarm")); need(st, usable("Insect Swarm"))
          needTargetAbove(st, 25)
      end },
    -- Balance: a Wrath that lands stores Eclipse charges, and Starfire spends them (Wowhead, Icy Veins, Method)
    { key = "starfire", row = 2, label = "STARFIRE", icon = "Starfire",
      test = function(st)
          need(st, inForm("caster") and ctx.combat and ctx.hostile and spell["Starfire"])
          if not st.ok then return end
          need(st, DRU.proc("Eclipse", "Starfire")); need(st, usable("Starfire"))
      end },
    { key = "wrath", row = 2, label = "WRATH", icon = "Wrath",
      test = function(st)
          need(st, inForm("caster") and ctx.combat and ctx.hostile and spell["Wrath"])
          need(st, usable("Wrath"))
      end },

    -- UPKEEP: Mark of the Wild + Thorns always, Rejuvenation on yourself before a pull
    { key = "rejuv", row = 2, label = "REJUV", icon = "Rejuvenation",
      test = function(st)
          need(st, inForm("caster") and not ctx.combat and ctx.hostile and spell["Rejuvenation"])
          need(st, timeLeft("Rejuvenation") <= 0)
          need(st, usable("Rejuvenation"))
      end },
    { key = "motw", row = 2, label = "MARK", icon = "Mark of the Wild",
      test = function(st)
          need(st, spell["Mark of the Wild"] and timeLeft("MOTW") <= 60 and not IsMounted())
          if ctx.combat then need(st, usable("Mark of the Wild")) end
      end },
    { key = "thorns", row = 2, label = "THORNS", icon = "Thorns",
      test = function(st)
          need(st, spell["Thorns"] and timeLeft("Thorns") <= 30 and not IsMounted())
          if ctx.combat then need(st, usable("Thorns")) end
      end },

    -- EXTRA (caster)
    { key = "innervate", row = 2, label = "INNERVATE", icon = "Innervate",
      test = function(st)
          need(st, inForm("caster") and ctx.combat and spell["Innervate"])
          need(st, ready("Innervate")); need(st, usable("Innervate"))
          needRage(st, 40, true)                               -- mana in caster form
      end },
    { key = "grasp", row = 2, label = "NATURE'S GRASP", icon = "Nature's Grasp",
      test = function(st)
          need(st, inForm("caster") and ctx.combat and (ctx.enemies or 0) >= 2 and spell["Nature's Grasp"])
          need(st, ready("Nature's Grasp")); need(st, usable("Nature's Grasp"))
      end },
    { key = "lowmana", row = 2, label = "LOW MANA", icon = "Innervate",
      test = function(st)
          need(st, inForm("caster") and ctx.combat)
          needRage(st, DB.lowMana, true)
      end },
}

-- Warlock: Icy Veins WoW Forever Affliction, Demonology and Destruction leveling
-- guides (Nov 2026). DoTs only on mobs that will live, Life Tap when health is
-- fine, Drain Soul for shards, pet out unless Demonic Sacrifice is on you.
do
    -- bags: Soul Shards + your Healthstone (read at most once a second)
    DRU.SHARD = 6265
    DRU.HS_IDS = { [5512] = true, [19004] = true, [19005] = true, [5511] = true, [19006] = true, [19007] = true,
        [5509] = true, [19008] = true, [19009] = true, [5510] = true, [19010] = true, [19011] = true,
        [9421] = true, [19012] = true, [19013] = true }
    DRU.icons.Healthstone = "Interface\\Icons\\INV_Stone_04"
    local bagAt, shards, hsID = -10, 0, nil
    local function nameOf(info, id)
        local n = info.itemName
        if type(n) ~= "string" or secret(n) then
            local ok, n2 = pcall(C_Item.GetItemInfo, id)
            n = ok and n2 or nil
        end
        if type(n) == "string" and not secret(n) then return n end
    end
    function DRU.bags()
        local now = GetTime()
        if now - bagAt < 1 then return shards, hsID end
        bagAt = now
        local s, hs, icon = 0, nil, nil
        if C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerItemInfo then
            for bag = 0, 5 do              -- 5 = reagent bag slot (soul shard bag)
                local okN, n = pcall(C_Container.GetContainerNumSlots, bag)
                n = okN and plain(n, 0) or 0
                for slot = 1, (type(n) == "number" and n or 0) do
                    local ok, info = pcall(C_Container.GetContainerItemInfo, bag, slot)
                    if ok and type(info) == "table" and not sectable(info) and info.itemID and not secret(info.itemID) then
                        local id = info.itemID
                        local nm = nameOf(info, id)
                        if id == DRU.SHARD or nm == "Soul Shard" then
                            s = s + (plain(info.stackCount, 1) or 1)
                        elseif DRU.HS_IDS[id] or (nm and nm:find("Healthstone")) then
                            hs, icon = id, plain(info.iconFileID, nil)
                        end
                    end
                end
            end
        end
        shards, hsID = s, hs
        if icon then DRU.icons.Healthstone = icon end
        return shards, hsID
    end
    local function hsReady()
        local _, id = DRU.bags()
        if not id then return false end
        local getCD = C_Container and C_Container.GetItemCooldown
        if getCD then
            local ok, _, d = pcall(getCD, id)
            if ok and not secret(d) and d and d > 1.5 then return false end
        end
        return true
    end
    function DRU.eating()
        if not C_UnitAuras or not C_UnitAuras.GetAuraDataBySpellName then return false end
        for _, n in ipairs({ "Food", "Drink", "Food & Drink", "Refreshment" }) do
            local ok, a = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", n, "HELPFUL")
            if ok and a ~= nil then return true end
        end
        return false
    end

    function DRU.havePet()
        local e = UnitExists("pet")
        if secret(e) then return true end
        if not e then return false end
        local d = UnitIsDead("pet")
        if secret(d) then return true end
        return not d
    end
    local function trivial()
        local ok, t = pcall(UnitIsTrivial or function() return false end, "target")
        return ok and plain(t, false) == true
    end
    local function demo() return spell["Soul Link"] or DRU.passive["Demonic Brand"] end
    local function sAndF() return DRU.passive["Shadow and Flame"] end
    -- Affliction = more than half your talent points in Affliction (read at most every 5 sec).
    -- Forever keeps talents in one C_Traits tree (Warlock = 1116); the old GetTalentTabInfo
    -- reports no tabs there. Affliction's nodes are listed so we can count its points.
    local AFF_NODES = { 105921, 105925, 105924, 105923, 105922, 105920, 105919, 105918, 105916,
        105917, 110876, 105914, 105913, 105912, 105911, 105910, 105909 }
    local affAt, affIs = -10, false
    local function traitPoints()
        if not (C_Traits and C_Traits.GetNodeInfo and C_Traits.GetTreeNodes and C_ClassTalents
            and C_ClassTalents.GetActiveConfigID) then return nil end
        local okC, cfg = pcall(C_ClassTalents.GetActiveConfigID)
        if not okC or type(cfg) ~= "number" or secret(cfg) then return nil end
        local function rank(id)
            local ok, n = pcall(C_Traits.GetNodeInfo, cfg, id)
            if not ok or type(n) ~= "table" or sectable(n) then return 0 end
            local r = n.activeRank or n.ranksPurchased or n.currentRank
            return (type(r) == "number" and not secret(r)) and r or 0
        end
        local aff, all = 0, 0
        for _, id in ipairs(AFF_NODES) do aff = aff + rank(id) end
        local okT, ids = pcall(C_Traits.GetTreeNodes, 1116)
        if okT and type(ids) == "table" and not sectable(ids) then
            for _, id in ipairs(ids) do all = all + rank(id) end
        end
        return aff, all
    end
    function DRU.aff()
        local now = GetTime()
        if now - affAt < 5 then return affIs end
        affAt = now
        local best, bestName = 0, nil
        local okN, n = pcall(GetNumTalentTabs or function() return 0 end)
        n = okN and plain(n, 0) or 0
        for i = 1, (type(n) == "number" and n or 0) do
            local ok, a1, a2, a3, _, a5 = pcall(GetTalentTabInfo, i)
            if ok then
                local name, pts = a2, a5
                if type(a3) == "number" then name, pts = a1, a3 end
                pts = plain(pts, 0)
                if type(pts) == "number" and pts > best and type(name) == "string" and not secret(name) then
                    best, bestName = pts, name
                end
            end
        end
        local aff, all
        if bestName then
            affIs = bestName == "Affliction"
        else
            aff, all = traitPoints()
            affIs = aff ~= nil and aff > 0 and aff * 2 > (all or 0)
        end
        if DB and not DRU.probed then           -- one note per session: what this client reports
            DRU.probed = true
            DB.talentProbe = "tabs=" .. tostring(n) .. " | best=" .. tostring(bestName) .. "/" .. tostring(best)
                .. " | traits aff=" .. tostring(aff) .. " all=" .. tostring(all) .. " | aff=" .. tostring(affIs)
        end
        return affIs
    end
    local function bane() return spell["Bane of Agony"] and "Bane of Agony" or (spell["Curse of Agony"] and "Curse of Agony") end
    local function lives(st, pct) if not ctx.elite then needTargetAbove(st, pct) end end   -- will it live a while?
    local function fight(st) need(st, ctx.combat and ctx.hostile) end

    -- Nightfall's free Shadow Bolt ("Shadow Trance"): the aura when readable, else
    -- the game's own button glow on Shadow Bolt.
    local tranceAt
    function DRU.tranceUp()
        local hidden = true
        if C_Secrets and C_Secrets.ShouldAurasBeSecret then
            local ok, r = pcall(C_Secrets.ShouldAurasBeSecret)
            hidden = not ok or secret(r) or r == true
        end
        if not hidden and C_UnitAuras and C_UnitAuras.GetAuraDataBySpellName then
            for _, n in ipairs({ "Shadow Trance", "Nightfall" }) do
                local ok, a = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", n, "HELPFUL")
                if not ok or secret(a) or sectable(a) then hidden = true break end
                if a then return true end
            end
            if not hidden then return false end
        end
        if DRU.cdmUp("TRANCE") == true then return true end      -- the Cooldown Manager shows the proc
        return tranceAt ~= nil and GetTime() - tranceAt < 10
    end
    local wf = CreateFrame("Frame")
    pcall(wf.RegisterEvent, wf, "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW")
    pcall(wf.RegisterEvent, wf, "SPELL_ACTIVATION_OVERLAY_GLOW_HIDE")
    pcall(wf.RegisterUnitEvent, wf, "UNIT_SPELLCAST_SUCCEEDED", "player")
    pcall(wf.RegisterUnitEvent, wf, "UNIT_PET", "player")
    wf:SetScript("OnEvent", function(_, event, a1, a2, a3)
        if CLASS ~= "WARLOCK" then return end
        if event == "UNIT_PET" then expires.SOULLINK = 0 return end     -- new pet: Soul Link again
        local id = event == "UNIT_SPELLCAST_SUCCEEDED" and a3 or a1
        if id == nil or secret(id) then return end
        local ok, name = pcall(C_Spell.GetSpellName, id)
        if not ok or type(name) ~= "string" or secret(name) then return end
        if event == "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW" then
            if name == "Shadow Bolt" then tranceAt = GetTime() end
        elseif event == "SPELL_ACTIVATION_OVERLAY_GLOW_HIDE" then
            if name == "Shadow Bolt" then tranceAt = nil end
        elseif name == "Shadow Bolt" then
            tranceAt = nil
        elseif name == "Conflagrate" and not sAndF() and DRU.dotAt.Immolate then
            DRU.dotAt.Immolate[targetKey()] = nil                        -- it ate your Immolate
        end
    end)

    DRU.WARLOCK_ALERTS = {
        -- DANGER ROW
        { key = "lowhp", row = 1, label = "LOW HP", danger = true, icon = "Death Coil",
          test = function(st)
              need(st, ctx.combat)
              needLowHealth(st, DB.lowHp)
              if not st.ok then return end
              if hsReady() then return "Healthstone", "HEALTHSTONE" end
              local n = firstKnown({ "Death Coil" }, true)
              if n then return n, "DEATH COIL" end
              if spell["Drain Life"] then return "Drain Life", "DRAIN LIFE" end
              need(st, false) -- no learned emergency spell: no placeholder icon
          end },
        { key = "fear", row = 1, label = "FEAR ONE", danger = true, icon = "Fear",
          test = function(st)
              -- solo, 2+ mobs on you and getting low: Fear one so you fight one at a time
              need(st, ctx.combat and ctx.hostile and not ctx.group and (ctx.enemies or 0) >= 2 and spell["Fear"])
              need(st, usable("Fear"))
              DRU.needUnitHP(st, "player", 60, true)
              if not st.ok then return end
              if (ctx.enemies or 0) >= 3 and spell["Howl of Terror"] and ready("Howl of Terror") == true then
                  return "Howl of Terror", "HOWL"
              end
          end },

        -- NEXT: procs and finishers first, then DoTs, then the filler
        { key = "trance", row = 2, label = "FREE BOLT", icon = "Shadow Bolt",
          test = function(st)
              fight(st); need(st, spell["Shadow Bolt"] and DRU.tranceUp())
          end },
        -- Decimation: a Searing Pain or Shadow Bolt under 35% makes Soul Fire fast and free of shards for 10 sec
        -- (Wowhead Demonology, Dec 23 2026)
        { key = "soulfire", row = 2, label = "SOUL FIRE", icon = "Soul Fire",
          test = function(st)
              fight(st); need(st, spell["Soul Fire"] and DRU.talent("Decimation", 440870))
              if not st.ok then return end
              need(st, ready("Soul Fire")); need(st, usable("Soul Fire"))
              -- the enemy had to be under 35% when that spell went off, not just now
              local d = DRU.decimation
              need(st, d and d.ok and GetTime() - d.at < 10)
              if not st.ok then return end
              for i = 1, d.n do needAlpha(st, d[i]) end          -- a hidden health answer, kept from that moment
              DRU.needUnitHP(st, "target", 35, true, true)
          end },
        { key = "drainlife", row = 2, label = "DRAIN LIFE", icon = "Drain Life",
          test = function(st)
              fight(st); need(st, spell["Drain Life"]); need(st, usable("Drain Life"))
              DRU.needUnitHP(st, "player", 50, true)
          end },
        { key = "drainsoul", row = 2, label = "SOUL SHARD", icon = "Drain Soul",
          test = function(st)
              -- dying mob + not enough shards: channel Drain Soul as it dies
              fight(st); need(st, spell["Drain Soul"] and not trivial())
              if not st.ok then return end
              need(st, (DRU.bags()) < (DB.shardGoal or 5))
              need(st, usable("Drain Soul"))
              DRU.needUnitHP(st, "target", 25, true)
              if st.ok then return nil, "SHARD " .. (DRU.bags()) .. "/" .. (DB.shardGoal or 5) end
          end },
        { key = "sburn", row = 2, label = "SHADOWBURN", icon = "Shadowburn",
          test = function(st)
              fight(st); need(st, spell["Shadowburn"]); need(st, ready("Shadowburn")); need(st, usable("Shadowburn"))
              -- after Shadow and Flame the shard always comes back: on cooldown vs tough mobs
              if not (sAndF() and ctx.elite) then DRU.needUnitHP(st, "target", 20, true) end
          end },
        { key = "conflag", row = 2, label = "CONFLAGRATE", icon = "Conflagrate",
          test = function(st)
              fight(st); need(st, spell["Conflagrate"] and not DRU.dotGone("Immolate", 0))
              need(st, ready("Conflagrate")); need(st, usable("Conflagrate"))
              if not st.ok or sAndF() then return end
              -- before Shadow and Flame it eats Immolate: only near its end or to finish
              if not DRU.dotGone("Immolate", 0.3) then DRU.needUnitHP(st, "target", 25, true) end
          end },
        { key = "brand", row = 2, label = "BRAND", icon = "Searing Pain",
          test = function(st)
              -- Demonology: Searing Pain brands your pet's target (10 sec)
              fight(st); need(st, demo() and spell["Searing Pain"] and DRU.havePet() and timeLeft("BRAND") <= 0)
              need(st, usable("Searing Pain"))
              lives(st, 25)
          end },
        { key = "corrupt", row = 2, label = "CORRUPTION", icon = "Corruption",
          test = function(st)
              fight(st); need(st, spell["Corruption"])
              DRU.needDot(st, "Corruption", 0.1)
              need(st, usable("Corruption"))
              lives(st, 35)
          end },
        { key = "bane", row = 2, label = "AGONY", icon = "Bane of Agony",
          test = function(st)
              local n = bane()
              fight(st); need(st, n)
              if not st.ok then return end
              DRU.needDot(st, n, 0)                -- strongest ticks at the end: never refresh early
              need(st, usable(n))
              lives(st, 50)
              return n, "AGONY"
          end },
        { key = "immolate", row = 2, label = "IMMOLATE", icon = "Immolate",
          test = function(st)
              -- Affliction skips it (Icy Veins: Corruption + Agony + wand/Shadow Bolt do the work)
              fight(st); need(st, spell["Immolate"] and not DRU.aff())
              DRU.needDot(st, "Immolate", 0.1)
              need(st, usable("Immolate"))
              lives(st, 40)
          end },
        { key = "siphon", row = 2, label = "SIPHON LIFE", icon = "Siphon Life",
          test = function(st)
              fight(st); need(st, spell["Siphon Life"])
              DRU.needDot(st, "Siphon Life", 0.1)
              need(st, usable("Siphon Life"))
              lives(st, 60)                         -- 30 sec dot: long fights only
          end },
        { key = "wrack", row = 2, label = "WRACK", icon = "Wrack",
          test = function(st)
              -- Affliction 51+: damage channel that makes your Shadow DoTs on this enemy hit harder.
              -- DoTs first, and only on a mob that will live through it. Low health uses Drain Life (above).
              fight(st); need(st, spell["Wrack"] and not trivial())
              if not st.ok then return end
              need(st, not DRU.dotGone("Corruption", 0.1))
              local n = bane()
              if n then need(st, not DRU.dotGone(n, 0)) end
              need(st, usable("Wrack"))
              lives(st, 40)
          end },
        { key = "filler", row = 2, label = "SHADOW BOLT", icon = "Shadow Bolt",
          test = function(st)
              -- Incinerate (Destruction 40+), else wand when you have one, else Shadow Bolt
              local okW, wand = pcall(HasWandEquipped or function() return false end)
              wand = okW and plain(wand, false) == true
              local n = spell["Incinerate"] and "Incinerate" or (wand and spell["Shoot"] and "Shoot") or "Shadow Bolt"
              -- the player's choice: Affliction drains from 30, when Drain Life rank 3 beats a wand (Wowhead, Dec 2026)
              if DB.drainFill and spell["Drain Life"] and (plain(UnitLevel("player"), 0) or 0) >= 30 and DRU.aff() then
                  n = "Drain Life"
              end
              fight(st); need(st, spell[n])
              if not st.ok then return end
              if n == "Shoot" then need(st, IsCurrentSpell(spell.Shoot), true) else need(st, usable(n)) end
              return n, n == "Shoot" and "WAND" or n:upper()
          end },

        -- BUFF: upkeep
        { key = "armor", row = 2, label = "ARMOR", icon = "Demon Skin",
          test = function(st)
              local n = firstKnown({ "Fel Armor", "Demon Armor", "Demon Skin" })
              need(st, n and timeLeft("ARMOR") <= 60 and not IsMounted())
              if not st.ok then return end
              if ctx.combat then need(st, usable(n)) end
              return n, "ARMOR"
          end },
        { key = "pet", row = 2, label = "SUMMON PET", icon = "Summon Imp",
          test = function(st)
              need(st, spell["Summon Imp"] and not IsMounted() and not DRU.havePet())
              need(st, timeLeft("SACRIFICE") <= 0)  -- sacrificed on purpose: no nagging
              if not st.ok then return end
              -- Voidwalker tanks for you (Icy Veins solo pick); Imp needs no shard
              local n = ((DRU.bags()) > 0 and spell["Summon Voidwalker"]) and "Summon Voidwalker" or "Summon Imp"
              return n, "PET"
          end },
        { key = "soullink", row = 2, label = "SOUL LINK", icon = "Soul Link",
          test = function(st)
              need(st, spell["Soul Link"] and DRU.havePet() and timeLeft("SOULLINK") <= 0 and not IsMounted())
              need(st, usable("Soul Link"))
          end },
        { key = "curse", row = 2, label = "CURSE", icon = "Curse of the Elements",
          test = function(st)
              -- elites / bosses: Elements (more magic damage), or Weakness if that's all you have
              local n = firstKnown({ "Curse of the Elements", "Curse of Weakness" })
              fight(st); need(st, n and ctx.elite)
              if not st.ok then return end
              need(st, DRU.dotGone("Curse of the Elements", 0.1) and DRU.dotGone("Curse of Weakness", 0.1))
              need(st, usable(n))
              return n, "CURSE"
          end },
        { key = "petrest", row = 2, label = "HEAL PET", icon = "Health Funnel",
          test = function(st)
              -- between pulls: top your demon up before the next fight (Voidwalker can Consume Shadows)
              need(st, not ctx.combat and spell["Health Funnel"] and DRU.havePet() and not IsMounted())
              DRU.needUnitHP(st, "pet", 60, true)
              DRU.needUnitHP(st, "player", 50, false)
          end },
        { key = "noshards", row = 2, label = "NO SHARDS", icon = "Drain Soul",
          test = function(st)
              -- out of shards: finish the next mob with Drain Soul
              need(st, not ctx.combat and spell["Drain Soul"] and not IsMounted())
              if not st.ok then return end
              need(st, (DRU.bags()) == 0)
              return nil, "0 SHARDS"
          end },
        { key = "mkstone", row = 2, label = "HEALTHSTONE", icon = "Create Healthstone",
          test = function(st)
              need(st, not ctx.combat and spell["Create Healthstone"] and not IsMounted())
              if not st.ok then return end
              local s, hs = DRU.bags()
              need(st, s > 0 and not hs)
              return nil, "MAKE STONE"
          end },

        -- EXTRA
        { key = "lifetap", row = 2, label = "LIFE TAP", icon = "Life Tap",
          test = function(st)
              need(st, spell["Life Tap"] and (ctx.combat or ctx.hostile) and not IsMounted())
              need(st, usable("Life Tap"))
              needRage(st, 40, true)                        -- mana under 40%
              DRU.needUnitHP(st, "player", 60, false)       -- ...and health is fine
          end },
        { key = "funnel", row = 2, label = "HEAL PET", icon = "Health Funnel",
          test = function(st)
              need(st, ctx.combat and spell["Health Funnel"] and DRU.havePet())
              need(st, usable("Health Funnel"))
              DRU.needUnitHP(st, "pet", 30, true)
          end },
        { key = "rof", row = 2, label = "RAIN OF FIRE", icon = "Rain of Fire",
          test = function(st)
              fight(st); need(st, ctx.group and (ctx.enemies or 0) >= 3 and spell["Rain of Fire"])
              need(st, usable("Rain of Fire"))
          end },
        { key = "lowmana", row = 2, label = "LOW MANA", icon = "Life Tap",
          test = function(st)
              need(st, ctx.combat and spell["Life Tap"])
              needRage(st, DB.lowMana, true)
          end },

        -- BETWEEN PULLS: Warlocks rarely need to drink. Life Tap turns health into mana, food brings
        -- the health back. Hidden while you eat or drink.
        { key = "rest", row = 2, label = "REST", icon = "Life Tap",
          test = function(st)
              need(st, not ctx.combat and spell["Life Tap"] and not IsMounted()
                  and not plain(UnitIsDeadOrGhost("player"), false) and not DRU.eating())
              if not st.ok then return end
              local h, m = UnitHealth("player"), UnitHealthMax("player")
              if not secret(h) and not secret(m) and m and m > 0 and h / m < 0.5 then
                  return "Eat", "EAT"                               -- health low: eat first
              end
              needRage(st, 75, true)                               -- mana under 75%
              DRU.needUnitHP(st, "player", 70, false)              -- ...and health is fine
              need(st, usable("Life Tap"))
              if st.ok then return "Life Tap", "LIFE TAP" end
          end },
    }
end

-- Priest priorities for Forever. Keep one next action per HUD slot.
do
    local function canCast(name, unit)
        local id = spell[name]
        if not id or ready(name) ~= true or plain(usable(name)) ~= true then return false end
        if not unit or unit == "player" then return true end
        if not C_Spell.IsSpellInRange then return false end
        local ok, inRange = pcall(C_Spell.IsSpellInRange, id, unit)
        return ok and plain(inRange) == true
    end

    local function aura(unit, name, filter)
        -- hidden by the game: your own buffs can still come from the Cooldown Manager
        local mine = unit == "player" and filter == "HELPFUL"
        if not C_UnitAuras or not C_UnitAuras.GetAuraDataBySpellName then return nil end
        if C_Secrets and C_Secrets.ShouldAurasBeSecret then
            local ok, restricted = pcall(C_Secrets.ShouldAurasBeSecret)
            if not ok or plain(restricted) ~= false then return mine and (DRU.cdmHas(name)) or nil end
        end
        local ok, data = pcall(C_UnitAuras.GetAuraDataBySpellName, unit, name, filter)
        if not ok or secret(data) or sectable(data) then return mine and (DRU.cdmHas(name)) or nil end
        return data ~= nil
    end

    local function moving()
        local speed = GetUnitSpeed and plain(GetUnitSpeed("player"))
        return type(speed) == "number" and speed > 0
    end

    local function casting()
        local cast, channel = UnitCastingInfo("player"), UnitChannelInfo("player")
        if secret(cast) or secret(channel) then return true end
        return cast ~= nil or channel ~= nil
    end

    local function hp(unit)
        local current, maximum = plain(UnitHealth(unit)), plain(UnitHealthMax(unit))
        if type(current) == "number" and type(maximum) == "number" and maximum > 0 and current > 0 then
            return current / maximum * 100
        end
    end

    local function mode()
        if DB.priestMode and DB.priestMode ~= "Auto" then return DB.priestMode end
        if spell["Shadowform"] then return "Shadow" end
        if spell["Penance"] then return "Discipline" end
        if spell["Prayer of Mending"] then return "Holy" end
        if ctx.group and UnitGroupRolesAssigned and plain(UnitGroupRolesAssigned("player")) == "HEALER" then return "Holy" end
        return "Shadow"
    end

    local function patient()
        local result, lowest, hurt = "player", hp("player") or 101, 0
        if lowest <= 70 then hurt = 1 end
        if not ctx.group then return result, lowest, hurt end
        local raid = IsInRaid()
        local prefix = raid and "raid" or "party"
        for i = 1, raid and GetNumGroupMembers() or 4 do
            local unit = prefix .. i
            if plain(UnitExists(unit)) == true and plain(UnitIsUnit(unit, "player")) == false then
                local near, checked
                if UnitInRange then near, checked = UnitInRange(unit) end
                if plain(near) == true and plain(checked) == true then
                    local value = hp(unit)
                    if value then
                        if value <= 70 then hurt = hurt + 1 end
                        if value < lowest then result, lowest = unit, value end
                    end
                end
            end
        end
        return result, lowest, hurt
    end

    local function heal()
        if casting() or aura("player", "Shadowform", "HELPFUL") == true then return end
        local spec = mode()
        local unit, health, hurt
        if spec == "Shadow" then unit, health, hurt = "player", hp("player") or 101, 0
        else unit, health, hurt = patient() end
        if health > (spec == "Shadow" and 40 or 85) then return end
        local target = unit == "player" and "SELF" or plain(UnitName(unit), "ALLY") or "ALLY"
        local function pick(name)
            if canCast(name, unit) then return name, name .. " → " .. target end
        end
        if spec == "Discipline" and health <= 55 then
            if aura(unit, "Weakened Soul", "HARMFUL") == false
                and aura(unit, "Power Word: Shield", "HELPFUL") == false and canCast("Power Word: Shield", unit) then
                return pick("Power Word: Shield")
            end
        end
        -- Penance before the slow heals: its healing was doubled on Dec 15 2026
        if spec == "Discipline" and health <= 75 and not moving() and canCast("Penance", unit) then return pick("Penance") end
        if health <= 40 and not moving() then
            for _, name in ipairs({ "Flash Heal", "Lesser Heal", "Heal" }) do
                if canCast(name, unit) then return pick(name) end
            end
        end
        if hurt >= 3 and not IsInRaid() and not moving() and canCast("Prayer of Healing") then
            return "Prayer of Healing", "Prayer of Healing → PARTY"
        end
        if spec == "Holy" and ctx.combat and health <= 70 and canCast("Prayer of Mending", unit) then
            return pick("Prayer of Mending")
        end
        if health <= 65 and not moving() then
            for _, name in ipairs({ "Greater Heal", "Heal", "Lesser Heal" }) do
                if canCast(name, unit) then return pick(name) end
            end
        end
        if aura(unit, "Renew", "HELPFUL|PLAYER") == false then return pick("Renew") end
    end

    local function damage()
        if not ctx.combat or not ctx.hostile or casting() then return end
        local spec = mode()
        if spec ~= "Shadow" and ctx.group then
            local _, health = patient()
            if health <= 85 then return end
        end
        local health = hp("target")
        if health and health <= 15 and canCast("Shoot", "target") then return "Shoot", "FINISH WITH WAND" end
        if targetDebuff("Shadow Word: Pain") == "off" and canCast("Shadow Word: Pain", "target") then
            return "Shadow Word: Pain", "APPLY PAIN"
        end
        if spec == "Shadow" and health and health >= 35 and targetDebuff("Devouring Plague") == "off"
            and canCast("Devouring Plague", "target") then return "Devouring Plague", "APPLY PLAGUE" end
        if not moving() then
            local choices = spec == "Shadow" and { "Mind Blast", "Shadow Word: Death", "Mind Flay", "Smite" }
                or { "Holy Fire", "Smite" }
            local mine = hp("player")
            for _, name in ipairs(choices) do
                -- Shadow Word: Death hits you for 30% of your health when it does not kill
                if (name ~= "Shadow Word: Death" or (mine and mine >= 60)) and canCast(name, "target") then return name, name end
            end
        end
        if canCast("Shoot", "target") then return "Shoot", "USE WAND" end
    end

    DRU.kit = { canCast = canCast, aura = aura, moving = moving, casting = casting, hp = hp }
    DRU.PRIEST_ALERTS = {
        { key = "priestHeal", row = 1, label = "HEAL", icon = "Lesser Heal", danger = true,
          test = function(st) local name, label = heal(); need(st, name ~= nil); return name, label end },
        { key = "priestDamage", row = 2, label = "ATTACK", icon = "Shadow Word: Pain",
          test = function(st) local name, label = damage(); need(st, name ~= nil); return name, label end },
        { key = "priestBuff", row = 2, label = "BUFF", icon = "Power Word: Fortitude",
          test = function(st)
              if not ctx.combat then
                  for _, name in ipairs({ "Power Word: Fortitude", "Inner Fire", "Divine Spirit" }) do
                      if canCast(name) and aura("player", name, "HELPFUL") == false then return name, "BUFF: " .. name end
                  end
                  -- Shadow: back into Shadowform when you have an enemy targeted (not while you heal up)
                  if ctx.hostile and mode() == "Shadow" and canCast("Shadowform")
                      and aura("player", "Shadowform", "HELPFUL") == false then return "Shadowform", "BUFF: Shadowform" end
              end
              need(st, false)
          end },
        { key = "lowmana", row = 2, label = "LOW MANA", icon = "Inner Focus",
          test = function(st) needRage(st, DB.lowMana, true); if st.ok then return firstKnown({ "Inner Focus", "Power Word: Shield" }), "LOW MANA" end end },
    }
end

-- Mage, Hunter, Rogue and Shaman leveling priorities for Forever.
-- Built 2026-11-18 from the Icy Veins WoW: Forever leveling guides:
--   frost-mage-leveling, fire-mage-leveling, beast-mastery-hunter-leveling, combat-rogue-leveling,
--   enhancement-shaman-leveling, elemental-shaman-leveling
-- Every check goes through the condition gates, so the cues keep working in combat when the game
-- hides health, power and cooldowns. A spell you have not learned never shows, so one list covers
-- every spec of a class.
do
    for name, seconds in pairs({ ["Serpent Sting"] = 15, ["Hunter's Mark"] = 120, ["Flame Shock"] = 12 }) do
        DRU.DOTS[name] = true
        DEFAULT_DURATION[name] = DEFAULT_DURATION[name] or seconds
    end

    -- Our own casts and the game's "this button is lit" glow, by spell name.
    local castAt, glow = {}, {}
    DRU.classCastAt, DRU.classGlow, DRU.scorchOn, DRU.decimation = castAt, glow, {}, nil
    local watch = CreateFrame("Frame")
    pcall(watch.RegisterEvent, watch, "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW")
    pcall(watch.RegisterEvent, watch, "SPELL_ACTIVATION_OVERLAY_GLOW_HIDE")
    pcall(watch.RegisterUnitEvent, watch, "UNIT_SPELLCAST_SUCCEEDED", "player")
    watch:SetScript("OnEvent", function(_, event, a1, _, a3)
        local id = event == "UNIT_SPELLCAST_SUCCEEDED" and a3 or a1
        if id == nil or secret(id) then return end
        local ok, name = pcall(C_Spell.GetSpellName, id)
        if not ok or type(name) ~= "string" or secret(name) then return end
        if event == "UNIT_SPELLCAST_SUCCEEDED" then
            castAt[name] = GetTime()
            -- Slice and Dice: 9 seconds for one point, 3 more for each extra point
            if name == "Slice and Dice" then
                local cp = DRU.cpAt and GetTime() - DRU.cpAt < 1.5 and DRU.cpLast      -- only a fresh count
                DRU.sliceLen = cp and 6 + 3 * cp or nil
            elseif name == "Searing Pain" or name == "Shadow Bolt" then
                local d = { ok = true, n = 0, at = GetTime() }
                DRU.needUnitHP(d, "target", 35, true, true)
                DRU.decimation = d
            elseif name == "Scorch" then
                -- Improved Scorch: up to 5 stacks on the enemy, 30 seconds, only for your own fire damage
                local k = targetKey()
                local s = k and DRU.scorchOn[k]
                if k then
                    DRU.scorchOn[k] = { n = s and GetTime() - s.at < 30 and math.min(5, s.n + 1) or 1, at = GetTime() }
                end
            end
        else glow[name] = event == "SPELL_ACTIVATION_OVERLAY_GLOW_SHOW" or nil end
    end)

    local function fight(st) need(st, ctx.combat and ctx.hostile) end
    local function lives(st, pct) if not ctx.elite then needTargetAbove(st, pct) end end
    -- learned, off cooldown and affordable
    local function can(st, name)
        need(st, spell[name])
        if not st.ok then return end
        need(st, ready(name))
        need(st, usable(name))
    end
    -- our own timed buff ran out (by our cast time; unknown counts as out)
    local function faded(name, seconds)
        local at = castAt[name]
        -- the Cooldown Manager shows the buff itself (not while a fresh cast is still landing)
        if DRU.CDM_SELF[name] and DRU.auraLock() and not (at and GetTime() - at < 1.5) then
            local up = DRU.cdmUp(name, "player", true)
            if up ~= nil then return not up end
        end
        return not at or GetTime() - at >= seconds
    end
    -- a buff on you, read plainly: true, false, or nil when the game hides it
    -- (when the game hides it: the Cooldown Manager's answer, if the buff is in there)
    local function has(name, count)
        if not (C_UnitAuras and C_UnitAuras.GetAuraDataBySpellName) then return DRU.cdmHas(name, count) end
        if C_Secrets and C_Secrets.ShouldAurasBeSecret then
            local okR, restricted = pcall(C_Secrets.ShouldAurasBeSecret)
            if not okR or plain(restricted) ~= false then return DRU.cdmHas(name, count) end
        end
        local ok, data = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", name, "HELPFUL")
        if not ok or secret(data) or sectable(data) then return DRU.cdmHas(name, count) end
        return data ~= nil, data
    end
    local function stacks(name, count)
        local on, data = has(name, count)
        local n = on and type(data) == "table" and plain(data.applications)
        return type(n) == "number" and n or nil
    end
    -- a proc: the buff when readable (or shown by the Cooldown Manager), else the game's glow on the
    -- spell it empowers
    local function proc(buff, spellName, count)
        if count then
            local n = stacks(buff, count)
            if n then return n >= count end
        elseif has(buff) == true or DRU.cdmHas(buff, nil, true) == true then
            return true
        end
        return glow[spellName] == true
    end
    DRU.proc = proc
    local function inRange(name)
        local id = spell[name]
        if not (id and C_Spell.IsSpellInRange) then return false end
        local ok, r = pcall(C_Spell.IsSpellInRange, id, "target")
        if not ok then return false end
        return r
    end
    local function weaponBare()
        if not GetWeaponEnchantInfo then return false end
        local okW, on = pcall(GetWeaponEnchantInfo)
        on = okW and plain(on, nil)
        return on == false
    end
    -- the off-hand weapon has nothing on it (false when there is no off-hand weapon or it can't be read)
    local function offBare()
        local slot = Enum and Enum.WeaponSlot and Enum.WeaponSlot.OffHand
        local ok, _, off = pcall(UnitAttackSpeed, "player")
        if not (ok and plain(off, nil)) or not slot or not (C_Item and C_Item.GetWeaponEnchantInfo) then return false end
        local okE, list = pcall(C_Item.GetWeaponEnchantInfo, slot)
        if not okE or type(list) ~= "table" or sectable(list) then return false end
        for _, e in ipairs(list) do
            if type(e) ~= "table" or sectable(e) or plain(e.hasEnchant, true) then return false end
        end
        return true
    end
    local function calm() return not ctx.combat and not IsMounted() end
    local function lowMana(icons)
        return { key = "lowmana", row = 2, label = "LOW MANA", icon = icons[1],
                 test = function(st)
                     need(st, ctx.combat)
                     needRage(st, DB.lowMana, true)
                     if st.ok then return firstKnown(icons), "LOW MANA" end
                 end }
    end

    ---------------------------------------------------------------- Mage
    -- Arcane Blast stacks on the player: a number when readable, nil when the game hides it
    function DRU.blastStacks()
        -- the game may hide auras in combat by answering "none": then we don't know
        if C_Secrets and C_Secrets.ShouldAurasBeSecret then
            local ok, hidden = pcall(C_Secrets.ShouldAurasBeSecret)
            if not ok or hidden then return nil end
        end
        local n = 0
        for _, f in ipairs({ "HARMFUL", "HELPFUL" }) do
            local ok, d = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", "Arcane Blast", f)
            if not ok or secret(d) then return nil end
            if type(d) == "table" then
                local a = plain(d.applications)
                if type(a) ~= "number" then return nil end
                n = math.max(n, a)
            end
        end
        return n
    end
    -- the Frostfire build takes Fingers of Frost (talent 400647) and Shatter (11170) (Wowhead Fire, Dec 5 2026)
    function DRU.frostfire()
        if DRU.passive["Fingers of Frost"] or DRU.passive["Shatter"] then return true end
        local known = (C_SpellBook and C_SpellBook.IsSpellKnown) or IsPlayerSpell
        if not known then return false end
        for _, id in ipairs({ 400647, 11170 }) do
            local ok, has = pcall(known, id)
            if ok and has == true then return true end
        end
        return false
    end
    local function mageSpec()
        -- Arcane first: the usual Arcane build also takes Pyroblast (Wowhead/Icy Veins/Method, Dec 2026)
        if spell["Arcane Wrath"] or spell["Arcane Power"] or spell["Arcane Barrage"] then return "Arcane" end
        if spell["Pyroblast"] or spell["Combustion"] then return "Fire" end
        return "Frost"
    end
    local MAGE_FILL = {
        -- Scorch is upkeep only. Deep Fire fills with Fireball; only the Frostfire build (it takes
        -- Fingers of Frost) uses Frostfire Bolt, which every mage learns at 40 (Wowhead Fire, Dec 5 2026)
        Fire = { "Fireball", "Frostfire Bolt", "Scorch", "Frostbolt" },
        Frostfire = { "Frostfire Bolt", "Fireball", "Scorch", "Frostbolt" },
        Arcane = { "Arcane Blast", "Arcane Missiles", "Frostbolt", "Fireball" },
        Frost = { "Frostbolt", "Fireball" },
    }
    DRU.MAGE_ALERTS = {
        { key = "mBarrier", row = 1, label = "ICE BARRIER", icon = "Ice Barrier", danger = true,
          test = function(st) need(st, ctx.combat); can(st, "Ice Barrier"); needLowHealth(st, 40) end },
        { key = "mShield", row = 1, label = "MANA SHIELD", icon = "Mana Shield", danger = true,
          test = function(st)
              need(st, ctx.combat and spell["Mana Shield"] and faded("Mana Shield", 60))
              need(st, usable("Mana Shield")); needLowHealth(st, 40)
          end },
        { key = "mNova", row = 1, label = "FROST NOVA", icon = "Frost Nova", danger = true,
          test = function(st) need(st, ctx.combat and not ctx.group); can(st, "Frost Nova"); needLowHealth(st, 40) end },

        { key = "mWand", row = 2, label = "FINISH WITH WAND", icon = "Shoot",
          test = function(st)
              fight(st); need(st, spell["Shoot"])
              DRU.needUnitHP(st, "target", 15, true, true)
          end },
        { key = "mLance", row = 2, label = "ICE LANCE", icon = "Ice Lance",
          test = function(st)
              fight(st); need(st, spell["Ice Lance"] and proc("Fingers of Frost", "Ice Lance")); need(st, usable("Ice Lance"))
          end },
        { key = "mMissiles", row = 2, label = "FREE MISSILES", icon = "Arcane Missiles",
          test = function(st)
              fight(st); need(st, spell["Arcane Missiles"] and proc("Missile Barrage", "Arcane Missiles"))
              need(st, usable("Arcane Missiles"))
          end },
        -- Fire with Improved Scorch, tough enemies only: build 5 stacks, then one Scorch before they run out
        -- (Wowhead Fire and Method Fire, Dec 2026)
        { key = "mScorch", row = 2, label = "SCORCH", icon = "Scorch",
          test = function(st)
              fight(st); need(st, ctx.elite and spell["Scorch"] and mageSpec() == "Fire")
              need(st, DRU.talent("Improved Scorch", 11095))
              if not st.ok then return end
              local s = DRU.scorchOn[targetKey() or ""]
              local left = s and 30 - (GetTime() - s.at) or 0
              need(st, left < 5 or s.n < 5)
              need(st, usable("Scorch"))
              DRU.needUnitHP(st, "target", 35, false, true)     -- not on one that dies before it pays off
          end },
        { key = "mPyro", row = 2, label = "PYROBLAST", icon = "Pyroblast",
          test = function(st)
              fight(st); need(st, spell["Pyroblast"] and proc("Heating Up", "Pyroblast", 3)); need(st, usable("Pyroblast"))
          end },
        { key = "mBlast", row = 2, label = "FIRE BLAST", icon = "Fire Blast",
          test = function(st)
              fight(st); can(st, "Fire Blast")
              -- Fire and Arcane (it takes Pyroblast): on cooldown to build Heating Up. Frost: to finish a dying enemy.
              if mageSpec() == "Frost" then DRU.needUnitHP(st, "target", 25, true, true) end
          end },
        -- Arcane Fire build (Pyroblast): Arcane Blast to 4 stacks, then Arcane Wrath. Full Arcane:
        -- Wrath whenever it is ready (Wowhead Arcane, Dec 7 2026). Stacks hidden: show Wrath when ready.
        { key = "mWrath", row = 2, label = "ARCANE WRATH", icon = "Arcane Wrath",
          test = function(st)
              fight(st); can(st, "Arcane Wrath")
              if spell["Arcane Blast"] and spell["Pyroblast"] then
                  local n = DRU.blastStacks()
                  if n then need(st, n >= 4) end
              end
          end },
        { key = "mFill", row = 2, label = "CAST", icon = "Frostbolt",
          test = function(st)
              fight(st)
              local sp = mageSpec()
              if sp == "Fire" and DRU.frostfire() then sp = "Frostfire" end
              local name = firstKnown(MAGE_FILL[sp])
              need(st, name)
              if not st.ok then return end
              need(st, usable(name))
              return name, name:upper()
          end },

        { key = "mInt", row = 2, label = "ARCANE INTELLECT", icon = "Arcane Intellect",
          test = function(st)
              need(st, calm() and spell["Arcane Intellect"])
              need(st, has("Arcane Intellect") == false and has("Arcane Brilliance") == false)
          end },
        { key = "mArmor", row = 2, label = "ARMOR", icon = "Frost Armor",
          test = function(st)
              local name = firstKnown({ "Mage Armor", "Ice Armor", "Frost Armor" })
              need(st, calm() and name)
              need(st, has("Mage Armor") == false and has("Ice Armor") == false and has("Frost Armor") == false)
              return name, "ARMOR"
          end },
        lowMana({ "Evocation", "Shoot" }),
    }

    ---------------------------------------------------------------- Hunter
    DRU.HUNTER_ALERTS = {
        { key = "hMend", row = 1, label = "MEND PET", icon = "Mend Pet", danger = true,
          test = function(st)
              need(st, ctx.combat and spell["Mend Pet"] and DRU.havePet() and faded("Mend Pet", 5))
              need(st, usable("Mend Pet"))
              DRU.needUnitHP(st, "pet", 40, true)
          end },
        { key = "hFeign", row = 1, label = "FEIGN DEATH", icon = "Feign Death", danger = true,
          test = function(st) need(st, ctx.combat); can(st, "Feign Death"); needLowHealth(st, 30) end },

        { key = "hMark", row = 2, label = "HUNTER'S MARK", icon = "Hunter's Mark",
          test = function(st)
              fight(st); need(st, spell["Hunter's Mark"])
              DRU.needDot(st, "Hunter's Mark", 0)
              need(st, usable("Hunter's Mark")); lives(st, 50)
          end },
        { key = "hRaptor", row = 2, label = "RAPTOR STRIKE", icon = "Raptor Strike",
          test = function(st)
              -- an enemy in your face: melee it (your shots need range)
              fight(st); can(st, "Raptor Strike"); need(st, inRange("Raptor Strike"))
          end },
        { key = "hSting", row = 2, label = "SERPENT STING", icon = "Serpent Sting",
          test = function(st)
              fight(st); need(st, spell["Serpent Sting"])
              DRU.needDot(st, "Serpent Sting", 0.1)
              need(st, usable("Serpent Sting")); lives(st, 30)
          end },
        { key = "hHawk", row = 2, label = "SUMMON HAWK", icon = "Summon Hawk",
          test = function(st) fight(st); can(st, "Summon Hawk") end },
        { key = "hMulti", row = 2, label = "MULTI-SHOT", icon = "Multi-Shot",
          test = function(st) fight(st); need(st, (ctx.enemies or 0) >= 3); can(st, "Multi-Shot") end },
        { key = "hAimed", row = 2, label = "AIMED SHOT", icon = "Aimed Shot",
          test = function(st) fight(st); can(st, "Aimed Shot") end },
        { key = "hArcane", row = 2, label = "ARCANE SHOT", icon = "Arcane Shot",
          test = function(st)
              -- leveling: only when mana is nearly full. At 60 it is part of the rotation (Wowhead Dec 17, Icy Veins)
              fight(st); can(st, "Arcane Shot")
              needRage(st, (plain(UnitLevel("player"), 1) or 1) >= 60 and 40 or 90, false)
          end },
        -- Marksmanship: a 4 second cast, so not on the move, not in a pack, not on a dying enemy
        { key = "hSniper", row = 2, label = "SNIPER SHOT", icon = "Sniper Shot",
          test = function(st)
              fight(st); need(st, (ctx.enemies or 0) < 3 and not DRU.kit.moving()); can(st, "Sniper Shot"); needTargetAbove(st, ctx.elite and 10 or 50)
          end },

        { key = "hPet", row = 2, label = "CALL PET", icon = "Call Pet",
          test = function(st) need(st, calm() and spell["Call Pet"] and not DRU.havePet()) end },
        { key = "hAspect", row = 2, label = "ASPECT", icon = "Aspect of the Hawk",
          test = function(st)
              local name = firstKnown({ "Aspect of the Hawk", "Aspect of the Monkey" })
              need(st, calm() and name)
              for _, aspect in ipairs({ "Hawk", "Monkey", "Viper", "Cheetah", "Pack", "Wild", "Beast" }) do
                  need(st, has("Aspect of the " .. aspect) == false)
              end
              return name, "ASPECT"
          end },
        lowMana({ "Aspect of the Viper", "Auto Shot" }),
    }

    ---------------------------------------------------------------- Rogue
    DRU.ROGUE_ALERTS = {
        { key = "rEvasion", row = 1, label = "EVASION", icon = "Evasion", danger = true,
          test = function(st) need(st, ctx.combat); can(st, "Evasion"); needLowHealth(st, 40) end },

        { key = "rStealth", row = 2, label = "STEALTH", icon = "Stealth",
          test = function(st)
              need(st, calm() and ctx.hostile); can(st, "Stealth"); need(st, has("Stealth") == false)
          end },
        { key = "rOpen", row = 2, label = "OPEN", icon = "Cheap Shot",
          test = function(st)
              -- a tough enemy lives through Garrote's bleed (Icy Veins, Wowhead); else the stun
              local name = firstKnown(ctx.bleedImmune and { "Cheap Shot", "Ambush" } or ctx.elite and { "Garrote", "Cheap Shot", "Ambush" } or { "Cheap Shot", "Garrote", "Ambush" })
              need(st, not ctx.combat and ctx.hostile and name and has("Stealth") == true)
              if not st.ok then return end
              need(st, usable(name))
              return name, "OPEN: " .. name
          end },
        { key = "rRiposte", row = 2, label = "RIPOSTE", icon = "Riposte",
          test = function(st) fight(st); can(st, "Riposte") end },
        -- Subtlety (Hemorrhage or Death Mark): keep Rupture up at 4+ points (every Sub guide; Hemorrhage
        -- makes it 40% stronger since Dec 7 2026)
        { key = "rRupture", row = 2, label = "RUPTURE", icon = "Rupture",
          test = function(st)
              fight(st); need(st, spell["Rupture"] and (spell["Hemorrhage"] or spell["Death Mark"]))
              DRU.needCP(st, 4); DRU.needDot(st, "Rupture", 0.1)
              need(st, usable("Rupture"))
              if not ctx.elite then needTargetAbove(st, 30) end
          end },
        -- Deep Subtlety: stores your damage for 6 seconds. Before Rupture (Wowhead Dec 5 2026)
        { key = "rMark", row = 2, label = "DEATH MARK", icon = "Death Mark",
          test = function(st) fight(st); can(st, "Death Mark"); DRU.needCP(st, 4); lives(st, 30) end },
        { key = "rSlice", row = 2, label = "SLICE AND DICE", icon = "Slice and Dice",
          test = function(st)
              -- as soon as it is down, with any points: the first point buys the most time (Wowhead, Icy Veins,
              -- Method). Deep Subtlety (Death Mark) skips it. Only when the fight will last.
              local cp = plain(UnitPower("player", DRU.COMBO), nil)
              if type(cp) == "number" and cp > 0 then DRU.cpLast, DRU.cpAt = cp, GetTime() end      -- how many the next cast will spend
              fight(st); need(st, spell["Slice and Dice"] and not spell["Death Mark"]
                  and faded("Slice and Dice", DRU.sliceLen or 15))
              DRU.needCP(st, 1); need(st, usable("Slice and Dice"))
              if not (ctx.elite or (ctx.enemies or 0) >= 2) then needTargetAbove(st, 60) end
          end },
        { key = "rEvis", row = 2, label = "EVISCERATE", icon = "Eviscerate",
          test = function(st)
              -- Mutilate gives 2 points: at 4 the next one would waste some
              fight(st); need(st, spell["Eviscerate"]); DRU.needCP(st, spell["Mutilate"] and 4 or 5); need(st, usable("Eviscerate"))
          end },
        -- on cooldown: it gives energy back (Wowhead and Icy Veins, all three specs)
        { key = "rShank", row = 2, label = "SHANK", icon = "Shank",
          test = function(st) fight(st); can(st, "Shank") end },
        -- the spec's builder: Mutilate (Assassination), Hemorrhage (Subtlety), else Sinister Strike
        { key = "rStrike", row = 2, label = "SINISTER STRIKE", icon = "Sinister Strike",
          test = function(st)
              fight(st)
              local name = firstKnown({ "Mutilate", "Hemorrhage", "Sinister Strike" })
              need(st, name)
              if not st.ok then return end
              need(st, usable(name))
              return name, name:upper()
          end },

        { key = "rPoison", row = 2, label = "POISON YOUR WEAPONS", icon = "Poisons",
          test = function(st) need(st, calm() and spell["Poisons"] and (weaponBare() or offBare())) end },
        -- burst for an elite or a second enemy
        { key = "rFlurry", row = 2, label = "BLADE FLURRY", icon = "Blade Flurry",
          test = function(st) fight(st); need(st, ctx.elite or (ctx.enemies or 0) >= 2); can(st, "Blade Flurry") end },
        { key = "rRush", row = 2, label = "ADRENALINE RUSH", icon = "Adrenaline Rush",
          test = function(st) fight(st); need(st, ctx.elite or (ctx.enemies or 0) >= 2); can(st, "Adrenaline Rush") end },
    }

    ---------------------------------------------------------------- Shaman
    local function elemental()
        return (DRU.passive["Elemental Focus"] or spell["Lightning Mastery"] or spell["Elemental Mastery"]) and not spell["Stormstrike"]
    end
    -- Call of Flame makes Flame Shock burn longer (12 sec, 21 with all 3 points). The real length
    -- is learned the first time the game shows the burn; until then, if the spell text still says
    -- the base 12, count the full 21 so the cue never asks for a refresh over a live burn.
    DRU.durFix = DRU.durFix or {}
    DRU.durFix["Flame Shock"] = function(n)
        if DRU.passive["Call of Flame"] and n <= 12 then return 21 end
    end
    -- your fire totem is standing: true / false, a hidden value in combat, or nil when the game
    -- has no totem reader (then Fire Nova is never asked for)
    local function fireTotem()
        if not GetTotemInfo then return nil end
        local ok, have = pcall(GetTotemInfo, 1)
        if not ok then return nil end
        return have
    end
    DRU.SHAMAN_ALERTS = {
        { key = "sKick", row = 1, label = "STOP CAST", icon = "Earth Shock", danger = true,
          test = function(st) fight(st); can(st, "Earth Shock"); castingTarget(st) end },
        { key = "sHeal", row = 1, label = "HEAL YOURSELF", icon = "Healing Wave", danger = true,
          test = function(st)
              local name = firstKnown({ "Lesser Healing Wave", "Healing Wave" })
              need(st, name)
              if not st.ok then return end
              need(st, usable(name)); needLowHealth(st, 40)
              return name, "HEAL YOURSELF"
          end },

        { key = "sStorm", row = 2, label = "STORMSTRIKE", icon = "Stormstrike",
          test = function(st) fight(st); can(st, "Stormstrike") end },
        { key = "sMael", row = 2, label = "FREE LIGHTNING BOLT", icon = "Lightning Bolt",
          test = function(st)
              fight(st); need(st, spell["Lightning Bolt"] and proc("Maelstrom Weapon", "Lightning Bolt", 5))
              need(st, usable("Lightning Bolt"))
          end },
        { key = "sFlame", row = 2, label = "FLAME SHOCK", icon = "Flame Shock",
          test = function(st)
              -- Elemental always; melee in a group, where the fight lasts, and always at 60
              fight(st); need(st, spell["Flame Shock"]
                  and (elemental() or ctx.group or (plain(UnitLevel("player"), 1) or 1) >= 60))
              DRU.needDot(st, "Flame Shock", 0.1)
              need(st, ready("Flame Shock")); need(st, usable("Flame Shock")); lives(st, 40)
          end },
        { key = "sChain", row = 2, label = "CHAIN LIGHTNING", icon = "Chain Lightning",
          test = function(st) fight(st); need(st, elemental() and (ctx.enemies or 0) >= 2); can(st, "Chain Lightning") end },
        { key = "sBolt", row = 2, label = "LIGHTNING BOLT", icon = "Lightning Bolt",
          test = function(st) fight(st); need(st, elemental() and spell["Lightning Bolt"]); need(st, usable("Lightning Bolt")) end },
        { key = "sEarth", row = 2, label = "EARTH SHOCK", icon = "Earth Shock",
          test = function(st) fight(st); can(st, "Earth Shock") end },
        -- filler: blasts around your fire totem, costs a lot of mana
        { key = "sNova", row = 2, label = "FIRE NOVA", icon = "Fire Nova",
          test = function(st)
              local totem = fireTotem()
              fight(st); need(st, spell["Fire Nova"] and totem ~= nil)
              if not st.ok then return end
              need(st, totem); need(st, ready("Fire Nova")); need(st, usable("Fire Nova"))
              needRage(st, 50)
          end },
        { key = "sRage", row = 2, label = "RAGE OF THE FARSEER", icon = "Rage of the Farseer",
          test = function(st)
              fight(st); need(st, ctx.elite or (ctx.enemies or 0) >= 2); can(st, "Rage of the Farseer")
          end },

        -- Elemental: 15 seconds of faster bolts, after Flame Shock is on (Wowhead Dec 8 2026)
        { key = "sMastery", row = 2, label = "LIGHTNING MASTERY", icon = "Lightning Mastery",
          test = function(st)
              fight(st); need(st, elemental() and (ctx.elite or (ctx.enemies or 0) >= 2)); can(st, "Lightning Mastery")
              if st.ok and spell["Flame Shock"] then need(st, not DRU.dotGone("Flame Shock", 0)) end
          end },

        { key = "sShield", row = 2, label = "SHIELD", icon = "Lightning Shield",
          test = function(st)
              local name = firstKnown({ "Water Shield", "Lightning Shield" })
              need(st, calm() and name)
              need(st, has("Lightning Shield") == false and has("Water Shield") == false)
              return name, "SHIELD"
          end },
        { key = "sImbue", row = 2, label = "WEAPON", icon = "Rockbiter Weapon",
          test = function(st)
              local name = firstKnown(ctx.group and { "Windfury Weapon", "Flametongue Weapon", "Rockbiter Weapon" }
                  or { "Windfury Weapon", "Rockbiter Weapon", "Flametongue Weapon" })
              need(st, calm() and name and weaponBare())
              return name, "WEAPON"
          end },
        lowMana({ "Mana Spring Totem", "Water Shield" }),
    }

    ---------------------------------------------------------------- Priest (in combat)
    -- The Priest cues above read plain numbers, which the game hides in a fight. These do the
    -- same jobs through the condition gates, so a Priest still gets cues in combat. They sit
    -- under the plain ones in each spot, so nothing changes when the numbers can be read.
    for name, seconds in pairs({ ["Shadow Word: Pain"] = 18, ["Devouring Plague"] = 24 }) do
        DRU.DOTS[name] = true
        DEFAULT_DURATION[name] = DEFAULT_DURATION[name] or seconds
    end
    local function shadow() return spell["Shadowform"] ~= nil end
    -- Mind Flay's last ticks hit hardest (Improved Mind Flay), so no other cue may cut it short.
    -- Our own channel, from its events (4 seconds at most, in case the stop is missed).
    local flayAt
    if select(2, UnitClass("player")) == "PRIEST" then     -- CLASS is not set yet while this file loads
        local chan = CreateFrame("Frame")
        pcall(chan.RegisterUnitEvent, chan, "UNIT_SPELLCAST_CHANNEL_START", "player")
        pcall(chan.RegisterUnitEvent, chan, "UNIT_SPELLCAST_CHANNEL_STOP", "player")
        chan:SetScript("OnEvent", function(_, event, _, _, id)
            if event == "UNIT_SPELLCAST_CHANNEL_START" then
                -- another channel (Mind Control) does not hold the cues; a hidden id counts as Mind Flay
                local name = "Mind Flay"
                if id ~= nil and not secret(id) then name = plain(C_Spell.GetSpellName(id), name) end
                flayAt = name == "Mind Flay" and GetTime() or nil
            elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then flayAt = nil end
        end)
    end
    local function free(st) need(st, not (shadow() and flayAt and GetTime() - flayAt < 4)) end
    for _, alert in ipairs({
        { key = "pShield", row = 1, label = "SHIELD YOURSELF", icon = "Power Word: Shield", danger = true,
          test = function(st)
              -- Weakened Soul lasts 15 seconds: do not ask again before it is gone
              need(st, ctx.combat and spell["Power Word: Shield"] and faded("Power Word: Shield", 15))
              need(st, usable("Power Word: Shield")); needLowHealth(st, 50)
          end },
        { key = "pSelfHeal", row = 1, label = "HEAL YOURSELF", icon = "Lesser Heal", danger = true,
          test = function(st)
              local name = firstKnown({ "Flash Heal", "Heal", "Lesser Heal" })
              need(st, ctx.combat and name and not shadow())
              if not st.ok then return end
              need(st, usable(name)); needLowHealth(st, 40)
              return name, "HEAL YOURSELF"
          end },
        { key = "pWand", row = 2, label = "FINISH WITH WAND", icon = "Shoot",
          test = function(st) fight(st); free(st); need(st, spell["Shoot"]); DRU.needUnitHP(st, "target", 15, true, true) end },
        { key = "pPain", row = 2, label = "APPLY PAIN", icon = "Shadow Word: Pain",
          test = function(st)
              fight(st); free(st); need(st, spell["Shadow Word: Pain"])
              DRU.needDot(st, "Shadow Word: Pain", 0.1)
              need(st, usable("Shadow Word: Pain")); lives(st, 30)
          end },
        { key = "pPlague", row = 2, label = "APPLY PLAGUE", icon = "Devouring Plague",
          test = function(st)
              fight(st); free(st); need(st, shadow()); can(st, "Devouring Plague")
              DRU.needDot(st, "Devouring Plague", 0.1); lives(st, 35)
          end },
        { key = "pBlast", row = 2, label = "MIND BLAST", icon = "Mind Blast",
          test = function(st)
              if not ctx.combat then
                  -- Shadow pulls with it (Method Shadow, Dec 4 2026: cast before the fight; not in a raid, for threat)
                  need(st, ctx.hostile and shadow() and not IsMounted() and not IsInRaid())
                  if st.ok then need(st, inRange("Mind Blast")) end
              else fight(st) end
              free(st); can(st, "Mind Blast")
          end },
        -- right after Mind Blast (Wowhead, Icy Veins, Method). It costs 30% of your health if the enemy lives.
        { key = "pDeath", row = 2, label = "SHADOW WORD: DEATH", icon = "Shadow Word: Death",
          test = function(st)
              fight(st); free(st); need(st, shadow()); can(st, "Shadow Word: Death")
              DRU.needUnitHP(st, "player", 60, false, true)
          end },
        { key = "pFill", row = 2, label = "CAST", icon = "Smite",
          test = function(st)
              fight(st)
              local name = shadow() and firstKnown({ "Mind Flay", "Smite" }) or firstKnown({ "Holy Fire", "Smite", "Mind Flay" })
              need(st, name)
              if not st.ok then return end
              if name == "Holy Fire" then need(st, ready(name)) end
              need(st, usable(name))
              return name, name:upper()
          end },
    }) do
        DRU.PRIEST_ALERTS[#DRU.PRIEST_ALERTS + 1] = alert
    end
end

local CLASS_ALERTS = { WARRIOR = WARRIOR_ALERTS, PALADIN = PALADIN_ALERTS, DRUID = DRUID_ALERTS,
    WARLOCK = DRU.WARLOCK_ALERTS, PRIEST = DRU.PRIEST_ALERTS, MAGE = DRU.MAGE_ALERTS,
    HUNTER = DRU.HUNTER_ALERTS, ROGUE = DRU.ROGUE_ALERTS, SHAMAN = DRU.SHAMAN_ALERTS }

-- Big-icon mode: every alert of a spot sits in one place, stacked. First in the list
-- is on top, so you only ever see the most important lit one. Order: Icy Veins
-- Forever Prot Warrior / Prot Paladin leveling + tank rotation pages (Nov 2026).
local SPOT = {
    WARRIOR = {
        danger = { "lowhp", "kick", "taunt", "rescueShout", "mocking", "loose" },
        -- tank keys and Fury keys never light in the same spec, so one list holds both
        next   = { "revenge", "slam", "vrush", "clap", "sunder", "execute", "fWhirl", "fBlood", "fOver",
                   "aSpear", "aMortal", "aSlam" },
        buff   = { "demo", "rend", "shout" },               -- upkeep: never buried under the rotation
        extra  = { "block", "aSweep", "fDeath", "fReck", "cleave", "dump", "fBerserk", "bloodrage" },   -- off the GCD
    },
    PALADIN = {
        danger = { "lowhp", "kick", "taunt", "loose" },
        next   = { "consecrate", "holyshield", "holystrike", "exorcism", "wrath" },
        buff   = { "rfury", "seal", "bless", "aura", "oath" },
        extra  = { "judge", "lowmana" },             -- Judgement is off the global cooldown
    },
    DRUID = {   -- each key only lights in its own form, so one list covers all three specs
        danger = { "lowhp", "kick", "taunt", "loose" },
        next   = { "copen", "rip", "rake", "fbite", "cfill", "primal", "bfill",
                   "hurricane", "moonfire", "insect", "starfire", "wrath" },
        buff   = { "rejuv", "motw", "thorns", "ffire", "roar" },
        extra  = { "shift", "enrage", "maul", "innervate", "grasp", "lowmana" },
    },
    WARLOCK = {   -- spells you don't know yet never light, so one list covers all three specs
        danger = { "lowhp", "fear" },
        next   = { "trance", "soulfire", "drainlife", "drainsoul", "sburn", "conflag", "brand",
                   "corrupt", "bane", "immolate", "siphon", "wrack", "filler" },
        buff   = { "armor", "pet", "soullink", "curse", "petrest", "mkstone", "noshards" },
        extra  = { "lifetap", "funnel", "rof", "lowmana", "rest" },
    },
}
SPOT.PRIEST = { danger = { "priestHeal", "pShield", "pSelfHeal" },
    next = { "priestDamage", "pWand", "pPain", "pPlague", "pBlast", "pDeath", "pFill" },
    buff = { "priestBuff" }, extra = { "lowmana" } }
SPOT.MAGE = { danger = { "mBarrier", "mShield", "mNova" },
    next = { "mWand", "mLance", "mScorch", "mPyro", "mMissiles", "mBlast", "mWrath", "mFill" },
    buff = { "mInt", "mArmor" }, extra = { "lowmana" } }
SPOT.HUNTER = { danger = { "hMend", "hFeign" },
    next = { "hMark", "hRaptor", "hSting", "hHawk", "hMulti", "hSniper", "hAimed", "hArcane" },
    buff = { "hPet", "hAspect" }, extra = { "lowmana" } }
SPOT.ROGUE = { danger = { "rEvasion" },
    next = { "rStealth", "rOpen", "rRiposte", "rMark", "rRupture", "rSlice", "rEvis", "rShank", "rStrike" },
    buff = { "rPoison" }, extra = { "rFlurry", "rRush" } }
SPOT.SHAMAN = { danger = { "sHeal", "sKick" },
    next = { "sFlame", "sStorm", "sMael", "sChain", "sBolt", "sEarth", "sNova" },
    buff = { "sShield", "sImbue" }, extra = { "sMastery", "sRage", "lowmana" } }
DRU.warriorSingleNext = SPOT.WARRIOR.next
DRU.warriorPackNext = { "clap", "revenge", "slam", "vrush", "sunder", "execute", "fWhirl", "fBlood", "fOver",
    "aSpear", "aMortal", "aSlam" }
-- Fury (Icy Veins Forever): Whirlwind > Bloodthirst > Execute; same order on packs
DRU.warriorFuryNext = { "fWhirl", "fBlood", "execute", "vrush", "fOver", "aSpear", "revenge", "slam", "clap", "sunder",
    "aMortal", "aSlam" }
-- Arms (Icy Veins Dec 17 2026): Spearing Strike > Overpower > Mortal Strike > Execute > Slam
DRU.warriorArmsNext = { "aSpear", "fOver", "aMortal", "execute", "vrush", "aSlam", "fWhirl", "fBlood", "revenge", "slam",
    "clap", "sunder" }
-- Destruction with Shadow and Flame: a DoT that ran out comes before Conflagrate and Shadowburn, which are
-- then pressed on cooldown (Icy Veins Dec 17, Wowhead Dec 23 2026). Before that talent they are finishers.
DRU.warlockNext = SPOT.WARLOCK.next
DRU.warlockFlameNext = { "trance", "soulfire", "drainlife", "drainsoul", "brand", "bane", "immolate", "corrupt", "siphon",
    "conflag", "sburn", "wrack", "filler" }
local SPOT_SIZE = { danger = 64, next = 64, buff = 44, extra = 64 }   -- big, easy to see

-- Racials (Wowhead WoW Forever race pages, Nov 2026). Every class gets them; an alert
-- or a cooldown icon only shows when your character really has that racial.
do
    -- Damage racials: worth it on tough fights (elite, 2+ mobs, or getting hit hard).
    local BURST = { "Elune's Light", "Blood Fury", "Berserking" }
    local racial = { key = "racial", row = 2, label = "RACIAL", icon = "Berserking",
      test = function(st)
          local n = firstKnown(BURST)
          local tough = ctx.elite or (ctx.enemies or 0) >= 2 or (tankingHard and tankingHard())
          need(st, n and ctx.combat and ctx.hostile and tough)
          if not st.ok then return end
          need(st, ready(n)); need(st, usable(n))
          return n, n:upper()
      end }
    -- Tauren: War Stomp stops a cast when your normal interrupt isn't ready.
    local stomp = { key = "stomp", row = 1, label = "WAR STOMP", danger = true, icon = "War Stomp",
      test = function(st)
          need(st, spell["War Stomp"] and ctx.combat and ctx.hostile and (ctx.enemies or 0) >= 1)
          if not st.ok then return end
          need(st, ready("War Stomp")); need(st, usable("War Stomp"))
          castingTarget(st)
      end }
    for _, list in pairs(CLASS_ALERTS) do list[#list + 1] = racial; list[#list + 1] = stomp end
    for _, sp in pairs(SPOT) do
        table.insert(sp.danger, "stomp")       -- under the class interrupt
        table.insert(sp.extra, 1, "racial")    -- off the global cooldown: first in its spot
    end
    -- cooldown row: every combat racial (only the ones you know get an icon)
    DRU.RACIAL_CDS = { "Elune's Light", "Shadowmeld", "Blood Fury", "Berserking", "Stoneform", "War Stomp",
        "Will of the Forsaken", "Will to Survive", "Escape Artist", "Shatter Curse" }
end

---------------------------------------------------------------------------
-- UI
---------------------------------------------------------------------------
local main = CreateFrame("Frame", "DBagsAlertsFrame", UIParent)
DBagsAlertsState.main = main

do -- Shared settings behavior: one opaque window at a time, draggable and remembered.
    local windows = {}
    DBagsAlertsState.settingsWindows = windows
    DBagsAlertsState.prepareSettingsWindow = function(w, key)
        windows[key] = w
        if key ~= "main" and not rawget(w, "dbaChrome") then
            local chrome=CreateFrame("Frame",nil,w,"BackdropTemplate")
            chrome:SetPoint("TOPLEFT",-7,7);chrome:SetPoint("BOTTOMRIGHT",7,-7)
            chrome:SetFrameLevel(math.max(0,(w:GetFrameLevel() or 1)-1))
            chrome:SetBackdrop({edgeFile="Interface\\DialogFrame\\UI-DialogBox-Border",edgeSize=20})
            w.dbaChrome=chrome
        end
        w:SetMovable(true); w:SetClampedToScreen(true); w:EnableMouse(true)
        w:RegisterForDrag("LeftButton")
        w:SetScript("OnDragStart", function(self) self:StartMoving() end)
        w:SetScript("OnDragStop", function(self)
            self:StopMovingOrSizing()
            local point, _, relative, x, y = self:GetPoint()
            DBagsAlertsDB.windows = DBagsAlertsDB.windows or {}
            DBagsAlertsDB.windows[key] = {point, relative, x, y}
        end)
        local pos = DBagsAlertsDB and DBagsAlertsDB.windows and DBagsAlertsDB.windows[key]
        if type(pos) == "table" and type(pos[1]) == "string" then
            w:ClearAllPoints(); w:SetPoint(pos[1], UIParent, pos[2], pos[3], pos[4])
        end
    end
    DBagsAlertsState.showSettingsWindow = function(w, key)
        for name, other in pairs(windows) do if name ~= key then other:Hide() end end
        -- The family look. Done here, every time a settings window opens: these windows are built
        -- already shown, so an OnShow hook never ran for them.
        if DragbagEmporiumTheme then
            DragbagEmporiumTheme.Settings(w, { title = rawget(w, "dbaTitle"), close = rawget(w, "dbaClose"), band = key == "main" and 50 or 43 })
        end
        w:Show(); w:Raise()
    end
    DBagsAlertsState.isSettingsOpen = function()
        for _, w in pairs(windows) do if w:IsShown() then return true end end
        return false
    end
    DBagsAlertsState.settingsBackButton = function(w, callback)
        local b = CreateFrame("Button", nil, w, "UIPanelButtonTemplate")
        b:SetSize(80, 24); b:SetPoint("BOTTOMLEFT", 14, 14); b:SetText("Back")
        b:SetScript("OnClick", function() w:Hide(); callback() end)
        return b
    end
end

main:SetSize(10, 10)
main:SetMovable(true)
main:SetClampedToScreen(true)
main:RegisterForDrag("LeftButton")
main:SetScript("OnDragStart", function(self) if not DB.locked then self:StartMoving() end end)
main:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local p, _, rp, x, y = self:GetPoint()
    -- the Suite layout keeps its own place, so turning it off puts the HUD back where it was
    if not (DRU.suiteMoved and DRU.suiteMoved(p, rp, x, y)) then DB.point = { p, rp, x, y } end
    if DBagsAlertsState.placeClickers then DBagsAlertsState.placeClickers() end
end)
main.bg = main:CreateTexture(nil, "BACKGROUND")
main.bg:SetAllPoints()
main.bg:SetColorTexture(0.2, 0.6, 1, 0.25)
-- Unlocked: drag to move, mouse wheel to resize.
main:SetScript("OnMouseWheel", function(self, delta)
    if DB.locked then return end
    DB.scale = math.max(0.5, math.min(2.5, (DB.scale or 1) + delta * 0.05))
    self:SetScale(DB.scale)
end)

-- Look: flat dark bars, thin black borders, outlined text.
-- Look inspired by EllesmereUI / Naowh: smooth flat bars,
-- 1px black pixel borders, icons packed edge to edge, no boxes or glows.
local MEDIA = "Interface\\AddOns\\DBagsAlerts\\Media\\"
local FLAT = "Interface\\Buttons\\WHITE8X8"
local BAR_TEX = MEDIA .. "Smooth.tga"
local FONT = (DragbagEmporiumTheme and DragbagEmporiumTheme.bold or "Fonts\\FRIZQT__.TTF")          -- WoW's own font: familiar, easy to read
local FALLBACK_FONT = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
local function styleText(fs, size, r, g, b)
    if not fs:SetFont(FONT, size, "OUTLINE") then fs:SetFont(FALLBACK_FONT, size, "OUTLINE") end
    fs:SetShadowOffset(0, 0)
    if r then fs:SetTextColor(r, g, b) end
end
local function setText(fs, s)          -- skip the work when the text didn't change
    if fs._t ~= s then fs._t = s; fs:SetText(s) end
end
local function addBorder(f, r, g, b, a, px)
    px = px or 1
    local t = {}
    for i = 1, 4 do
        local e = f:CreateTexture(nil, "OVERLAY", nil, 7)
        e:SetColorTexture(r, g, b, a or 1)
        t[i] = e
    end
    t[1]:SetPoint("TOPLEFT", -px, px); t[1]:SetPoint("TOPRIGHT", px, px); t[1]:SetHeight(px)
    t[2]:SetPoint("BOTTOMLEFT", -px, -px); t[2]:SetPoint("BOTTOMRIGHT", px, -px); t[2]:SetHeight(px)
    t[3]:SetPoint("TOPLEFT", -px, px); t[3]:SetPoint("BOTTOMLEFT", -px, -px); t[3]:SetWidth(px)
    t[4]:SetPoint("TOPRIGHT", px, px); t[4]:SetPoint("BOTTOMRIGHT", px, -px); t[4]:SetWidth(px)
    return t
end
local function colorBorder(t, r, g, b, a) for _, e in ipairs(t) do e:SetColorTexture(r, g, b, a or 1) end end

-- Icons that always exist, for alerts whose spell you don't have (yet).
local FALLBACK_ICON = {
    lowhp = "Interface\\Icons\\Spell_Holy_SealOfProtection",
    loose = "Interface\\Icons\\Ability_Warrior_Challange",
    taunt = "Interface\\Icons\\Ability_Warrior_Challange",
    lowmana = "Interface\\Icons\\INV_Drink_07",
    kick = "Interface\\Icons\\Ability_Kick",
}
local DEFAULT_ICON = "Interface\\Icons\\Ability_Warrior_DefensiveStance"

local SIZE = { 46, 38 }
local GAP = 8
local BAR_W = 240

local function makeSlot(a)
    local size = SIZE[a.row]
    local root = CreateFrame("Frame", nil, main)
    root:SetSize(size, size)
    local parent, gates = root, {}
    for i = 1, 4 do
        local g = CreateFrame("Frame", nil, parent)
        g:SetAllPoints(root)
        gates[i], parent = g, g
    end
    local c = CreateFrame("Frame", nil, parent)
    c:SetAllPoints(root)
    c.icon = c:CreateTexture(nil, "ARTWORK")
    c.icon:SetAllPoints()
    c.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)     -- zoomed, no Blizzard bevel
    addBorder(c, 0, 0, 0, 1, 1)                    -- 1px black pixel border
    local edge = CreateFrame("Frame", nil, c)
    edge:SetPoint("TOPLEFT", 1, -1); edge:SetPoint("BOTTOMRIGHT", -1, 1)
    c.edge = addBorder(edge, 1, 0.15, 0.15, 1, 2)   -- thick red edge: danger is obvious
    if not a.danger then colorBorder(c.edge, 0, 0, 0, 0) end   -- only danger gets a red edge
    c.edgeFrame = edge
    -- solid name plate: when icons are stacked, the top one's plate hides the names below
    c.plate = c:CreateTexture(nil, "BACKGROUND")
    c.plate:SetColorTexture(0.04, 0.04, 0.05, 0.9)
    c.plate:SetPoint("TOP", root, "BOTTOM", 0, -2)
    c.plate:SetSize(size + 20, 22)
    c.text = c:CreateFontString(nil, "OVERLAY")
    styleText(c.text, a.row == 1 and 11 or 9, 1, 0.85, 0.25)
    c.text:SetPoint("CENTER", c.plate, "CENTER", 0, 0)
    c.text:SetWidth(size + 18)          -- long names wrap onto two lines
    c.text:SetWordWrap(true)
    c.text:SetJustifyH("CENTER")
    if a.danger then c.text:SetTextColor(1, 0.35, 0.35) end
    if a.danger then   -- the red border pulses; the icon itself stays solid
        local ag = edge:CreateAnimationGroup()
        ag:SetLooping("BOUNCE")
        local fade = ag:CreateAnimation("Alpha")
        fade:SetFromAlpha(1); fade:SetToAlpha(0.35); fade:SetDuration(0.45)
        ag:Play()
    end
    a.root, a.gates, a.c = root, gates, c
    a.iconName = nil
end

-- Put an alert's frames on their own layer (L .. L+6), so stacks draw in order.
local function setLevels(a, L)
    a.layer = L
    a.root:SetFrameLevel(L)
    for i = 1, 4 do a.gates[i]:SetFrameLevel(L + i) end
    a.c:SetFrameLevel(L + 5)
    a.c.edgeFrame:SetFrameLevel(L + 6)
end

-- Range: like Blizzard's action bars - the big icon itself is colored red when
-- you're out of melee, amber a few steps out. No extra shapes.
local ring = CreateFrame("Frame", nil, main)    -- holds the mob count on the big icon
-- mob count, bottom-right of the big icon (orange = heavy hits)
ring.count = ring:CreateFontString(nil, "OVERLAY")
styleText(ring.count, 20, 1, 1, 1)
ring.count:SetPoint("BOTTOMRIGHT", -2, 2)

-- A bar: flat fill, dark back, black outline, label on the left, value on the right,
-- and a bright spark riding the end of the fill (anchored, so no math on secrets).
-- "Classic WoW" style: Blizzard's own rounded gold-edged frame (the tooltip border)
-- around every bar and icon spot, and WoW's classic glossy bar texture.
local CLASSIC_TEX = "Interface\\TargetingFrame\\UI-StatusBar"
local EDGE = { edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
               insets = { left = 3, right = 3, top = 3, bottom = 3 } }
local GOLD = { 0.86, 0.72, 0.42 }
-- The shared floating layout is flat; the previous layout remains available with /bb oldlook.
local function classic() return not DRU.lux and (not DB or DB.style ~= "clean") end
local function goldFrame(parent, pad)
    local f = CreateFrame("Frame", nil, parent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    f:SetPoint("TOPLEFT", -pad, pad); f:SetPoint("BOTTOMRIGHT", pad, -pad)
    if f.SetBackdrop then
        f:SetBackdrop(EDGE)
        f:SetBackdropBorderColor(GOLD[1], GOLD[2], GOLD[3], 1)
    end
    f:Hide()
    return f
end
local BARS = {}

local function makeBar(r, g, b, h, label, parent)
    local bar = CreateFrame("StatusBar", nil, parent or main)
    bar:SetSize(BAR_W, h)
    bar:SetStatusBarTexture(BAR_TEX)
    bar:SetStatusBarColor(r, g, b)
    bar.col = { r, g, b }
    bar.bg = bar:CreateTexture(nil, "BACKGROUND")
    bar.bg:SetAllPoints(); bar.bg:SetTexture(BAR_TEX); bar.bg:SetVertexColor(0.06, 0.06, 0.07, 0.85)
    bar.px = addBorder(bar, 0, 0, 0, 1, 1)
    bar.frame = goldFrame(bar, 4)
    BARS[#BARS + 1] = bar
    bar.left = bar:CreateFontString(nil, "OVERLAY")
    styleText(bar.left, math.max(9, h - 6), 0.9, 0.9, 0.9)
    bar.left:SetPoint("LEFT", 4, 0)
    bar.left:SetText(label or "")
    bar.text = bar:CreateFontString(nil, "OVERLAY")
    styleText(bar.text, math.max(10, h - 6), 1, 1, 1)
    bar.text:SetPoint("RIGHT", -4, 0)
    return bar
end

-- No box behind the bars (an invisible anchor only)
local panel = CreateFrame("Frame", nil, main)
panel.bg = panel:CreateTexture(nil, "BACKGROUND", nil, -8)
panel.bg:SetAllPoints(); panel.bg:SetColorTexture(0, 0, 0, 0)

local healthBar = makeBar(0.1, 0.8, 0.1, 28, "")       -- classic WoW green
local rageBar = makeBar(0.85, 0.15, 0.15, 18, "")
local threatBar = makeBar(0.15, 0.75, 0.3, 10, "")
local swingBar = makeBar(0.8, 0.8, 0.85, 10, "")
threatBar.text:Hide(); swingBar.text:Hide()
styleText(healthBar.text, 18, 1, 1, 1); styleText(rageBar.text, 14, 1, 1, 1)
healthBar.text:ClearAllPoints(); healthBar.text:SetPoint("CENTER")    -- numbers in the middle, big
rageBar.text:ClearAllPoints(); rageBar.text:SetPoint("CENTER")
panel.accent = panel:CreateTexture(nil, "ARTWORK")
panel.accent:SetColorTexture(0, 0, 0, 0)

-- "Spend here" marker on the rage bar (where the gold starts).
rageBar.tick = rageBar:CreateTexture(nil, "OVERLAY", nil, 6)
rageBar.tick:SetColorTexture(1, 1, 1, 0.8); rageBar.tick:SetSize(2, 13)

-- Advice line: one plain sentence under the power bar. Three sentences sit on top of
-- each other; rage (maybe secret) picks which one is visible through curve alphas.
local advice = CreateFrame("Frame", nil, main)
advice:SetSize(BAR_W, 16)
local function adviceLine(r, g, b)
    local fs = advice:CreateFontString(nil, "OVERLAY")
    styleText(fs, 13, r, g, b); fs:SetPoint("CENTER")
    return fs
end
advice.low = adviceLine(0.75, 0.75, 0.8)
advice.mid = adviceLine(0.85, 0.85, 0.88)
advice.highGate = CreateFrame("Frame", nil, advice)   -- holds the alpha; the text inside pulses
advice.highGate:SetAllPoints()
advice.high = advice.highGate:CreateFontString(nil, "OVERLAY")
styleText(advice.high, 13, 1, 0.82, 0.15); advice.high:SetPoint("CENTER")
do  -- the "too much rage" sentence pulses so you notice it
    local ag = advice.high:CreateAnimationGroup()
    ag:SetLooping("BOUNCE")
    local a = ag:CreateAnimation("Alpha"); a:SetFromAlpha(1); a:SetToAlpha(0.6); a:SetDuration(0.6)
    advice.highAnim = ag
end

local info = main:CreateFontString(nil, "OVERLAY")
styleText(info, 9, 0.7, 0.7, 0.75)

-- Health color: green -> yellow -> orange -> red as you drop.
-- Two copies of the health bar (yellow, red) sit on top of the green one and fade in
-- as health falls. Their fade comes from UnitHealthPercent + a curve, so it keeps
-- working when health is secret in combat (we only hand the value to SetAlpha).
local updateHealthColor, styleHealthColor
do
    local text = CreateFrame("Frame", nil, healthBar)    -- keeps the % above the color layers
    text:SetAllPoints()
    healthBar.text:SetParent(text)
    local function layer(r, g, b)
        local s = CreateFrame("StatusBar", nil, healthBar)
        s:SetAllPoints(); s:SetStatusBarTexture(BAR_TEX); s:SetStatusBarColor(r, g, b)
        s:SetMinMaxValues(0, 1); s:SetValue(0); s:SetAlpha(0)
        return s
    end
    local yellow = layer(1, 0.82, 0.1)
    local red = layer(0.9, 0.1, 0.08)
    -- fade in: yellow from 75% down to 45%, red from 45% down to 15% (yellow+red = orange)
    local function fadeCurve(full, none)
        local ok, cv = pcall(function()
            local c = C_CurveUtil.CreateCurve()
            c:SetType(Enum.LuaCurveType.Linear)
            c:AddPoint(0, 1); c:AddPoint(full, 1); c:AddPoint(none, 0); c:AddPoint(1, 0)
            return c
        end)
        return ok and cv or nil
    end
    local yC = C_CurveUtil and fadeCurve(0.45, 0.75)
    local rC = C_CurveUtil and fadeCurve(0.15, 0.45)
    local function plainFade(frac, full, none)
        if frac <= full then return 1 elseif frac >= none then return 0 end
        return (none - frac) / (none - full)
    end
    local function fade(s, cv, full, none, h, m)
        if not secret(h) and not secret(m) then
            s:SetAlpha((m and m > 0) and plainFade(h / m, full, none) or 0)
        elseif cv and UnitHealthPercent then
            local ok, a = pcall(UnitHealthPercent, "player", false, cv)
            if ok and not pcall(s.SetAlpha, s, a) then s:SetAlpha(0) end
        end
    end
    -- setValue = the same smooth setter the green bar uses, so the layers move together
    updateHealthColor = function(h, m, setValue)
        for _, s in ipairs({ yellow, red }) do
            pcall(s.SetMinMaxValues, s, 0, m)
            setValue(s, h)
        end
        fade(yellow, yC, 0.45, 0.75, h, m)
        fade(red, rC, 0.15, 0.45, h, m)
    end
    styleHealthColor = function(tex)
        yellow:SetStatusBarTexture(tex); yellow:SetStatusBarColor(1, 0.82, 0.1)
        red:SetStatusBarTexture(tex); red:SetStatusBarColor(0.9, 0.1, 0.08)
        local L = healthBar:GetFrameLevel() or 1
        yellow:SetFrameLevel(L + 1); red:SetFrameLevel(L + 2); text:SetFrameLevel(L + 3)
    end
end

-- Swing timer. Forever fires PLAYER_SWING the moment your auto-attack lands
-- (technique from AKForeverCombatTimers, MIT). If its length is secret in combat
-- we use your weapon speed, read whenever it is readable.
local swing = { start = 0, dur = 0, speed = nil, rangedSpeed = nil, ranged = false }
DBagsAlertsState.swing = swing
local QUEUED_SPELLS = { "Heroic Strike", "Cleave" }
local function readSpeed()
    local ok, mh = pcall(UnitAttackSpeed, "player")
    if ok and mh and not secret(mh) and mh > 0 then swing.speed = mh end
    if UnitRangedDamage then
        local okR, speed = pcall(UnitRangedDamage, "player")
        if okR and not secret(speed) and type(speed) == "number" and speed > 0 then swing.rangedSpeed = speed end
    end
end
local function onSwing(duration, swingType)
    -- Forever uses PlayerSwingType, not SwingType. Offhand must not reset the bar.
    if secret(swingType) then return end
    local types = Enum and (Enum.PlayerSwingType or Enum.SwingType)
    local mh, ranged = types and types.MainHand or 0, types and types.Ranged or 2
    if swingType ~= nil and swingType ~= mh and swingType ~= ranged then return end
    swing.ranged = swingType == ranged
    readSpeed()
    local speed = swing.speed
    if swing.ranged then speed = swing.rangedSpeed end
    local d = (not secret(duration) and type(duration) == "number" and duration > 0) and duration or speed
    if not d then swing.start, swing.dur = 0, 0 return end
    swing.start, swing.dur = GetTime(), d
end
local function onAttackSpeed()
    local old = swing.speed
    if swing.ranged then old = swing.rangedSpeed end
    readSpeed()
    local speed = swing.speed
    if swing.ranged then speed = swing.rangedSpeed end
    local now = GetTime()
    if old and speed and old ~= speed and now < swing.start + swing.dur then
        -- haste/slow mid-swing: stretch what is left using the active weapon.
        local left = (swing.start + swing.dur - now) * speed / old
        swing.dur = (now - swing.start) + left
    end
end
-- Runs every frame, so it does as little as possible: one SetValue, and the
-- text / colour only a few times a second.
local swingTextAt, swingQAt, swingShown, swingQueued, swingMax = 0, 0, nil, nil, nil
local function updateSwing()
    local now = GetTime()
    local left = swing.start + swing.dur - now
    local show = (not DB.off.swing and not DRU.caster and (left > 0 or (ctx.combat and ctx.hostile))) and true or false
    if show ~= swingShown then swingShown = show; swingBar:SetShown(show) end
    if not show then return end
    if left > 0 and swing.dur > 0 then
        if swingMax ~= swing.dur then swingMax = swing.dur; swingBar:SetMinMaxValues(0, swing.dur) end
        swingBar:SetValue(now - swing.start)
        if now - swingTextAt >= 0.05 then swingTextAt = now; swingBar.text:SetFormattedText("%.1f", left) end
    elseif swingMax ~= -1 then
        swingMax = -1
        swingBar:SetMinMaxValues(0, 1); swingBar:SetValue(1)
        swingBar.text:SetText("")
    end
    -- Warrior: bar turns gold while Heroic Strike / Cleave is queued on the next swing.
    if now - swingQAt >= 0.1 then
        swingQAt = now
        local queued = false
        for _, n in ipairs(QUEUED_SPELLS) do
            if spell[n] then
                local q = IsCurrentSpell(spell[n])
                if not swing.ranged and not secret(q) and q then queued = true end
            end
        end
        local color = swing.ranged and "shot" or queued
        if color ~= swingQueued then
            swingQueued = color
            if swing.ranged then swingBar:SetStatusBarColor(0.25, 0.65, 1)
            elseif queued then swingBar:SetStatusBarColor(1, 0.78, 0.1)
            else swingBar:SetStatusBarColor(0.8, 0.8, 0.88) end
        end
    end
end
threatBar:SetMinMaxValues(0, 100)
-- Threat: a green bar (you have it) with a red bar on top (you don't). Their alpha
-- comes from isTanking, which may be secret, so one of them shows.
threatBar.red = CreateFrame("StatusBar", nil, threatBar)
threatBar.red:SetAllPoints(); threatBar.red:SetStatusBarTexture(FLAT)
threatBar.red:SetStatusBarColor(0.9, 0.15, 0.15); threatBar.red:SetMinMaxValues(0, 100)
threatBar.red:SetFrameLevel(threatBar:GetFrameLevel() + 1)
threatBar.top = CreateFrame("Frame", nil, threatBar)
threatBar.top:SetAllPoints(); threatBar.top:SetFrameLevel(threatBar:GetFrameLevel() + 2)
threatBar.ok = threatBar.top:CreateFontString(nil, "OVERLAY")
styleText(threatBar.ok, 9, 0.55, 1, 0.6); threatBar.ok:SetPoint("LEFT", threatBar, "LEFT", 4, 0)
threatBar.ok:SetText("TANKING")
threatBar.bad = threatBar.top:CreateFontString(nil, "OVERLAY")
styleText(threatBar.bad, 9, 1, 0.85, 0.85); threatBar.bad:SetPoint("LEFT", threatBar, "LEFT", 4, 0)
threatBar.bad:SetText("NO AGGRO")
threatBar.text:SetParent(threatBar.top)
threatBar.left:SetText("")
threatBar.ok:Hide(); threatBar.bad:Hide()   -- color says it: green = tanking, red = not

-- Cooldown row: real cooldown spirals + countdown numbers, even when the times are secret.
local CLASS_CDS = {
    -- Rotation buttons are left out: the big icons already tell you when to press them.
    -- This row is for emergency + utility cooldowns you want to know are ready in advance.
    WARRIOR = { "Shield Wall", "Last Stand", "Retaliation", "Challenging Shout", "Concussion Blow",
        "Intimidating Shout", "Berserker Rage", "Recklessness", "Death Wish", "Pummel" },
    PALADIN = { "Templar's Bulwark", "Divine Protection", "Divine Shield", "Lay on Hands",
        "Blessing of Protection", "Blessing of Freedom" },
    DRUID = { "Barkskin", "Frenzied Regeneration", "Innervate", "Tranquility", "Challenging Roar", "Dash" },
    WARLOCK = { "Death Coil", "Howl of Terror", "Shadow Ward", "Amplify Curse", "Fel Domination", "Soulshatter" },
}
CLASS_CDS.MAGE = { "Frost Nova", "Blink", "Counterspell", "Ice Barrier", "Ice Block", "Evocation", "Cold Snap", "Presence of Mind", "Combustion", "Arcane Power" }
CLASS_CDS.HUNTER = { "Feign Death", "Disengage", "Intimidation", "Bestial Wrath", "Rapid Fire", "Deterrence", "Scatter Shot", "Concussive Shot" }
CLASS_CDS.ROGUE = { "Kick", "Gouge", "Evasion", "Sprint", "Vanish", "Blade Flurry", "Adrenaline Rush", "Kidney Shot", "Blind" }
CLASS_CDS.SHAMAN = { "Earth Shock", "Stormstrike", "Grounding Totem", "Lightning Mastery", "Nature's Swiftness", "Rage of the Farseer" }
CLASS_CDS.PRIEST = { "Fade", "Psychic Scream", "Desperate Prayer", "Inner Focus", "Power Infusion", "Penance", "Prayer of Mending" }
for _, list in pairs(CLASS_CDS) do
    for _, n in ipairs(DRU.RACIAL_CDS or {}) do list[#list + 1] = n end
end
local CD_SIZE = 40
local cdIcons = {}
local function makeCD(name)
    local f = CreateFrame("Frame", nil, main)
    f:SetSize(CD_SIZE, CD_SIZE)
    f.icon = f:CreateTexture(nil, "ARTWORK")
    f.icon:SetAllPoints(); f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    addBorder(f, 0, 0, 0, 1, 1)
    f.cd = CreateFrame("Cooldown", nil, f, "CooldownFrameTemplate")
    f.cd:SetAllPoints()
    if f.cd.SetCountdownFont then pcall(f.cd.SetCountdownFont, f.cd, "GameFontHighlightLarge") end   -- big timer numbers
    if f.cd.SetHideCountdownNumbers then f.cd:SetHideCountdownNumbers(false) end
    pcall(f.cd.SetDrawEdge, f.cd, false)                 -- clean dark sweep, no bright edge line
    pcall(f.cd.SetDrawBling, f.cd, false)                -- we do our own "ready" pop instead
    pcall(f.cd.SetSwipeColor, f.cd, 0, 0, 0, 0.7)
    -- not enough rage/mana: blue tint, like Blizzard's action bars
    f.dim = f:CreateTexture(nil, "OVERLAY")
    f.dim:SetAllPoints(); f.dim:SetColorTexture(0.1, 0.25, 0.8, 0.55); f.dim:SetAlpha(0)
    -- quick "pop" the moment it comes off cooldown
    f.pop = f:CreateAnimationGroup()
    local s = f.pop:CreateAnimation("Scale")
    s:SetScaleFrom(1.3, 1.3); s:SetScaleTo(1, 1); s:SetDuration(0.2)
    if s.SetSmoothing then s:SetSmoothing("OUT") end
    -- Blizzard-style proc glow: shows when this button is what the alerts say to press.
    -- Its own little gate chain, so it can follow secret (locked) conditions too.
    f.glowGates = {}
    local gp = f
    for i = 1, 4 do
        local g = CreateFrame("Frame", nil, gp)
        g:SetAllPoints(f)
        f.glowGates[i], gp = g, g
    end
    f.glowGates[1]:SetAlpha(0)
    f.glow = gp:CreateTexture(nil, "OVERLAY", nil, 7)
    f.glow:SetTexture(MEDIA .. "ProcGlow.tga")        -- our own glow art (icon = middle 64%)
    f.glow:SetBlendMode("ADD")
    f.glow:SetVertexColor(1, 0.82, 0.25)
    f.glow:SetPoint("CENTER")
    local ga = f.glow:CreateAnimationGroup()
    ga:SetLooping("BOUNCE")
    local gfade = ga:CreateAnimation("Alpha")
    gfade:SetFromAlpha(1); gfade:SetToAlpha(0.45); gfade:SetDuration(0.5)
    ga:Play()
    f.alphaT = 1                                         -- target alpha; faded smoothly each frame
    f.name = name
    return f
end

-- Big-icon mode: [danger] [ NEXT ] [buff / extra], each a stack of alerts.
-- Empty-slot backgrounds, so the block keeps its shape when nothing is lit.
local slotBG = {}
local function slotBack(key, x, y, s)
    local f = slotBG[key]
    if not f then
        f = CreateFrame("Frame", nil, main)
        f.t = f:CreateTexture(nil, "BACKGROUND")
        f.t:SetAllPoints(); f.t:SetColorTexture(0, 0, 0, 0.35)
        f.px = addBorder(f, 0, 0, 0, 0.8, 1)
        f.frame = goldFrame(f, 4)
        slotBG[key] = f
    end
    f:SetSize(s, s); f:ClearAllPoints()
    f:SetPoint("TOPLEFT", main, "TOPLEFT", x, y)
    f:SetFrameLevel(main:GetFrameLevel() + 1)
    f.frame:SetShown(classic())
    f.t:SetColorTexture(0, 0, 0, classic() and 0.55 or 0.35)
    f:Show()
end

-- Switch every bar between the two styles.
local function applyStyle()
    local c = classic()
    for _, bar in ipairs(BARS) do
        local tex = c and CLASSIC_TEX or BAR_TEX     -- new warlock look: Blizzard bar texture
        bar:SetStatusBarTexture(tex)
        bar:SetStatusBarColor(bar.col[1], bar.col[2], bar.col[3])
        bar.bg:SetTexture(tex)
        bar.bg:SetVertexColor(0.06, 0.06, 0.07, c and 0.9 or 0.85)
        bar.frame:SetShown(c)
        bar.frame:SetFrameLevel(bar:GetFrameLevel() + 4)
        colorBorder(bar.px, 0, 0, 0, c and 0 or 1)
    end
    styleHealthColor(c and CLASSIC_TEX or BAR_TEX)
end
-- Other parts of Battle Buddy (the pet frame) hand their bars over, so every bar is drawn the same
-- way and follows the same style setting. Looks only.
DBagsAlertsState.adoptBar = function(bar, bg, r, g, b, framed)
    bar.col = { r, g, b }
    bar.bg = bg
    bar.px = addBorder(bar, 0, 0, 0, 1, 1)
    bar.frame = framed and goldFrame(bar, 4) or { SetShown = function() end, SetFrameLevel = function() end, Hide = function() end }
    BARS[#BARS + 1] = bar
    local c = classic()
    local tex = c and CLASSIC_TEX or BAR_TEX
    bar:SetStatusBarTexture(tex); bar:SetStatusBarColor(r, g, b)
    bg:SetTexture(tex); bg:SetVertexColor(0.06, 0.06, 0.07, c and 0.9 or 0.85)
    bar.frame:SetShown(c); colorBorder(bar.px, 0, 0, 0, c and 0 or 1)
end
-- the player health green of the look in use (the pet frame uses the same one)
DBagsAlertsState.healthGreen = function()
    if DRU.lux then return 0.19, 0.55, 0.38 end
    return 0.1, 0.8, 0.1
end

local blockW = BAR_W
local layoutExtras          -- target frame + cast bars; defined further down
-- Big-icon block (EllesmereUI style): a small buff icon on top, then
-- [danger][ NEXT ][extra] packed edge to edge, bars the same width right under.
local function layoutStack()
    local byKey = {}
    for _, a in ipairs(ALERTS) do byKey[a.key] = a; a.root:Hide(); a.inSpot = false end
    local sp = SPOT[CLASS]
    local M, B = SPOT_SIZE.next, SPOT_SIZE.buff
    -- clean style: icons share 1px lines. Classic style: gold frames need a little room.
    local g = classic() and 10 or 1
    local pad = classic() and 5 or 0
    if DRU.lux then M = 74 end     -- new warlock look: three big icons fill the 224 px column
    local W = M * 3 + 2 * g + 2 * pad
    local rowY = -(pad + B + g)
    local pos = {
        buff   = { DRU.lux and (W - B) / 2 or pad, -pad, B },
        danger = { pad, rowY, M },
        next   = { pad + M + g, rowY, M },
        extra  = { pad + 2 * (M + g), rowY, M },
    }
    -- no empty background boxes: a frame only shows around an icon that is lit
    -- (new warlock look: dark empty squares keep the row's shape, like a cooldown bar)
    if DRU.lux then
        for _, spot in ipairs({ "danger", "next", "extra" }) do
            local p = pos[spot]
            slotBack(spot, p[1], p[2], p[3])
        end
    end
    local base = main:GetFrameLevel() + 5
    if DRU.partnerPlace then DRU.partnerPlace(pos, 1, 0, 0) end
    for spot, keys in pairs(sp) do
        local p = pos[spot]
        for i, key in ipairs(keys) do
            local a = byKey[key]
            if a then
                a.inSpot = true
                a.root:SetSize(p[3], p[3])
                a.root:ClearAllPoints()
                a.root:SetScale(1)
                a.root:SetPoint("TOPLEFT", main, "TOPLEFT", p[1], p[2])
                setLevels(a, base + (#keys - i + 1) * 8)     -- first in the list = on top
                local named = DB.names and spot ~= "buff"
                a.c.text:SetShown(named); a.c.plate:SetShown(named)
                a.c.plate:SetSize(p[3] + 2, 16); a.c.text:SetWidth(p[3])
                -- Classic style: the gold frame belongs to the icon, so it hides with it
                if not rawget(a.c, "gold") then a.c.gold = goldFrame(a.c, 4) end
                a.c.gold:SetShown(classic())
                a.c.gold:SetFrameLevel(a.c:GetFrameLevel() + 2)
                -- proc glow on the big icon itself: lit = press it. It lives inside the
                -- icon's gates, so it shows and hides exactly with the alert.
                local gl = rawget(a.c, "glowF")
                if not gl then
                    gl = CreateFrame("Frame", nil, a.c)
                    gl:SetPoint("CENTER")
                    gl.t = gl:CreateTexture(nil, "OVERLAY", nil, 7)
                    gl.t:SetAllPoints(); gl.t:SetTexture(MEDIA .. "ProcGlow.tga"); gl.t:SetBlendMode("ADD")
                    if a.danger then gl.t:SetVertexColor(1, 0.25, 0.2) else gl.t:SetVertexColor(1, 0.82, 0.25) end
                    local ga = gl:CreateAnimationGroup()
                    ga:SetLooping("BOUNCE")
                    local f = ga:CreateAnimation("Alpha")
                    f:SetFromAlpha(1); f:SetToAlpha(0.4); f:SetDuration(0.5)
                    ga:Play()
                    a.c.glowF = gl
                end
                gl:SetSize(p[3] / 0.64, p[3] / 0.64)        -- the icon fills the middle 64% of the art
                gl:SetFrameLevel(a.c:GetFrameLevel() + 3)
                gl:SetShown(DB.glow ~= false)
                if DRU.restLabel then DRU.restLabel(a) end
                if not DB.off[key] then a.root:Show() end
            end
        end
    end
    -- range tint + mob count sit on top of the big icon
    ring:ClearAllPoints()
    ring:SetPoint("TOPLEFT", main, "TOPLEFT", pos.next[1], pos.next[2])
    ring:SetSize(M, M)
    ring:SetFrameLevel(base + 200)
    ring:Show()
    return W, pad + B + g + M + pad + (DB.names and 18 or 0)
end

local function layout()
    -- Secure helper buttons are anchored to this HUD. Their anchor cannot be
    -- resized/repositioned by addon code during combat, including form changes.
    if InCombatLockdown() then DRU.layoutPending = true; return end
    DRU.layoutPending = nil
    local width = BAR_W + 12
    local y = 0
    if CLASS == "DRUID" then
        local id = plain(GetShapeshiftFormID and GetShapeshiftFormID(), nil)
        ctx.form = DRU.FORM[id or 0] or "caster"
        DRU.layoutForm = ctx.form
    end
    DRU.caster = CLASS == "WARLOCK" or CLASS == "PRIEST" or CLASS == "MAGE" or (CLASS == "DRUID" and ctx.form ~= "bear" and ctx.form ~= "cat")
    DRU.lux = DB.lux ~= false and DB.stack ~= false and SPOT[CLASS] ~= nil
    for _, a in ipairs(ALERTS) do if not a.root then makeSlot(a) end end
    if DRU.partnerPlace then DRU.partnerPlace(nil) end
    if DRU.lux and DRU.layoutCaster then
        DRU.layoutCaster()
        if DRU.suiteLayout then DRU.suiteLayout() end   -- the partner's layout file: the group around the partner's button
        if DRU.partnerApply then DRU.partnerApply() end
        return
    end
    if DRU.hideCaster then DRU.hideCaster() end
    ring:Hide()
    for _, f in pairs(slotBG) do f:Hide() end
    if DB.stack ~= false and SPOT[CLASS] then
        width, y = layoutStack()
    else
        -- row mode: every alert gets its own spot
        local rows = { {}, {} }
        for _, a in ipairs(ALERTS) do
            a.inSpot = true
            a.root:SetSize(SIZE[a.row], SIZE[a.row])
            a.c.text:Show(); a.c.plate:Hide()
            if DB.off[a.key] then a.root:Hide() else a.root:Show(); table.insert(rows[a.row], a) end
        end
        for r = 1, 2 do width = math.max(width, #rows[r] * (SIZE[r] + GAP) - GAP) end
        for r = 1, 2 do
            local list = rows[r]
            local rowW = #list * (SIZE[r] + GAP) - GAP
            for i, a in ipairs(list) do
                a.root:ClearAllPoints()
                a.root:SetPoint("TOPLEFT", main, "TOPLEFT", (width - rowW) / 2 + (i - 1) * (SIZE[r] + GAP), -y)
            end
            if #list > 0 then y = y + SIZE[r] + 26 end
        end
    end
    -- bars: same width as the icon block, stacked tight under it (shared 1px lines)
    applyStyle()
    local gb = classic() and 9 or 1            -- gap between bars (gold frames need room)
    local bp = classic() and 5 or 0            -- bars sit this far inside the block edges
    blockW = ((DB.stack ~= false and SPOT[CLASS]) and width or BAR_W) - 2 * bp
    local x = (width - blockW) / 2
    local top = y
    y = y + (classic() and 6 or 1)
    -- new warlock look: DoT timer row right under the big icons (like a cooldown row)
    if DRU.lux and DRU.dotRow then y = DRU.dotRow(x, y) end
    local rh = DRU.lux and 20 or 18             -- mana bar height
    rageBar:SetHeight(rh)
    for _, b in ipairs({ healthBar, rageBar, threatBar, swingBar }) do b:SetWidth(blockW) end
    advice:SetWidth(blockW)
    healthBar:ClearAllPoints(); healthBar:SetPoint("TOPLEFT", main, "TOPLEFT", x, -y)
    rageBar:ClearAllPoints(); rageBar:SetPoint("TOPLEFT", healthBar, "BOTTOMLEFT", 0, -gb)
    advice:ClearAllPoints(); advice:SetPoint("TOP", rageBar, "BOTTOM", 0, -2)
    advice:SetShown(DB.advice and true or false)
    local spendAt = POWER == MANA and DB.lowMana or DB.dumpAt
    rageBar.tick:SetSize(2, 18)
    rageBar.tick:ClearAllPoints(); rageBar.tick:SetPoint("CENTER", rageBar, "LEFT", blockW * spendAt / 100, 0)
    rageBar.tick:SetShown(POWER == MANA or (POWER == RAGE and CLASS ~= "DRUID") or (CLASS == "DRUID" and POWER == RAGE))
    if POWER == MANA then
        setText(advice.low, "Low mana")
        setText(advice.mid, ""); setText(advice.high, "")
    else
        setText(advice.low, "Building rage")
        setText(advice.mid, "Keep 10 for Shield Block")
    end
    if CLASS then
        local cc = (C_ClassColor and C_ClassColor.GetClassColor and C_ClassColor.GetClassColor(CLASS))
            or (RAID_CLASS_COLORS and RAID_CLASS_COLORS[CLASS])
        -- health stays classic green (easy to read), not class color
    end
    y = y + 28 + gb + rh + (DB.advice and 18 or 0)
    -- Caster look (warlock): cast bar right under mana, then one row of DoT timers +
    -- cooldowns. No threat / swing bars (the aggro dots on nameplates cover threat).
    local known = {}
    if DRU.casterLayout then y = DRU.casterLayout(x, y, gb) end
    -- Important buttons: one centered row right under health + rage (only ones you know)
    for _, f in pairs(cdIcons) do f:Hide() end
    if not DB.off.cooldowns then
        for _, name in ipairs(CD_SPELLS) do
            if spell[name] then
                cdIcons[name] = cdIcons[name] or makeCD(name)
                cdIcons[name].icon:SetTexture(C_Spell.GetSpellTexture(spell[name]) or DEFAULT_ICON)
                table.insert(known, cdIcons[name])
            end
        end
    end
    if #known > 0 then
        local n, cg = #known, DRU.lux and 1 or 2
        local cs = math.min(DRU.lux and 36 or 44, math.floor((blockW - (n - 1) * cg) / n))
        local cx = (width - (n * cs + (n - 1) * cg)) / 2
        y = y + (classic() and 7 or 3)
        for i, f in ipairs(known) do
            f:SetSize(cs, cs)
            f.glow:SetSize(cs / 0.64, cs / 0.64)          -- the icon fills the middle 64% of the glow art
            f:ClearAllPoints()
            f:SetPoint("TOPLEFT", main, "TOPLEFT", cx + (i - 1) * (cs + cg), -y)
            f:Show()
        end
        y = y + cs
    end
    if DRU.lux and DRU.castBottom then y = DRU.castBottom(x, y + 4) end
    -- threat + swing go under the buttons: when they hide, nothing empty is left in the middle
    threatBar:ClearAllPoints(); threatBar:SetPoint("TOPLEFT", main, "TOPLEFT", x, -(y + gb))
    swingBar:ClearAllPoints(); swingBar:SetPoint("TOPLEFT", threatBar, "BOTTOMLEFT", 0, -gb)
    if DRU.caster then
        threatBar:Hide(); swingBar:Hide()
        y = y + (classic() and 8 or 3)
    else
        threatBar:Show()
        y = y + gb + 10 + gb + 10 + (classic() and 8 or 3)
    end
    panel:ClearAllPoints()
    panel:SetPoint("TOPLEFT", main, "TOPLEFT", x, -top)
    panel:SetSize(blockW, y - top)
    if layoutExtras then y = layoutExtras(width, x, y) end   -- your cast bar + target frame
    info:Hide()
    main:SetSize(width, y + 2)
    main:SetScale(DB.scale)
    main:ClearAllPoints()
    main:SetPoint(DB.point[1], UIParent, DB.point[2], DB.point[3], DB.point[4])
    main:EnableMouse(not DB.locked)
    main:EnableMouseWheel(not DB.locked)
    main.bg:SetShown(not DB.locked)
    if DBagsAlertsState.placeClickers then DBagsAlertsState.placeClickers() end   -- right-click menus follow
    if DRU.partnerApply then DRU.partnerApply() end
end

    -- Between-pull cues: out of combat the HUD is dimmed, so these ignore that and show a word.
    DRU.REST_CUES = { rest = true, petrest = true, noshards = true, mkstone = true }
    DRU.icons.Eat = DRU.icons.Eat or "Interface\\Icons\\INV_Misc_Food_15"
    -- Between pulls the cues are flat rows under the mana bar, in the same look as the
    -- bars: dark back, 1px black edge, icon on the left, gold word, white hint on the right.
    -- Each row is a click button (out of combat only, one click = one cast, like a hotbar).
    DRU.REST_ORDER = { "rest", "petrest", "noshards", "mkstone" }
    DRU.REST_HINT = { EAT = "Click to eat", ["LIFE TAP"] = "Click: health into mana",
                      ["HEAL PET"] = "Click: Health Funnel", ["0 SHARDS"] = "Drain Soul your next kill",
                      ["MAKE STONE"] = "Click to make one", ["NO FOOD"] = "Buy food or cook" }
    do
        local ROW_H, ROW_GAP = 26, 4
        local rows = {}
        local function row(i)
            if rows[i] then return rows[i] end
            local b = CreateFrame("Button", "DBagsAlertsRestRow" .. i, UIParent, "SecureActionButtonTemplate")
            b:RegisterForClicks("AnyUp", "AnyDown")
            b:Hide()
            b.bg = b:CreateTexture(nil, "BACKGROUND")
            b.bg:SetAllPoints(); b.bg:SetColorTexture(0.06, 0.06, 0.07, 0.85)
            addBorder(b, 0, 0, 0, 1, 1)
            b.icon = b:CreateTexture(nil, "ARTWORK")
            b.icon:SetPoint("TOPLEFT", 1, -1); b.icon:SetPoint("BOTTOMLEFT", 1, 1)
            b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            b.word = b:CreateFontString(nil, "OVERLAY")
            styleText(b.word, 14, 1, 0.82, 0)
            b.word:SetPoint("LEFT", b.icon, "RIGHT", 8, 0); b.word:SetWordWrap(false)
            b.hint = b:CreateFontString(nil, "OVERLAY")
            styleText(b.hint, 12, 0.9, 0.9, 0.9)
            b.hint:SetPoint("RIGHT", b, "RIGHT", -8, 0); b.hint:SetWordWrap(false)
            b.hover = b:CreateTexture(nil, "HIGHLIGHT")
            b.hover:SetAllPoints(); b.hover:SetColorTexture(1, 1, 1, 0.08)
            rows[i] = b
            return b
        end
        -- any food in your bags (an item whose use is "Food" or "Food & Drink")
        local function food()
            if not (C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerItemInfo) then return nil end
            local getSpell = C_Item and C_Item.GetItemSpell or GetItemSpell
            if not getSpell then return nil end
            for bag = 0, 4 do
                local okN, n = pcall(C_Container.GetContainerNumSlots, bag)
                for slot = 1, (okN and type(n) == "number" and n or 0) do
                    local ok, info = pcall(C_Container.GetContainerItemInfo, bag, slot)
                    if ok and type(info) == "table" and not sectable(info) and info.itemID and not secret(info.itemID) then
                        local okS, sp = pcall(getSpell, info.itemID)
                        if okS and type(sp) == "string" and not secret(sp)
                           and (sp == "Food" or sp == "Food & Drink" or sp == "Refreshment") then
                            return info.itemID, info.iconFileID
                        end
                    end
                end
            end
        end
        -- what a click does for each cue: spell or item (nil = nothing to click)
        local function action(key, word)
            if key == "rest" and word == "EAT" then
                local id, icon = food()
                if id then return "item", "item:" .. id, icon end
                return nil, nil, nil, "NO FOOD"
            elseif key == "rest" then return "spell", spell["Life Tap"]
            elseif key == "petrest" then return "spell", spell["Health Funnel"]
            elseif key == "mkstone" then return "spell", spell["Create Healthstone"]
            end
        end
        local function tip(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(self.word:GetText() or "", 1, 0.82, 0)
            GameTooltip:AddLine(self.hint:GetText() or "", 1, 1, 1)
            GameTooltip:Show()
        end
        local shownKeys = {}
        -- called every tick from update(): one row per lit cue, top-down, no gaps
        function DRU.restStack(byKey)
            if InCombatLockdown() then return end          -- click buttons: only change them out of combat
            local main = DBagsAlertsState.main
            local ps = DRU.restPS or 1
            local x, y0 = DRU.restPad or 0, DRU.restY
            local w = DRU.restW or BAR_W
            local n = 0
            for _, key in ipairs(DRU.REST_ORDER) do
                local a = byKey[key]
                local st = a and a.st
                if a and st and st.ok and st.n == 0 and a.rootA == 1 and not DB.off[key] then
                    n = n + 1
                    local b = row(n)
                    local word = a.restWord or a.label
                    local kind, what, icon, swap = action(key, word)
                    if swap then word = swap end
                    local sig = key .. word .. tostring(what) .. ps .. w .. tostring(y0) .. (DB.scale or 1)
                    if shownKeys[n] ~= sig then
                        shownKeys[n] = sig
                        b:SetScale((DB.scale or 1) * ps)
                        b:SetSize(w, ROW_H)
                        b.icon:SetWidth(ROW_H - 2)
                        b:ClearAllPoints()
                        if y0 then
                            b:SetPoint("TOPLEFT", main, "TOPLEFT", x / ps, -(y0 + (n - 1) * (ROW_H + ROW_GAP) * ps) / ps)
                        else
                            b:SetPoint("TOPLEFT", main, "BOTTOMLEFT", 0, -4 - (n - 1) * (ROW_H + ROW_GAP))
                        end
                        b:SetAttribute("type", kind)
                        b:SetAttribute("spell", kind == "spell" and what or nil)
                        b:SetAttribute("item", kind == "item" and what or nil)
                        local tex = icon or a.c.icon:GetTexture()
                        if word == "NO FOOD" then tex = DRU.icons.Eat end
                        b.icon:SetTexture(tex)
                        b.word:SetText(word)
                        b.hint:SetText(DRU.REST_HINT[word] or "")
                        b:SetScript("OnEnter", kind and tip or nil)
                        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
                        if RegisterStateDriver then
                            RegisterStateDriver(b, "visibility", "[combat][mounted][dead] hide; show")
                        else
                            b:Show()
                        end
                    end
                end
            end
            for i = n + 1, #rows do
                if shownKeys[i] then
                    shownKeys[i] = nil
                    if UnregisterStateDriver then UnregisterStateDriver(rows[i], "visibility") end
                    rows[i]:Hide()
                end
            end
        end
        DRU.restRows = rows; DBagsAlertsState.restRows = rows
    end
    DRU.REST_CUES = DRU.REST_CUES or {}
    function DRU.restLabel(a)
        if not DRU.REST_CUES[a.key] then return end
        a.c:Hide()                                  -- the row below the bars shows it instead
    end
    function DRU.restSize(a, words) a.restWord = words end
    -- /bb why: what each between-pull check sees right now
    function DRU.restWhy(say)
        local function pct(u)
            local h, m = UnitHealth(u), UnitHealthMax(u)
            if secret(h) or secret(m) or not m or m == 0 then return "?" end
            return math.floor(h / m * 100 + 0.5) .. "%"
        end
        local mp, mm = UnitPower("player", 0), UnitPowerMax("player", 0)
        local mana = (not secret(mp) and not secret(mm) and mm and mm > 0) and (math.floor(mp / mm * 100 + 0.5) .. "%") or "?"
        say("combat=%s mounted=%s eating=%s health=%s mana=%s pet=%s shards=%s",
            tostring(ctx.combat), tostring(IsMounted()), tostring(DRU.eating()), pct("player"), mana,
            DRU.havePet() and pct("pet") or "none", tostring((DRU.bags())))
        say("knows: Life Tap=%s Health Funnel=%s Drain Soul=%s Create Healthstone=%s",
            tostring(spell["Life Tap"] ~= nil), tostring(spell["Health Funnel"] ~= nil),
            tostring(spell["Drain Soul"] ~= nil), tostring(spell["Create Healthstone"] ~= nil))
        for _, a in ipairs(ALERTS) do
            if DRU.REST_CUES[a.key] then
                local st = a.st
                say("  %s: %s%s", a.label, (st and st.ok) and "SHOWING" or "hidden", DB.off[a.key] and " (turned off)" or "")
            end
        end
    end

local function setIcon(a, name, label)
    name = name or a.icon
    if a.iconName ~= name then
        a.iconName = name
        local id = spell[name]
        local tex = id and C_Spell.GetSpellTexture(id) or DRU.icons[name]
        a.c.icon:SetTexture(tex or (CLASS == "WARLOCK" and "Interface\\Icons\\INV_Misc_QuestionMark") or FALLBACK_ICON[a.key] or DEFAULT_ICON)
    end
    local words = (DRU.lux and a.hudSpot == "next") and
        ((a.key == "sunder" and label) or (a.key == "trance" and "Free Shadow Bolt") or name) or (label or a.label)
    local other = DBagsAlertsLocale
    if other and other.Active() and type(words) == "string" and not secret(words) then
        words = other.Cue(words, name, spell[name])
    end
    setText(a.c.text, words)
    if DRU.REST_CUES[a.key] then DRU.restSize(a, words) end
end

local function safeAlpha(f, v)
    if not pcall(f.SetAlpha, f, v) then f:SetAlpha(1) end
end
-- the same readers for HealFrames.lua (healing icons on the group frames)
DRU.healKit = { spell = spell, need = need, needAlpha = needAlpha, ready = ready, usable = usable,
    aura = DRU.kit.aura, durationOf = durationOf, proc = function(...) return DRU.proc(...) end }

-- Says a danger alert out loud with the game's text-to-speech. Returns true when it was spoken.
-- The game changed how SpeakText is called between versions, so both ways are tried.
function DRU.speak(text)
    local V = C_VoiceChat
    if type(text) ~= "string" or secret(text) or not (V and V.SpeakText) then return false end
    text = text:lower():gsub("%f[%a]hp%f[%A]", "health")
    local id = 0
    if V.GetTtsVoices then
        local ok, voices = pcall(V.GetTtsVoices)
        if ok and type(voices) == "table" and voices[1] and type(voices[1].voiceID) == "number" then
            id = voices[1].voiceID
        end
    end
    local dest = Enum and Enum.VoiceTtsDestination and Enum.VoiceTtsDestination.LocalPlayback
    if dest ~= nil and pcall(V.SpeakText, id, text, dest, 0, 100) then return true end
    return (pcall(V.SpeakText, id, text, 0, 100))
end
local testUntil, soundAt, lit = 0, 0, {}

-- alpha from a yes/no that may be secret (never inspected when secret)
local function boolAlpha(f, v, yes, no)
    if secret(v) then
        local ok, a = pcall(C_CurveUtil.EvaluateColorValueFromBoolean, v, yes, no)
        if ok then safeAlpha(f, a) else f:SetAlpha(yes) end
    else
        f:SetAlpha(v and yes or no)
    end
end

local function updateCD(f)
    local id = spell[f.name]
    if not id then return end
    local ok, c = pcall(C_Spell.GetSpellCooldown, id)
    if ok and type(c) == "table" and not sectable(c) then
        if secret(c.startTime) or secret(c.duration) then
            local okD, d = pcall(C_Spell.GetSpellCooldownDuration, id)
            if okD and d and f.cd.SetCooldownFromDurationObject then
                pcall(f.cd.SetCooldownFromDurationObject, f.cd, d)
            end
        elseif (c.duration or 0) > 1.5 then
            f.cd:SetCooldown(c.startTime, c.duration, plain(c.modRate, 1) or 1)
        else
            f.cd:Clear()
        end
    end
    -- ready = full color; on cooldown = gray + faded; coming off cooldown = pop
    local r = ready(f.name)
    if r == true then
        if f.state == "cd" then pcall(f.pop.Play, f.pop) end
        if f.state ~= "ready" then f.state = "ready"; f.icon:SetDesaturated(false); f.alphaT = 1 end
    elseif r == false then
        if f.state ~= "cd" then f.state = "cd"; f.icon:SetDesaturated(true); f.alphaT = 0.5 end
    else
        f.alphaT = 1                                     -- locked: the sweep still shows the cooldown
    end
    local okU, u = pcall(C_Spell.IsSpellUsable, id)
    if okU then boolAlpha(f.dim, u, 0, 1) end
end

-- Fade the button row toward its target alpha (called every frame; 7 icons, cheap).
local function fadeCDs(dt)
    local k = math.min(1, (dt or 0.016) * 10)
    for _, f in pairs(cdIcons) do
        if f:IsShown() then
            local a, t = f:GetAlpha() or 1, f.alphaT or 1
            if math.abs(t - a) > 0.01 then f:SetAlpha(a + (t - a) * k) end
        end
    end
end

-- Show region f only while your power % is in [lo, hi). Works when power is secret
-- (a Step curve turns the percent into 0 or 1 and that becomes the alpha).
local function bandAlpha(f, lo, hi)
    local r, m = UnitPower("player", POWER), UnitPowerMax("player", POWER)
    if not secret(r) and not secret(m) then
        local p = (m and m > 0) and r / m * 100 or 0
        f:SetAlpha((p >= lo and p < hi) and 1 or 0)
        return
    end
    if not UnitPowerPercent then f:SetAlpha(0) return end
    local key = "band" .. lo .. "_" .. hi
    local cv = curves[key]
    if cv == nil then
        local ok, c = pcall(function()
            local x = C_CurveUtil.CreateCurve()
            x:SetType(Enum.LuaCurveType.Step)
            x:AddPoint(0, lo <= 0 and 1 or 0)
            if lo > 0 then x:AddPoint(lo / 100, 1) end
            if hi <= 100 then x:AddPoint(hi / 100, 0) end
            return x
        end)
        cv = ok and c or false
        curves[key] = cv
    end
    if not cv then f:SetAlpha(0) return end
    local ok, a = pcall(UnitPowerPercent, "player", POWER, false, cv)
    if ok then safeAlpha(f, a) else f:SetAlpha(0) end
end

-- "Am I tanking hard right now?" Counts the hits you took (UNIT_COMBAT on you
-- stays readable in combat), plus how many mobs are on you and whether it's an elite.
local hitTimes = {}
local function onUnitCombat(unit, action)
    if unit ~= "player" then return end
    if not secret(action) and (action == "HEAL" or action == "ENERGIZE") then return end
    table.insert(hitTimes, GetTime())
    if #hitTimes > 40 then table.remove(hitTimes, 1) end
end
local function hitsIn(sec)
    local n, now = 0, GetTime()
    for i = #hitTimes, 1, -1 do
        if now - hitTimes[i] <= sec then n = n + 1 else break end
    end
    return n
end
tankingHard = function()
    if not ctx.combat then return false end
    local h = hitsIn(4)
    return h >= 4 or (ctx.enemies or 0) >= 3 or (ctx.elite and h >= 2) or false
end

-- Where the "spend rage" line is right now: higher while you're tanking hard.
spendLine = function()
    -- Fury: Heroic Strike only above 65 rage (Icy Veins + Wowhead Forever fury rotation)
    if DRU.warDps() then return DB.dumpFury or 65 end
    if tankingHard() then return math.max(DB.dumpAt, DB.dumpTank or 90) end
    return DB.dumpAt
end

local function updateAdvice()
    local show = ctx.combat or GetTime() < testUntil
    advice:SetAlpha(show and 1 or 0)
    if not show then return end
    if POWER ~= RAGE and POWER ~= MANA or (CLASS == "DRUID" and POWER == RAGE) then
        advice:SetAlpha(0) return                     -- rage tips are warrior words
    end
    if POWER == MANA then
        bandAlpha(advice.low, 0, DB.lowMana)
        return
    end
    local hard = tankingHard()
    local line = spendLine()
    local cleave = (ctx.enemies or 0) >= 2 and spell["Cleave"]
    local many = (ctx.enemies or 0) >= 3

    -- Pick the plain sentence for the middle zone. Only readable facts decide the words;
    -- the rage amount (maybe secret) only decides which zone's sentence you see.
    local mid = "Keep 10 for Shield Block"
    if DRU.warDps() then
        hard = false
        mid = spell["Bloodthirst"] and "Keep 30 for Bloodthirst" or "Keep rage for your attacks"
    end
    if hard then
        local blockNow = spell["Shield Block"] and ready("Shield Block") == true and timeLeft("Shield Block") <= 0.3
        local clapNow = many and spell["Thunder Clap"] and ready("Thunder Clap") == true and timeLeft("Thunder Clap") <= 1
        local demoNow = (many or ctx.elite) and spell["Demoralizing Shout"] and timeLeft("Demoralizing Shout") <= durationOf("Demoralizing Shout") * 0.3
        if blockNow then mid = "Shield Block now"
        elseif clapNow then mid = "Thunder Clap the pack"
        elseif demoNow then mid = "Demo Shout now"
        else mid = "Save rage for Shield Block" end
        setText(advice.low, "Building rage")
        setText(advice.high, cleave and "Spend: Cleave" or "Spend: Heroic Strike")
    else
        setText(advice.low, "Building rage")
        setText(advice.high, cleave and "Spend: Cleave" or "Spend: Heroic Strike")
    end
    setText(advice.mid, mid)
    if hard then advice.mid:SetTextColor(1, 0.62, 0.3) else advice.mid:SetTextColor(0.85, 0.85, 0.88) end
    bandAlpha(advice.low, 0, 10)
    bandAlpha(advice.mid, 10, line)
    bandAlpha(advice.highGate, line, 1000)
    if not advice.highAnim:IsPlaying() then advice.highAnim:Play() end
    rageBar.tick:ClearAllPoints()
    rageBar.tick:SetPoint("CENTER", rageBar, "LEFT", blockW * line / 100, 0)
end

-- Rage bar: red normally, gold once you are past the "spend" line.
local function colorRage()
    if POWER == MANA then rageBar:SetStatusBarColor(0.2, DRU.lux and 0.42 or 0.45, DRU.lux and 0.78 or 1) return end
    if POWER == DRU.ENERGY then rageBar:SetStatusBarColor(1, 0.85, 0.1) return end   -- energy: yellow
    local line = spendLine()
    local r, m = UnitPower("player", RAGE), UnitPowerMax("player", RAGE)
    if not secret(r) and not secret(m) then
        if m and m > 0 and r / m * 100 >= line then rageBar:SetStatusBarColor(1, 0.72, 0.1)
        else rageBar:SetStatusBarColor(0.85, 0.12, 0.12) end
        return
    end
    if not UnitPowerPercent then return end
    local key = "rc" .. line
    local set = curves[key]
    if set == nil then
        local ok, c = pcall(function()
            local function ch(lowV, highV)
                local x = C_CurveUtil.CreateCurve()
                x:SetType(Enum.LuaCurveType.Step)
                x:AddPoint(0, lowV); x:AddPoint(line / 100, highV)
                return x
            end
            return { ch(0.85, 1), ch(0.12, 0.72), ch(0.12, 0.1) }
        end)
        set = ok and c or false
        curves[key] = set
    end
    if not set then return end
    local okR, rr = pcall(UnitPowerPercent, "player", RAGE, false, set[1])
    local okG, gg = pcall(UnitPowerPercent, "player", RAGE, false, set[2])
    local okB, bb = pcall(UnitPowerPercent, "player", RAGE, false, set[3])
    if okR and okG and okB then pcall(rageBar.SetStatusBarColor, rageBar, rr, gg, bb) end
end

-- Smooth bars: the game animates between values itself (same as MiniResourceDisplay /
-- Better Personal Resource Display). Bars update only when the game says the value changed.
local SMOOTH = Enum and Enum.StatusBarInterpolation and Enum.StatusBarInterpolation.ExponentialEaseOut
local function setBar(bar, v)
    if SMOOTH then
        if not pcall(bar.SetValue, bar, v, SMOOTH) then pcall(bar.SetValue, bar, v) end
    else
        pcall(bar.SetValue, bar, v)
    end
end

local cdAt = 0
local function updateHealth()
    -- Health: bar + percent text. Widgets accept secret numbers; we never compare them.
    pcall(healthBar.SetMinMaxValues, healthBar, 0, UnitHealthMax("player"))
    setBar(healthBar, UnitHealth("player"))
    local h, m = UnitHealth("player"), UnitHealthMax("player")
    if not secret(h) and not secret(m) and m and m > 0 then
        healthBar.text:SetFormattedText("%d%%", h / m * 100 + 0.5)
    elseif UnitHealthPercent and CurveConstants and CurveConstants.ScaleTo100 then
        local okP, pct = pcall(UnitHealthPercent, "player", false, CurveConstants.ScaleTo100)
        if okP then pcall(healthBar.text.SetFormattedText, healthBar.text, "%.0f%%", pct) end
    end
    updateHealthColor(h, m, setBar)
end

local function updatePower()
    -- Rage (warrior) or mana (paladin)
    pcall(rageBar.SetMinMaxValues, rageBar, 0, UnitPowerMax("player", POWER))
    setBar(rageBar, UnitPower("player", POWER))
    if POWER == DRU.ENERGY then      -- cat: energy and combo points
        pcall(rageBar.text.SetFormattedText, rageBar.text, "%d    %d CP", UnitPower("player", POWER), UnitPower("player", DRU.COMBO))
    else
        pcall(rageBar.text.SetFormattedText, rageBar.text, "%d", UnitPower("player", POWER))
    end
    colorRage()
    updateAdvice()
end

local function updateThreat()
    -- Threat on your target. Always shown so the panel never jumps; dim without a target.
    threatBar:SetAlpha((ctx.hostile and not DRU.caster) and 1 or 0)   -- no enemy target: nothing to show
    if ctx.hostile then
        local isTanking, _, scaled = UnitDetailedThreatSituation("player", "target")
        if scaled then
            setBar(threatBar, scaled)
            setBar(threatBar.red, scaled)
            pcall(threatBar.text.SetFormattedText, threatBar.text, "%.0f%%", scaled)
        else
            threatBar:SetValue(0); threatBar.red:SetValue(0); threatBar.text:SetText("")
        end
        if not secret(isTanking) and isTanking == nil then
            threatBar.red:SetAlpha(1)
            threatBar.ok:SetAlpha(0); threatBar.bad:SetAlpha(ctx.combat and 1 or 0)
            if not ctx.combat then threatBar.ok:SetAlpha(0) end
        else
            boolAlpha(threatBar.red, isTanking, 0, 1)   -- red layer hides while you tank
            boolAlpha(threatBar.ok, isTanking, 1, 0)
            boolAlpha(threatBar.bad, isTanking, 0, 1)
        end
    else
        threatBar:SetValue(0); threatBar.red:SetValue(0); threatBar.red:SetAlpha(1)
        threatBar.text:SetText(""); threatBar.ok:SetAlpha(0); threatBar.bad:SetAlpha(0)
    end
end

-- Pieces the slow tick still refreshes (timers that have no event of their own).
local function updateBars()
    local now = GetTime()
    if now - cdAt >= 0.25 then      -- cooldown icons: 4x a second is plenty
        cdAt = now
        for _, f in pairs(cdIcons) do if f:IsShown() then updateCD(f) end end
    end
    colorRage()       -- the spend line moves when heavy hits start/stop
    updateAdvice()
end

-- Which bars need a refresh, set by events and handled once per frame at most.
local barsDirty = { health = true, power = true, threat = true }

-- (range code in its own block: Lua allows only 200 top-level locals)
local updateRange, findNearSpell
do
-- Range ring. Melee = a known melee spell in range. "A few steps away" = a known
-- harmful spell with about 10 yd range (Judgement, Hammer of Justice, Intimidating
-- Shout...), found from the spellbook's own range numbers.
local MELEE = { WARRIOR = { "Sunder Armor", "Heroic Strike", "Hamstring", "Rend" },
                PALADIN = { "Holy Strike", "Crusader Strike" } }
local nearSpell
findNearSpell = function()
    nearSpell = nil
    if not (C_Spell.GetSpellInfo and C_Spell.IsSpellHarmful) then return end
    local best
    for name, id in pairs(spell) do
        local ok, info = pcall(C_Spell.GetSpellInfo, id)
        if ok and type(info) == "table" and not sectable(info) then
            local mn, mx = plain(info.minRange, 99), plain(info.maxRange, 0)
            local okH, harm = pcall(C_Spell.IsSpellHarmful, id)
            if okH and plain(harm, false) and mn == 0 and mx >= 8 and mx <= 15 and (not best or mx < best) then
                best, nearSpell = mx, name
            end
        end
    end
end
-- Three checks, because one alone lied in game (green at 30+ yards):
--  bar  = your action button for that spell (the same red tint Blizzard's bars use)
--  book = C_Spell.IsSpellInRange
--  near = CheckInteractDistance 3 (about 10 yd; only works out of combat)
local function show(v)
    if v == nil then return "nil" end
    if secret(v) then return "secret" end
    return tostring(v)
end
local function barRange(id)
    local AB = C_ActionBar
    if not (AB and AB.FindSpellActionButtons) then return nil end
    local ok, slots = pcall(AB.FindSpellActionButtons, id)
    if not ok or type(slots) ~= "table" or sectable(slots) then return nil end
    local fn = AB.IsActionInRange or _G.IsActionInRange
    if not fn then return nil end
    for _, slot in ipairs(slots) do
        local okR, r = pcall(fn, slot, "target")
        if okR and r ~= nil then return r end
    end
    return nil
end
local function closeCheck()
    if InCombatLockdown() or not CheckInteractDistance then return nil end
    local ok, r = pcall(CheckInteractDistance, "target", 3)
    if ok and not secret(r) then return r and true or false end
    return nil
end
local dbgAt = 0
local function rangeOf(name, isMelee)
    local id = name and spell[name]
    if not id then return nil end
    local okB, book = pcall(C_Spell.IsSpellInRange, id, "target")
    if not okB then book = nil end
    local bar = barRange(id)
    local close
    if isMelee then close = closeCheck() end
    if isMelee and GetTime() - dbgAt > 1 then      -- for "check logs": what each check said
        dbgAt = GetTime()
        DB.rangeDebug = { spell = name, id = id, book = show(book), bar = show(bar), close = show(close) }
    end
    local r = bar
    if r == nil then r = book end
    -- out of combat the 10 yd check is plain and trustworthy: farther than 10 yd is never melee
    if close == false and (r == nil or secret(r) or r == true) then r = false end
    return r
end
DRU.rangeOf = rangeOf      -- also used by the ATTACK! reminder
local ringState
-- Color every icon in the big-icon stack (only one is ever visible).
local function tintNext(g, b)
    local keys = SPOT[CLASS] and SPOT[CLASS].next
    if not keys then return end
    for _, a in ipairs(ALERTS) do
        for _, k in ipairs(keys) do
            if a.key == k and a.c then pcall(a.c.icon.SetVertexColor, a.c.icon, 1, g, b) end
        end
    end
end
local function setRing(state)     -- "in", "near", "far"
    if ringState == state then return end
    ringState = state
    if state == "far" then tintNext(0.25, 0.25)
    elseif state == "near" then tintNext(0.75, 0.4)
    else tintNext(1, 1) end
end
-- AGGRO dots: one over EVERY enemy nameplate that is in a fight, plus one on our
-- target frame when your target has no nameplate. Threat status on that mob:
--   3 = it's on you, solid  -> green
--   2 = it's on you, but someone is about to take it -> yellow
--   0/1 or not on its list while it fights -> red (it's NOT hitting you)
-- If the game locks the status number in combat, step curves turn it into alphas
-- without reading it; if even that isn't allowed, it falls back to green/red.
local function newDot()
    local d = CreateFrame("Frame", nil, UIParent)
    d:SetSize(24, 24)
    d:SetFrameStrata("HIGH")
    d:Hide()
    local function tex(r, g, b)
        local t = d:CreateTexture(nil, "OVERLAY")
        t:SetAllPoints(); t:SetTexture(MEDIA .. "Dot.tga"); t:SetAlpha(0)   -- our own dot art
        t:SetVertexColor(r, g, b)
        return t
    end
    d.g = tex(0.2, 1, 0.2)
    d.o = tex(1, 0.85, 0.1)       -- yellow: about to lose aggro
    d.r = tex(1, 0.15, 0.15)
    return d
end
local dot = newDot()              -- the target-frame dot (target without a nameplate)
DBagsAlertsState.dot = dot

local threatCurves
local function statusCurves()
    if threatCurves ~= nil then return threatCurves or nil end
    local ok, c = pcall(function()
        local function step(a0, a1, a2, a3)
            local cv = C_CurveUtil.CreateCurve()
            cv:SetType(Enum.LuaCurveType.Step)
            cv:AddPoint(0, a0); cv:AddPoint(1, a1); cv:AddPoint(2, a2); cv:AddPoint(3, a3)
            return cv
        end
        return { g = step(0, 0, 0, 1), o = step(0, 0, 1, 0), r = step(1, 1, 0, 0) }
    end)
    threatCurves = ok and c or false
    return ok and c or nil
end
local function setState(d, state)
    if state == d.state then return end
    d.state = state
    d.g:SetAlpha(state == "g" and 1 or 0)
    d.o:SetAlpha(state == "o" and 1 or 0)
    d.r:SetAlpha(state == "r" and 1 or 0)
end
-- Color dot d for unit. Returns false when that mob isn't fighting (no dot).
-- trustCombat: the mob's own "in combat" flag may be guessed from ours when locked
-- (only for your target - for every plate that would light up random mobs).
local function colorDot(d, unit, trustCombat)
    local s = UnitThreatSituation("player", unit)
    if not secret(s) then
        if s == nil then
            local tc = UnitAffectingCombat(unit)
            local fighting
            if secret(tc) then fighting = trustCombat and ctx.combat else fighting = tc end
            if not fighting then return false end
            setState(d, "r")
        elseif s >= 3 then setState(d, "g")
        elseif s == 2 then setState(d, "o")
        else setState(d, "r") end
        return true
    end
    d.state = nil                               -- locked number: never compared
    local cv = statusCurves()
    if cv and cv.g.Evaluate then
        local ok1, ag = pcall(cv.g.Evaluate, cv.g, s)
        local ok2, ao = pcall(cv.o.Evaluate, cv.o, s)
        local ok3, ar = pcall(cv.r.Evaluate, cv.r, s)
        if ok1 and ok2 and ok3 and pcall(d.g.SetAlpha, d.g, ag)
           and pcall(d.o.SetAlpha, d.o, ao) and pcall(d.r.SetAlpha, d.r, ar) then
            return true
        end
    end
    local isTanking = UnitDetailedThreatSituation("player", unit)   -- green / red only
    boolAlpha(d.g, isTanking, 1, 0); boolAlpha(d.r, isTanking, 0, 1); d.o:SetAlpha(0)
    return true
end
local function pin(d, anchor, onPlate)
    if d.anchor ~= anchor then
        d.anchor = anchor
        d:ClearAllPoints()
        local ok
        -- 24 up: the game's own debuff icons sit right on top of the nameplate, the dot goes over them
        if onPlate then ok = pcall(d.SetPoint, d, "BOTTOM", anchor, "TOP", 0, 24)
        else ok = pcall(d.SetPoint, d, "CENTER", anchor, "TOPRIGHT", -12, -12) end
        if not ok then d.anchor = nil return false end
    end
    d:Show()
    return true
end
local function plateOK(plate)
    return plate and not (plate.IsForbidden and plate:IsForbidden())
       and not (plate.IsVisible and not plate:IsVisible())
end

local pool, used = {}, {}       -- plate frame -> dot
DBagsAlertsState.dotPool = pool
local function plateUnit(p)
    return p.namePlateUnitToken or (p.UnitFrame and p.UnitFrame.unit)
end
local allOff = false
do
    local markers = {}
    local function draw(index, plate, name, gate)
        local marker = markers[index]
        if not plateOK(plate) or not gate.ok then
            if marker then marker:Hide() end
            return
        end
        if not marker then
            marker = CreateFrame("Frame", nil, UIParent)
            local size = index == 3 and 26 or 32
            marker:SetSize(size, size)
            marker:SetFrameStrata("HIGH")
            marker.inner = CreateFrame("Frame", nil, marker)
            marker.inner:SetAllPoints()
            marker.icon = marker.inner:CreateTexture(nil, "OVERLAY")
            marker.icon:SetAllPoints()
            markers[index] = marker
        end
        for i = gate.n + 1, 3 do gate[i] = 1 end
        marker:SetAlpha(gate[1])
        marker.inner:SetAlpha(gate[2])
        marker.icon:SetAlpha(gate[3])
        marker.icon:SetTexture(C_Spell.GetSpellTexture(spell[name]))
        if marker.anchor ~= plate then
            marker:ClearAllPoints()
            local ok = pcall(marker.SetPoint, marker, "BOTTOM", plate, "TOP", index == 3 and 34 or 0, 46)
            marker.anchor = ok and plate or nil
        end
        marker:SetShown(marker.anchor == plate)
    end

    DRU.updateRecoveryMarkers = function()
        local active = CLASS == "WARRIOR" and InCombatLockdown() and IsInGroup()
        local loose = DRU.recoveryPlate
        if loose and (not plateOK(loose) or plain(plateUnit(loose)) ~= DRU.recoveryUnit) then loose = nil end
        local taunt = ready("Taunt")
        local gate = {ok = active and loose ~= nil and not DB.off.taunt, n = 0}
        need(gate, taunt); need(gate, usable("Taunt"))
        draw(1, loose, "Taunt", gate)
        gate = {ok = active and loose ~= nil and not DB.off.mocking, n = 0}
        need(gate, taunt, true); need(gate, ready("Mocking Blow"))
        draw(2, loose, "Mocking Blow", gate)
        gate = {ok = active and loose ~= nil and not DB.off.rescueShout, n = 0}
        need(gate, taunt, true)
        need(gate, (DRU.shoutCount or 0) >= (DB.shoutMinimum or 3))
        need(gate, ready("Challenging Shout")); need(gate, usable("Challenging Shout"))
        draw(3, loose, "Challenging Shout", gate)
    end
end
updateRange = function()
    DRU.updateRecoveryMarkers()
    -- only while YOU are in combat: out of combat nothing is read at all
    local on = DB.range ~= false and ctx.combat
    if not on then
        if not allOff then
            allOff = true
            for _, d in pairs(pool) do d:Hide() end
            dot:Hide()
        end
        return
    end
    allOff = false
    wipe(used)
    -- every enemy nameplate that is fighting
    if on and C_NamePlate and C_NamePlate.GetNamePlates then
        local ok, plates = pcall(C_NamePlate.GetNamePlates)
        if ok and type(plates) == "table" and not sectable(plates) then
            for _, p in ipairs(plates) do
                local u = plateOK(p) and plateUnit(p)
                if u and not secret(u) then
                    local okA, atk = pcall(UnitCanAttack, "player", u)
                    local dead = UnitIsDead(u)
                    if okA and plain(atk, true) and not plain(dead, false) then
                        local d = pool[p]
                        if not d then d = newDot(); pool[p] = d end
                        if colorDot(d, u, plain(UnitIsUnit(u, "target"), false) == true) and pin(d, p, true) then
                            used[p] = true
                        end
                    end
                end
            end
        end
    end
    for p, d in pairs(pool) do if not used[p] then d:Hide() end end
    -- your target without a nameplate: the dot sits on our target frame
    local tplate
    if on and ctx.hostile then
        local okT, tp = pcall(C_NamePlate.GetNamePlateForUnit, "target")
        if okT and plateOK(tp) then tplate = tp end
    end
    local tfr = DBagsAlertsState.targetFrame
    if on and ctx.hostile and not tplate and tfr and tfr:IsShown()
       and colorDot(dot, "target", true) and pin(dot, tfr, false) then
        return
    end
    dot:Hide()
end

end   -- range block

local function updateContext()
    ctx.combat = InCombatLockdown() or plain(UnitAffectingCombat("player"), false)
    ctx.group = IsInGroup()
    local exists = plain(UnitExists("target"), false)
    -- If these are ever locked, assume a target you have in combat is a live enemy.
    local atk = plain(UnitCanAttack("player", "target"), ctx.combat)
    local dead = plain(UnitIsDead("target"), false)
    ctx.hostile = exists and atk and not dead
    local cls = plain(UnitClassification("target"), "normal")
    local lvl = plain(UnitLevel("target"), 0)
    ctx.elite = ctx.hostile and (cls == "elite" or cls == "rareelite" or cls == "worldboss" or lvl == -1) or false
    local ctype = plain(UnitCreatureType("target"), nil)
    ctx.bleedImmune = ctype == "Elemental" or ctype == "Mechanical"
    ctx.ctype = ctype
    if CLASS == "DRUID" then
        local okF, id = pcall(GetShapeshiftFormID or function() return nil end)
        id = okF and plain(id, nil) or nil
        ctx.form = DRU.FORM[id or 0] or "caster"
        ctx.stealth = plain(IsStealthed and IsStealthed(), false) and true or false
        DRU.anyRange = ctx.form ~= "bear" and ctx.form ~= "cat"
    elseif CLASS == "WARLOCK" then
        DRU.anyRange = true           -- caster: count every mob fighting you, at any range
    end
    ctx.enemies, ctx.loose = scanEnemies()
end

local function update()
    if not DB then return end
    updateContext()
    local testing = GetTime() < testUntil
    local glowSet = ctx.glowSet or {}       -- button-row icons that should glow this tick
    ctx.glowSet = glowSet
    wipe(glowSet)
    for _, a in ipairs(ALERTS) do
        if a.root and not DB.off[a.key] and a.inSpot ~= false then
            if testing and CLASS == "WARLOCK" and not (spell[a.icon] or DRU.icons[a.icon]) then
                a.root:SetAlpha(0); a.rootA = 0
            elseif testing then
                setIcon(a); a.root:SetAlpha(1); a.rootA = 1
                a.gA = a.gA or {}
                for i = 1, 4 do a.gates[i]:SetAlpha(1); a.gA[i] = 1 end
            else
                -- reuse one table per alert (no garbage every tick)
                local st = a.st
                if not st then st = {}; a.st = st end
                st.ok, st.n = true, 0
                st[1], st[2], st[3], st[4] = nil, nil, nil, nil
                local okT, name, label = pcall(a.test, st)
                if not okT then st.ok = false end
                -- only touch a frame's alpha when it actually changes (secret ones always)
                a.gA = a.gA or {}
                if st.ok then
                    setIcon(a, name, label)
                    local want = DRU.softCue(a.key) and 0.45 or 1      -- upkeep with no enemy: soft
                    if a.rootA ~= want then a.rootA = want; a.root:SetAlpha(want) end
                    for i = 1, 4 do
                        if st[i] then safeAlpha(a.gates[i], st[i]); a.gA[i] = nil
                        elseif a.gA[i] ~= 1 then a.gA[i] = 1; a.gates[i]:SetAlpha(1) end
                    end
                elseif a.rootA ~= 0 then
                    a.rootA = 0; a.root:SetAlpha(0)
                end
                -- Sound only for danger alerts we KNOW are lit (no secret gates).
                local known = st.ok and st.n == 0
                if (DB.sound or DB.voice) and a.danger and known and not lit[a.key] and GetTime() > soundAt then
                    local spoken = DB.voice and DRU.speak(type(label) == "string" and label or a.label)
                    if DB.sound and not spoken then PlaySound(SOUNDKIT.RAID_WARNING, "Master") end
                    soundAt = GetTime() + 3
                end
                lit[a.key] = known
            end
        end
    end
    -- Glow: the button that each big icon is telling you to press (one per spot, in
    -- priority order), with the same conditions - so a glow always means "this one, now".
    local byKey = ctx.byKey
    if not byKey or ctx.byKeyFor ~= ALERTS then
        byKey = {}; for _, a in ipairs(ALERTS) do byKey[a.key] = a end
        ctx.byKey, ctx.byKeyFor = byKey, ALERTS
    end
    if CLASS == "WARLOCK" and not testing then DRU.restStack(byKey) end
    if CLASS == "WARRIOR" or CLASS == "WARLOCK" then
        -- Use only the existing readable enemy count, never hidden cooldown/health values.
        -- The same ordering drives both the big icon layers and the cooldown-strip glow.
        local keys
        if CLASS == "WARLOCK" then keys = DRU.passive["Shadow and Flame"] and DRU.warlockFlameNext or DRU.warlockNext
        else
            keys = DRU.warDps() and (DRU.warArms() and DRU.warriorArmsNext or DRU.warriorFuryNext)
                or (ctx.enemies or 0) >= 2 and DRU.warriorPackNext or DRU.warriorSingleNext
        end
        SPOT[CLASS].next = keys
        if DB.stack ~= false then
            local base = main:GetFrameLevel() + (DRU.lux and 10 or 5)
            for i, key in ipairs(keys) do
                local a = byKey[key]
                local level = base + (#keys - i + 1) * 8
                if a and a.root and a.inSpot ~= false and a.layer ~= level then
                    setLevels(a, level)
                    if rawget(a.c, "gold") then a.c.gold:SetFrameLevel(a.c:GetFrameLevel() + 2) end
                    if rawget(a.c, "glowF") then a.c.glowF:SetFrameLevel(a.c:GetFrameLevel() + 3) end
                end
            end
        end
    end
    local sp = (DB.stack ~= false) and SPOT[CLASS]
    if sp and not testing then
        for _, keys in pairs(sp) do
            for _, key in ipairs(keys) do
                local a = byKey[key]
                local st = a and a.st
                if a and st and st.ok and not DB.off[key] and a.inSpot ~= false then
                    local cdf = cdIcons[a.iconName or a.icon]
                    if cdf and cdf:IsShown() and not glowSet[cdf] then
                        glowSet[cdf] = true
                        cdf.glowGates[1]:SetAlpha(1)
                        for i = 1, 4 do
                            if st[i] then safeAlpha(cdf.glowGates[i], st[i]) elseif i > 1 then cdf.glowGates[i]:SetAlpha(1) end
                        end
                    end
                    break                          -- only the top one in this spot
                end
            end
        end
    end
    if testing then                                -- preview: every button glows
        for _, f in pairs(cdIcons) do
            glowSet[f] = true
            for i = 1, 4 do f.glowGates[i]:SetAlpha(1) end
        end
    end
    for _, f in pairs(cdIcons) do                  -- everything else: no glow
        if not glowSet[f] then f.glowGates[1]:SetAlpha(0) end
    end

    updateBars()
    barsDirty.threat = true        -- threat follows the alert rate, smoothed by the game
    -- small status line: only rebuilt when something in it changed
    local e = ctx.enemies
    local hard = POWER == RAGE and tankingHard()
    local s = ctx.hostile and sunder[targetKey()]
    local stacks = (s and GetTime() - s.last < durationOf("Sunder Armor")) and s.n or 0
    local key = tostring(e) .. (hard and "h" or "") .. stacks
    if key ~= info.key then      -- just a number on the big icon: mobs on you (orange = heavy hits)
        info.key = key
        ring.count:SetText((e and e >= 2) and tostring(e) or "")
        if hard then ring.count:SetTextColor(1, 0.6, 0.25) else ring.count:SetTextColor(1, 1, 1) end
    end
    main:SetAlpha(((ctx.combat or ctx.hostile or testing or not DB.locked) and 1 or 0.45) * (DRU.suiteAlpha and DRU.suiteAlpha() or 1))
end

---------------------------------------------------------------------------
-- Target frame + cast bars, so Blizzard's can be hidden. Cast bars use the game's
-- own timer (UnitCastingDuration + SetTimerDuration, the Threat Plates way): WoW
-- animates them itself, smooth, and it works while combat values are locked.
---------------------------------------------------------------------------
local TIMER_NOW = Enum and Enum.StatusBarInterpolation and Enum.StatusBarInterpolation.Immediate
local DIR_UP = Enum and Enum.StatusBarTimerDirection and Enum.StatusBarTimerDirection.ElapsedTime
local DIR_DOWN = Enum and Enum.StatusBarTimerDirection and Enum.StatusBarTimerDirection.RemainingTime
local TARGET_W = 230

local function makeCastBar(parent, h)
    local cb = makeBar(1, 0.7, 0.1, h, "", parent)
    cb.lock = CreateFrame("StatusBar", nil, cb)        -- gray layer: can't be interrupted
    cb.lock:SetAllPoints(); cb.lock:SetStatusBarTexture(BAR_TEX)
    cb.lock:SetStatusBarColor(0.55, 0.55, 0.6); cb.lock:SetMinMaxValues(0, 1)
    cb.lock:SetFrameLevel(cb:GetFrameLevel() + 1); cb.lock:SetAlpha(0)
    cb.top = CreateFrame("Frame", nil, cb)
    cb.top:SetAllPoints(); cb.top:SetFrameLevel(cb:GetFrameLevel() + 2)
    cb.name = cb.top:CreateFontString(nil, "OVERLAY")
    styleText(cb.name, 14, 1, 1, 1)
    cb.name:SetPoint("LEFT", 5, 0); cb.name:SetPoint("RIGHT", -5, 0)
    cb.name:SetJustifyH("LEFT"); cb.name:SetWordWrap(false)
    cb.icon = cb.top:CreateTexture(nil, "OVERLAY")
    cb.icon:SetSize(h, h); cb.icon:SetPoint("RIGHT", cb, "LEFT", -1, 0)
    cb.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    cb.text:Hide(); cb:Hide()
    return cb
end

local castPlayer = makeCastBar(main, 22)

local tf = CreateFrame("Frame", nil, main)              -- target frame
DBagsAlertsState.targetFrame = tf
tf:SetSize(TARGET_W, 90)
tf.name = tf:CreateFontString(nil, "OVERLAY")
styleText(tf.name, 15, 1, 1, 1)
tf.name:SetJustifyH("LEFT"); tf.name:SetWordWrap(false)
tf.level = tf:CreateFontString(nil, "OVERLAY")
styleText(tf.level, 15, 1, 0.82, 0.2)
tf.hp = makeBar(0.8, 0.1, 0.1, 28, "", tf)
styleText(tf.hp.text, 18, 1, 1, 1); tf.hp.text:ClearAllPoints(); tf.hp.text:SetPoint("CENTER")
tf.pw = makeBar(0.2, 0.45, 1, 8, "", tf); tf.pw.text:Hide()
tf.cast = makeCastBar(tf, 22)
tf.tot = tf:CreateFontString(nil, "OVERLAY")              -- who your target is hitting
styleText(tf.tot, 14, 1, 1, 1)
tf.tot:SetJustifyH("RIGHT"); tf.tot:SetWordWrap(false)
tf.totBar = makeBar(0.25, 0.52, 0.3, 16, "", tf)
tf.totBar:SetPoint("TOPLEFT", tf.hp, "BOTTOMLEFT", 0, -4)
tf.totBar:SetWidth(TARGET_W); tf.totBar.text:Hide(); tf.totBar.left:Hide()
tf.tot:SetParent(tf.totBar); tf.tot:SetJustifyH("LEFT")
tf.tot:ClearAllPoints(); tf.tot:SetPoint("LEFT", 4, 0)
styleText(tf.tot, 12, 1, 1, 1); tf.totBar:Hide()
tf:Hide()

local tDirty = { all = true }

local function refreshCast(cb, unit, isTarget)
    if not DB.casts then cb:Hide(); if not isTarget and DRU.clearCastClock then DRU.clearCastClock() end; return end
    local name, _, tex, startMS, endMS, _, _, notInt = UnitCastingInfo(unit)
    local channel = false
    if not name then
        name, _, tex, startMS, endMS, _, notInt = UnitChannelInfo(unit)
        channel = name and true or false
    end
    if not name then cb:Hide(); if not isTarget and DRU.clearCastClock then DRU.clearCastClock() end; return end
    local dur
    if channel then dur = UnitChannelDuration and UnitChannelDuration(unit)
    else dur = UnitCastingDuration and UnitCastingDuration(unit) end
    local dir = channel and DIR_DOWN or DIR_UP
    if not (dur and cb.SetTimerDuration and pcall(cb.SetTimerDuration, cb, dur, TIMER_NOW, dir)) then cb:Hide() return end
    pcall(cb.lock.SetTimerDuration, cb.lock, dur, TIMER_NOW, dir)
    local displayName=name
    if not secret(name) and type(name)=="string" then
        -- Some interaction spells expose an internal "No Text" suffix.
        displayName=name=="No Text" and "Interacting" or name:gsub("%s+%-%s+No Text$","")
    end
    pcall(cb.name.SetText, cb.name, displayName)
    pcall(cb.icon.SetTexture, cb.icon, tex)
    if isTarget then boolAlpha(cb.lock, notInt, 1, 0) else cb.lock:SetAlpha(0) end
    cb:Show()
    if not isTarget and DRU.castClock then DRU.castClock(dur, channel, startMS, endMS) end
end

do   -- authoritative cast display: duration object drives both fill and timer.
    local cb = castPlayer
    cb.left = cb.top:CreateFontString(nil, "OVERLAY")
    styleText(cb.left, 15, 1, 1, 1)
    cb.left:SetPoint("RIGHT", -7, 0)
    cb.name:SetPoint("RIGHT", -49, 0)
    local mark = cb.top:CreateTexture(nil, "ARTWORK")
    mark:SetColorTexture(0.45, 0.67, 1, 0.85); mark:Hide()
    cb.queueMark = mark
    local dur, finish, queueAt, channel, elapsed = nil, nil, nil, false, 0
    local function reset()
        dur, finish, queueAt = nil, nil, nil
        mark:Hide(); cb.left:SetText("")
        local c = cb.col; cb:SetStatusBarColor(c[1], c[2], c[3])
    end
    DRU.castClock = function(d, ch, startMS, endMS)
        reset()
        dur, channel = d, ch
        -- The queue marker means "press next" only. Latency does not prove that
        -- moving early is safe. Hidden cast times are never guessed from spell data.
        if secret(startMS) or secret(endMS) then return end
        if type(startMS) ~= "number" or type(endMS) ~= "number" or endMS <= startMS then return end
        finish = endMS / 1000
        if ch or DB.slide == false then return end
        local ok, v = pcall(GetCVar or function() end, "SpellQueueWindow")
        v = ok and plain(v, nil) or nil
        local ms = tonumber(v) or 400
        local length = (endMS - startMS) / 1000
        local w = math.min(math.max(ms / 1000, 0), length)
        queueAt = finish - w
        local width = cb:GetWidth()
        if type(width) == "number" and not secret(width) and width > 0 and w > 0 then
            mark:ClearAllPoints(); mark:SetPoint("BOTTOMRIGHT", cb, "BOTTOMRIGHT", 0, 0)
            mark:SetSize(width * w / length, 2); mark:Show()
        end
    end
    DRU.clearCastClock = reset
    local driver = CreateFrame("Frame")
    driver:SetScript("OnUpdate", function(_, dt)
        if not dur then return end
        if not cb:IsShown() then reset(); return end
        elapsed = elapsed + dt
        if elapsed < 0.05 then return end
        elapsed = 0
        if dur.GetRemainingDuration then
            -- Secrets may go straight to Blizzard's text renderer, never to Lua math.
            local ok, remaining = pcall(dur.GetRemainingDuration, dur)
            if ok then pcall(cb.left.SetFormattedText, cb.left, "%.1f", remaining) end
        elseif finish then
            cb.left:SetFormattedText("%.1f", math.max(0, finish - GetTime()))
        end
        -- No full-bar colour changes: the spell's identity stays consistent.
    end)
    DBagsAlertsState.castPlayer = cb
end

do   -- caster look (warlock): cast bar under your mana + a row of DoT timers
    -- Like a caster WeakAura: one tile per DoT you know. Bright with a big countdown
    -- and a draining bar while it's on your target; dark and faded when it's missing;
    -- red numbers in the last 3 seconds. Times come from your own casts (and the real
    -- debuff when the game shares it), so they work in combat.
    local SHADOW = { 0.62, 0.32, 1 }            -- warlock purple
    local FEL = { 0.58, 0.38, 1 }               -- soul shard purple (Luxthos' shard colour)
    local TILE_H = 6                            -- timer bar under each tile
    local idle = makeBar(0.1, 0.1, 0.1, 24, "")  -- empty slot when you're not casting
    idle.text:Hide(); idle:SetMinMaxValues(0, 1); idle:SetValue(0); idle:Hide()
    local tiles, used = {}, {}
    local function tile(i)
        if tiles[i] then return tiles[i] end
        local f = CreateFrame("Frame", nil, main)
        f.icon = f:CreateTexture(nil, "ARTWORK")
        f.icon:SetPoint("TOPLEFT"); f.icon:SetPoint("TOPRIGHT")
        f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        f.shade = f:CreateTexture(nil, "ARTWORK", nil, 2)     -- darkens the icon while missing
        f.shade:SetAllPoints(f.icon); f.shade:SetColorTexture(0, 0, 0, 0.6)
        f.bar = CreateFrame("StatusBar", nil, f)
        f.bar:SetPoint("BOTTOMLEFT"); f.bar:SetPoint("BOTTOMRIGHT"); f.bar:SetHeight(TILE_H)
        f.bar:SetStatusBarTexture(BAR_TEX); f.bar:SetStatusBarColor(SHADOW[1], SHADOW[2], SHADOW[3])
        f.bar:SetMinMaxValues(0, 1); f.bar:SetValue(0)
        f.bar.bg = f.bar:CreateTexture(nil, "BACKGROUND")
        f.bar.bg:SetAllPoints(); f.bar.bg:SetColorTexture(0.05, 0.05, 0.06, 0.9)
        f.top = CreateFrame("Frame", nil, f)
        f.top:SetAllPoints(f.icon); f.top:SetFrameLevel(f:GetFrameLevel() + 3)
        f.num = f.top:CreateFontString(nil, "OVERLAY")
        f.num:SetFont(FONT, 20, "THICKOUTLINE"); f.num:SetPoint("CENTER", 0, 0)
        addBorder(f, 0, 0, 0, 1, 1)
        f.gold = goldFrame(f, 4)
        -- new look: a red edge that pulses when this DoT is missing in a fight
        local ef = CreateFrame("Frame", nil, f.top)
        ef:SetAllPoints(f.icon)
        f.warn = addBorder(ef, 1, 0.2, 0.2, 1, 2)
        local ag = ef:CreateAnimationGroup()
        ag:SetLooping("BOUNCE")
        local fa = ag:CreateAnimation("Alpha")
        fa:SetFromAlpha(1); fa:SetToAlpha(0.25); fa:SetDuration(0.5)
        ag:Play()
        f.warnF = ef; ef:Hide()
        tiles[i] = f
        return f
    end
    -- which DoTs you know, in rotation order
    local function dotList()
        local list = {}
        for _, n in ipairs({ "Corruption", "Bane of Agony", "Curse of Agony", "Immolate", "Siphon Life" }) do
            if spell[n] and not (n == "Curse of Agony" and spell["Bane of Agony"])
                and not (n == "Immolate" and DRU.aff and DRU.aff()) then list[#list + 1] = n end   -- Affliction skips Immolate
        end
        local curse = spell["Curse of the Elements"] and "Curse of the Elements" or (spell["Curse of Weakness"] and "Curse of Weakness")
        if curse then list[#list + 1] = curse end
        return list
    end
    -- seconds left on your DoT on the target (nil = not on it / unknown)
    local function left(name)
        local real, aura = targetDebuff(name)
        local now = GetTime()
        if real == "on" then
            local exp = aura and plain(aura.expirationTime, nil)
            local dur = aura and plain(aura.duration, nil)
            if exp and exp > 0 and dur and dur > 0 then
                DB.durations[name] = dur
                DRU.dotAt[name] = DRU.dotAt[name] or {}
                DRU.dotAt[name][targetKey()] = exp - dur
            end
            if exp and exp > 0 then return exp - now, dur or durationOf(name) end
        elseif real == "off" then
            local t = DRU.dotAt[name]; local at = t and t[targetKey()]
            if not (at and now - at <= 1) then return nil end        -- just cast: still landing
        end
        local t = DRU.dotAt[name]
        local at = t and t[targetKey()]
        local d = durationOf(name)
        if at and now - at < d then return d - (now - at), d end
    end
    local shown = false
    -- soul shard pips (new look): one pip per shard you want to keep
    local pips = CreateFrame("Frame", nil, main)
    pips.p = {}
    pips.more = pips:CreateFontString(nil, "OVERLAY")
    pips.more:SetFont(FONT, 13, "OUTLINE"); pips.more:SetPoint("LEFT", pips, "RIGHT", 4, 0)
    pips:Hide()
    local pipN = 0
    local function fontSize(fs, size)
        local f, _, fl = fs:GetFont()
        pcall(fs.SetFont, fs, f or FONT, size, fl)
    end
    -- new look, step 1: DoT row right under the big icons, edge to edge
    DRU.dotRow = function(x, y)
        for _, f in ipairs(tiles) do f:Hide() end
        wipe(used)
        local list = dotList()
        local n = #list
        if n == 0 then return y end
        local s = math.min(56, math.floor((blockW - (n - 1)) / n))
        local cx = x + (blockW - (n * s + (n - 1))) / 2
        y = y + 3
        for i, name in ipairs(list) do
            local f = tile(i)
            f.name = name
            f:SetSize(s, s)
            f.icon:SetHeight(s)
            f.icon:SetTexture(C_Spell.GetSpellTexture(spell[name]) or DEFAULT_ICON)
            f.gold:SetShown(false)
            f.bar:SetHeight(5)                          -- thin timer bar inside the icon
            pcall(f.num.SetFont, f.num, FONT, 22, "THICKOUTLINE")
            f.warnF:Hide()
            f:ClearAllPoints(); f:SetPoint("TOPLEFT", main, "TOPLEFT", cx + (i - 1) * (s + 1), -y)
            f:Show()
            used[#used + 1] = f
        end
        shown = true
        return y + s + 4
    end
    DRU.casterLayout = function(x, y, gb)
        local cb = castPlayer
        pips:Hide()
        if not DRU.lux then
            for _, f in ipairs(tiles) do f:Hide() end
            wipe(used)
        end
        if not DRU.caster then
            idle:Hide(); shown = false
            cb.col = { 1, 0.7, 0.1 }
            cb:SetHeight(22); cb.icon:SetSize(22, 22)
            return y
        end
        if DRU.lux then
            -- new look, step 2: shard pips (the cast bar goes to the bottom: DRU.castBottom)
            fontSize(rageBar.text, 15)
            if spell["Drain Soul"] then
                pipN = math.max(3, math.min(10, DB.shardGoal or 5))
                local pw = (blockW - (pipN - 1)) / pipN
                pips:ClearAllPoints(); pips:SetSize(blockW, 10)
                pips:SetPoint("TOPLEFT", main, "TOPLEFT", x, -(y + 1))
                for i = 1, 10 do
                    local p = pips.p[i]
                    if not p then
                        p = CreateFrame("Frame", nil, pips)
                        p.bg = p:CreateTexture(nil, "BACKGROUND"); p.bg:SetAllPoints(); p.bg:SetColorTexture(0.08, 0.08, 0.1, 0.8)
                        p.fill = p:CreateTexture(nil, "ARTWORK"); p.fill:SetAllPoints()
                        p.fill:SetTexture(CLASSIC_TEX); p.fill:SetVertexColor(FEL[1], FEL[2], FEL[3])
                        addBorder(p, 0, 0, 0, 1, 1)
                        pips.p[i] = p
                    end
                    p:SetShown(i <= pipN)
                    p:ClearAllPoints(); p:SetSize(pw, 10)
                    p:SetPoint("TOPLEFT", pips, "TOPLEFT", (i - 1) * (pw + 1), 0)
                end
                pips:Show()
                y = y + 12
            end
            idle:Hide()
            shown = true
            return y + 2
        end
        -- 1) cast bar: full width under your mana, purple, icon on the left
        local h, ih = 24, 24
        cb.col = { SHADOW[1], SHADOW[2], SHADOW[3] }
        cb:SetStatusBarColor(SHADOW[1], SHADOW[2], SHADOW[3])
        cb:SetHeight(h); cb.icon:SetSize(ih, ih)
        y = y + gb + 2
        cb:ClearAllPoints(); cb:SetWidth(blockW - ih - 1)
        cb:SetPoint("TOPLEFT", main, "TOPLEFT", x + ih + 1, -y)
        idle:ClearAllPoints(); idle:SetWidth(blockW - ih - 1)
        idle:SetPoint("TOPLEFT", main, "TOPLEFT", x + ih + 1, -y)
        idle:SetFrameLevel(math.max(0, cb:GetFrameLevel() - 2))
        idle.frame:SetShown(classic()); idle:SetShown(DB.casts and true or false)
        y = y + h + gb + 4
        -- 2) DoT tiles, one row, centered, as big as fits (max 44)
        local list = dotList()
        local n, g = #list, classic() and 8 or 3
        if n > 0 then
            local s = math.min(44, math.floor((blockW - (n - 1) * g) / n))
            local cx = x + (blockW - (n * s + (n - 1) * g)) / 2
            y = y + (classic() and 3 or 0)
            for i, name in ipairs(list) do
                local f = tile(i)
                f.name = name
                f:SetSize(s, s + TILE_H + 1)
                f.icon:SetHeight(s); f.bar:SetHeight(TILE_H); f.warnF:Hide()
                pcall(f.num.SetFont, f.num, FONT, 20, "THICKOUTLINE")
                f.icon:SetTexture(C_Spell.GetSpellTexture(spell[name]) or DEFAULT_ICON)
                f.gold:SetShown(classic())
                f:ClearAllPoints(); f:SetPoint("TOPLEFT", main, "TOPLEFT", cx + (i - 1) * (s + g), -y)
                f:Show()
                used[#used + 1] = f
            end
            y = y + s + TILE_H + 1 + (classic() and 6 or 2)
        end
        shown = true
        return y
    end
    -- update the tiles 10x a second
    local t = 0
    local drv = CreateFrame("Frame")
    drv:SetScript("OnUpdate", function(_, e)
        t = t + e
        if t < 0.1 or not shown then return end
        t = 0
        pcall(function()
            if pips:IsShown() then
                local have = DRU.bags()
                for i = 1, pipN do pips.p[i].fill:SetShown(i <= have) end
                pips.more:SetText(have > pipN and ("+" .. (have - pipN)) or "")
            end
            local fight = ctx.hostile
            for _, f in ipairs(used) do
                local l, d
                if fight then
                    l, d = left(f.name)
                    -- a curse tile counts either of your curses
                    if not l and f.name == "Curse of the Elements" then l, d = left("Curse of Weakness") end
                end
                if l and l > 0 then
                    f.warnF:Hide()
                    f.shade:SetAlpha(0); f.icon:SetDesaturated(false); f:SetAlpha(1)
                    f.bar:SetValue(d and d > 0 and l / d or 0)
                    f.num:SetFormattedText(l >= 10 and "%d" or "%.1f", l)
                    if l <= 3 then f.num:SetTextColor(1, 0.25, 0.25); f.bar:SetStatusBarColor(1, 0.25, 0.25)
                    else f.num:SetTextColor(1, 1, 1); f.bar:SetStatusBarColor(SHADOW[1], SHADOW[2], SHADOW[3]) end
                else
                    f.shade:SetAlpha(1); f.icon:SetDesaturated(true); f:SetAlpha(fight and 1 or 0.5)
                    f.bar:SetValue(0); f.num:SetText("")
                    -- new look: missing in a fight = pulsing red edge (put it back on)
                    f.warnF:SetShown(DRU.lux and fight and ctx.combat and true or false)
                end
            end
        end)
    end)
    -- new look, step 3: cast bar at the very bottom, under the cooldowns, so nothing
    -- leaves a hole in the middle while you're not casting
    DRU.castBottom = function(x, y)
        local cb = castPlayer
        local h = 30
        cb.col = { FEL[1], FEL[2], FEL[3] }
        cb:SetStatusBarColor(FEL[1], FEL[2], FEL[3])
        cb:SetHeight(h); cb.icon:SetSize(h, h)
        fontSize(cb.name, 15); fontSize(cb.left, 16)
        cb:ClearAllPoints(); cb:SetWidth(blockW - h - 1)
        cb:SetPoint("TOPLEFT", main, "TOPLEFT", x + h + 1, -y)
        idle:Hide()
        return y + h + 3
    end
    DRU.hideOldCaster = function()
        shown = false; idle:Hide(); pips:Hide()
        for _, f in ipairs(tiles) do f:Hide() end
    end
    DBagsAlertsState.layoutParts={health=healthBar,power=rageBar,threat=threatBar,swing=swingBar,playerCast=castPlayer,targetCast=tf.cast,cooldowns=cdIcons}
    DBagsAlertsState.dotTiles = used
    DBagsAlertsState.pips = pips
end

do   -- Shared floating HUD: class/form-specific timers, no enclosing panel.
    local W, PAD, NEXT = 300, 10, 60
    local deck = CreateFrame("Frame", nil, main)
    deck:SetFrameLevel(main:GetFrameLevel())
    local shardText = deck:CreateFontString(nil, "OVERLAY")
    styleText(shardText, 13, 0.76, 0.68, 0.92)
    shardText:SetPoint("TOPRIGHT", -PAD, -85) -- repositioned beside utility after layout
    local dots, used, dotY, castY, utilityY = {}, {}, 0, 0, 0
    local dotScale, dotColumns, dotX = 1, 6, 0
    local function dotList()
        local names
        if CLASS == "WARRIOR" then names = {"Rend"}
        elseif CLASS == "PALADIN" then names = {} -- upkeep stays in the small buff cue
        elseif CLASS == "DRUID" then
            if ctx.form == "cat" then names = {"Rake", "Rip", "Faerie Fire (Feral)"}
            elseif ctx.form == "bear" then names = {"Faerie Fire (Feral)"}
            elseif ctx.form == "travel" then names = {}
            else names = {"Moonfire", "Insect Swarm", "Faerie Fire"} end
        else names = {"Corruption", "Bane of Agony", "Curse of Agony", "Immolate", "Siphon Life"} end
        local list = {}
        for _, n in ipairs(names) do
            if spell[n] and not (n == "Curse of Agony" and spell["Bane of Agony"])
                and not (n == "Immolate" and DRU.aff and DRU.aff()) then list[#list + 1] = n end   -- Affliction skips Immolate
        end
        if CLASS == "WARLOCK" then
            local curse = firstKnown({"Curse of the Elements", "Curse of Weakness"})
            if curse then list[#list + 1] = curse end
        end
        return list
    end
    local function tile(i)
        if dots[i] then return dots[i] end
        local f = CreateFrame("Frame", nil, main)
        f.icon = f:CreateTexture(nil, "ARTWORK"); f.icon:SetAllPoints()
        f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        f.shade = f:CreateTexture(nil, "OVERLAY"); f.shade:SetAllPoints(); f.shade:SetColorTexture(0, 0, 0, 0.48)
        f.top = CreateFrame("Frame", nil, f); f.top:SetAllPoints(); f.top:SetFrameLevel(f:GetFrameLevel() + 2)
        f.num = f.top:CreateFontString(nil, "OVERLAY"); styleText(f.num, 17, 1, 1, 1)
        f.num:SetPoint("CENTER", 0, 1)
        f.nativeCD = CreateFrame("Cooldown", nil, f.top, "CooldownFrameTemplate")
        f.nativeCD:SetAllPoints(); f.nativeCD:SetDrawEdge(false); f.nativeCD:SetDrawBling(false)
        f.nativeCD:SetHideCountdownNumbers(false); f.nativeCD:Hide()
        f.bar = CreateFrame("StatusBar", nil, f.top)
        f.bar:SetPoint("BOTTOMLEFT"); f.bar:SetPoint("BOTTOMRIGHT"); f.bar:SetHeight(3)
        f.bar:SetStatusBarTexture(BAR_TEX); f.bar:SetMinMaxValues(0, 1)
        f.edge = addBorder(f.top, 0.12, 0.12, 0.16, 1, 1)
        f.refreshGlow = CreateFrame("Frame", nil, f.top)
        f.refreshGlow:SetPoint("CENTER"); f.refreshGlow:SetSize(40 / 0.64, 40 / 0.64)
        f.refreshGlow:SetFrameLevel(f.top:GetFrameLevel() + 1)
        f.refreshGlow.t = f.refreshGlow:CreateTexture(nil, "OVERLAY")
        f.refreshGlow.t:SetAllPoints(); f.refreshGlow.t:SetTexture(MEDIA .. "ProcGlow.tga")
        f.refreshGlow.t:SetBlendMode("ADD"); f.refreshGlow.t:SetVertexColor(1, 0.82, 0.2)
        f.refreshPulse = f.refreshGlow:CreateAnimationGroup()
        f.refreshPulse:SetLooping("BOUNCE")
        local pulse = f.refreshPulse:CreateAnimation("Alpha")
        pulse:SetFromAlpha(1); pulse:SetToAlpha(0.45); pulse:SetDuration(0.5)
        f.refreshGlow:Hide()
        dots[i] = f
        return f
    end
    -- Match the existing spell-specific refresh advice. Expiry-only spells stay
    -- expiry-only; a visual refresh warning does not assume Pandemic mechanics.
    local refreshAt = { ["Rend"] = 0.3, ["Moonfire"] = 0.3, ["Insect Swarm"] = 0.3,
        ["Corruption"] = 0.1, ["Immolate"] = 0.1, ["Siphon Life"] = 0.1,
        ["Faerie Fire"] = 0.1, ["Faerie Fire (Feral)"] = 0.1 }
    local function setRefreshGlow(f, want)
        want = want and DB.glow ~= false and not rawget(f, "quiet") or false   -- quiet: the Suite layout says another add-on shows this one
        if f.refreshWanted == want then return end
        f.refreshWanted = want
        if want then f.refreshGlow:Show(); f.refreshPulse:Play()
        else f.refreshPulse:Stop(); f.refreshGlow:Hide() end
    end
    local function trackedDots()
        for _, f in ipairs(dots) do f:Hide() end
        wipe(used)
        for i, name in ipairs(dotList()) do
            local f = tile(i)
            f.name, f.auraID = name, nil
            f:SetSize(40, 40); f:ClearAllPoints(); f:SetScale(dotScale)
            f:SetPoint("TOPLEFT", main, "TOPLEFT", dotX / dotScale + ((i - 1) % dotColumns) * 46, -dotY / dotScale - math.floor((i - 1) / dotColumns) * 47)
            f.icon:SetTexture(C_Spell.GetSpellTexture(spell[name]))
            f.nativeCD:Clear(); f.nativeCD:Hide(); setRefreshGlow(f, false)
            used[#used + 1] = f
        end
        DRU.nativeDotsMode = false
    end
    -- Big recast alert: one large pulsing icon + gold word in the middle of the screen,
    -- for the first DoT (in rotation order) that is gone or in its refresh window.
    do
    -- `big` holds the place, size and opacity you picked; `body` inside it does the pulsing,
    -- so the pulse never overrides your opacity.
    local big = CreateFrame("Frame", "DBagsAlertsDotAlert", UIParent)
    big:SetSize(84, 84); big:SetFrameStrata("HIGH"); big:Hide()
    big:SetMovable(true); big:SetClampedToScreen(true); big:RegisterForDrag("LeftButton"); big:EnableMouse(false)
    -- `gate` hides the reminder when the mob is too low to be worth the DoT (see DRU.bigLives)
    local gate = CreateFrame("Frame", nil, big); gate:SetAllPoints()
    big.gate = gate
    local body = CreateFrame("Frame", nil, gate); body:SetAllPoints()
    big.body = body
    big.icon = body:CreateTexture(nil, "ARTWORK"); big.icon:SetAllPoints(); big.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    addBorder(body, 0, 0, 0, 1, 2)
    big.glow = body:CreateTexture(nil, "OVERLAY"); big.glow:SetPoint("CENTER"); big.glow:SetSize(84 / 0.64, 84 / 0.64)
    big.glow:SetTexture(MEDIA .. "ProcGlow.tga"); big.glow:SetBlendMode("ADD"); big.glow:SetVertexColor(1, 0.82, 0.2)
    big.word = body:CreateFontString(nil, "OVERLAY"); styleText(big.word, 26, 1, 0.82, 0)
    big.word:SetPoint("TOP", big, "BOTTOM", 0, -6)
    big.pulse = body:CreateAnimationGroup(); big.pulse:SetLooping("BOUNCE")
    local bp = big.pulse:CreateAnimation("Alpha"); bp:SetFromAlpha(1); bp:SetToAlpha(0.55); bp:SetDuration(0.45)
    local bigName, soundAt, placing = nil, 0, false
    local function pick(value, lo, hi, default)
        return math.max(lo, math.min(hi, tonumber(value) or default))
    end
    -- Size, place and opacity from the settings. Left/right and up/down are screen pixels from the middle.
    function DRU.dotBigApply()
        local scale = (tonumber(DB.scale) or 1) * pick(DB.dotBigSize, 0.5, 3, 1)
        big:SetScale(scale)
        big:ClearAllPoints()
        big:SetPoint("CENTER", UIParent, "CENTER", pick(DB.dotBigX, -1000, 1000, 0) / scale, pick(DB.dotBigY, -600, 600, 160) / scale)
        big:SetAlpha(pick(DB.dotBigAlpha, 0.2, 1, 1))
    end
    -- Settings preview: shows the alert so you can see your changes and drag it. A real alert,
    -- or closing the settings, ends it.
    function DRU.dotBigPlacing() return placing end
    function DRU.dotBigPlace(on)
        on = on and true or false
        if on == placing then if on then DRU.dotBigApply() end return end
        placing = on; bigName = nil
        big:EnableMouse(on)
        if on then
            DRU.dotBigApply()
            local first = dotList()[1]
            big.icon:SetTexture(first and spell[first] and C_Spell.GetSpellTexture(spell[first])
                or "Interface\\Icons\\Spell_Shadow_AbominationExplosion")
            big.word:SetText("DRAG ME")
            big:Show(); big.pulse:Play()
        else
            big.pulse:Stop(); big:Hide()
        end
    end
    big:SetScript("OnDragStart", function(self) if placing then self:StartMoving() end end)
    big:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if self.SetUserPlaced then self:SetUserPlaced(false) end   -- we save the place ourselves
        local x, y = self:GetCenter()
        local midX, midY = UIParent:GetCenter()
        local mine, screen = self:GetEffectiveScale(), UIParent:GetEffectiveScale()
        if x and y and midX and midY and mine and screen and screen > 0 then
            DB.dotBigX = math.floor(x * mine / screen - midX + 0.5)
            DB.dotBigY = math.floor(y * mine / screen - midY + 0.5)
        end
        DRU.dotBigApply()
        if DRU.dotBigMoved then DRU.dotBigMoved() end
    end)
    function DRU.dotBigShow(name, now, gateAlpha)
        -- gateAlpha: 1 or 0 from the game when it hides the mob's health (same rule as the small cues)
        if gateAlpha ~= nil then safeAlpha(big.gate, gateAlpha) else big.gate:SetAlpha(1) end
        if placing then
            if not (name and DB.dotBig) then return end
            placing = false; big:EnableMouse(false)   -- a real alert takes over
        end
        if not name or not DB.dotBig then
            if bigName then big.pulse:Stop(); big:Hide(); bigName = nil end
            return
        end
        if name == bigName then return end
        local first = bigName == nil
        bigName = name
        DRU.dotBigApply()
        big.icon:SetTexture(C_Spell.GetSpellTexture(spell[name]))
        big.word:SetText(string.upper(DRU.shortDot and DRU.shortDot[name] or name))
        big:Show(); big.pulse:Play()
        if first and DB.dotBigSound and now - soundAt > 3 then
            soundAt = now
            if PlaySound and SOUNDKIT and SOUNDKIT.RAID_WARNING then PlaySound(SOUNDKIT.RAID_WARNING, "Master") end
        end
    end
    DRU.shortDot = { ["Bane of Agony"] = "Agony", ["Curse of Agony"] = "Agony",
                     ["Curse of the Elements"] = "Elements", ["Curse of Weakness"] = "Weakness",
                     ["Faerie Fire (Feral)"] = "Faerie Fire" }
    -- utility curses stay on the small icons only (no big nag on every trash mob)
    DRU.noBig = { ["Curse of the Elements"] = true, ["Curse of Weakness"] = true }
    -- when the big reminder starts: last 30% of the DoT; Agony only once it ends (let it finish)
    DRU.bigWindow = { ["Bane of Agony"] = 0, ["Curse of Agony"] = 0 }
    -- The big reminder follows the small spell cues: no reminder for a DoT the cue would not
    -- suggest, because the mob is about to die. Same health marks as the cues; elites always count.
    DRU.bigLives = { ["Corruption"] = 35, ["Bane of Agony"] = 50, ["Curse of Agony"] = 50,
                     ["Immolate"] = 40, ["Siphon Life"] = 60 }
    function DRU.bigWorth(name)       -- false = not worth it; true = worth it; else a hidden 1/0 alpha
        local pct = DRU.bigLives[name]
        if not pct or ctx.elite then return true end
        -- Bosses, dungeons and raids always get the reminder: the dying-mob rule is for open-world
        -- mobs only. When the game will not say what the mob is, it counts as a boss.
        if secret(UnitClassification("target")) or secret(UnitLevel("target")) then return true end
        local inside, kind = false, "none"
        if IsInInstance then inside, kind = IsInInstance() end
        if secret(inside) or secret(kind) then return true end
        if inside and kind ~= "none" then return true end
        if IsInRaid and plain(IsInRaid(), true) then return true end
        local h, m = UnitHealth("target"), UnitHealthMax("target")
        if not secret(h) and not secret(m) then
            return not (m and m > 0 and h / m < pct / 100)
        end
        local cv = UnitHealthPercent and stepCurve("thp" .. pct, false, pct / 100)
        if not cv then return true end
        local ok, a = pcall(UnitHealthPercent, "target", false, cv)
        if not ok or a == nil then return true end
        if secret(a) then return a end
        return a >= 0.5
    end
    DBagsAlertsState.dotBig = big
    end
    DRU.targetAuraCache = {}
    local function dotLeft(name, now, key)
        -- Re-read the current target, including DoTs applied before switching away.
        -- Cache per spell; aura/target events invalidate it immediately.
        local cached = DRU.targetAuraCache[name]
        if not cached or now - cached.at >= 0.5 then
            local real, aura = targetDebuff(name)
            cached = {at=now, real=real, aura=aura}
            DRU.targetAuraCache[name] = cached
        end
        local aura, real = cached.aura, cached.real
        local length = durationOf(name)
        local t = DRU.dotAt[name]
        if real == "on" and aura then
            local exp, duration = plain(aura.expirationTime, nil), plain(aura.duration, nil)
            if exp and exp > 0 then
                if duration and duration > 0 then
                    -- the game told us: remember the true length and when it really started,
                    -- so the countdown stays right after the game hides it again
                    DB.durations[name] = duration
                    if name == "Rend" then rendAt[key] = exp - duration
                    else DRU.dotAt[name] = t or {}; DRU.dotAt[name][key] = exp - duration end
                end
                return math.max(0, exp - now), (duration and duration > 0) and duration or length
            end
            local id = plain(aura.auraInstanceID, nil)
            if id and C_UnitAuras.GetAuraDuration then
                local ok, obj = pcall(C_UnitAuras.GetAuraDuration, "target", id)
                if ok and obj then return nil, length, obj end
            end
        end
        t = DRU.dotAt[name]
        local at = name == "Rend" and rendAt[key] or (t and t[key])
        -- Readable absence wins after the short spell-landing grace period.
        if real == "off" and not (at and now - at <= 1) then return nil, length end
        if at and now - at < length then return math.max(0, length - (now - at)), length end
        if real == "on" then return nil, length, nil, true end   -- it's on; time unknown
        return nil, length
    end
    DRU.dotLeft = dotLeft            -- the Suite layout's Keep up row reads the same timers
    DRU.hideCaster = function()
        deck:Hide()
        for _, f in ipairs(dots) do f:Hide() end
        for _, a in ipairs(ALERTS or {}) do
            a.hudSpot = nil
            a.c.plate:ClearAllPoints(); a.c.plate:SetPoint("TOP", a.root, "BOTTOM", 0, -2)
            a.c.text:ClearAllPoints(); a.c.text:SetPoint("CENTER", a.c.plate, "CENTER", 0, 0)
            a.c.text:SetJustifyH("CENTER"); a.c.text:SetWordWrap(true)
            styleText(a.c.text, a.row == 1 and 11 or 9, 1, 0.85, 0.25)
            colorBorder(a.c.edge, a.danger and 1 or 0, a.danger and 0.15 or 0, a.danger and 0.15 or 0, a.danger and 1 or 0)
        end
        for _, f in pairs(cdIcons) do f.glow:SetAlpha(1) end
        panel:Show(); healthBar:SetHeight(28); threatBar:SetHeight(10); swingBar:SetHeight(10)
        healthBar.left:SetText(""); rageBar.left:SetText("")
        styleText(healthBar.text, 18, 1, 1, 1); styleText(rageBar.text, 14, 1, 1, 1)
        tf.pw:Show(); tf.tot:SetShown(DB.targetOfTarget and true or false)
    end
    DRU.layoutCaster = function()
        if InCombatLockdown() then DRU.layoutPending = true; return end
        DRU.nativeDotsMode = nil
        DRU.targetAuraCache = {}
        DRU.hideOldCaster()
        deck:Show()
        local targetScale, playerScale = DRU.partScale("target"), DRU.partScale("player")
        local alertScale, castScale, cdScale = DRU.partScale("alerts"), DRU.partScale("casts"), DRU.partScale("cooldowns")
        dotScale = DRU.partScale("dots")
        blockW = 280
        local width = math.max(W, blockW * math.max(targetScale, playerScale, castScale) + 2 * PAD)
        dotColumns = math.max(1, math.min(6, math.floor((width - 2 * PAD) / (46 * dotScale))))
        local targetW, targetH, targetX, targetY = DRU.targetGeometry(blockW, 9)
        local actionTop = math.max(42, 8 + (19 + targetH + (DB.targetOfTarget and 20 or 0)) * targetScale + 6)
        -- Keep the drag anchor fixed. Resizing a child must not resize its
        -- CENTER-anchored parent and shift the whole HUD on the screen.
        main:SetSize(W, 260)
        deck:ClearAllPoints(); deck:SetAllPoints()
        ring:Hide(); advice:Hide(); threatBar:Hide(); swingBar:Hide(); panel:Hide()
        for _, f in pairs(slotBG) do f:Hide() end
        for _, f in pairs(cdIcons) do f:Hide() end
        applyStyle()
        -- Put action cues beside the resource strip, leaving the world open above it.
        local _,_,cueX,cueY=DRU.geometry("alerts")
        local pos = { next = {PAD - NEXT * alertScale - 10, -actionTop, NEXT}, danger = {width + 2, -actionTop, 28},
                      extra = {width + 2, -actionTop - 34 * alertScale, 28}, buff = {width + 2, -actionTop - 68 * alertScale, 28} }
        if DRU.partnerPlace then DRU.partnerPlace(pos, alertScale, cueX, cueY) end
        local byKey = {}
        for _, a in ipairs(ALERTS) do
            a.root:Hide(); a.root:SetScale(alertScale); a.inSpot = false; byKey[a.key] = a
            if rawget(a.c, "glowF") then a.c.glowF:Hide() end
            if rawget(a.c, "gold") then a.c.gold:Hide() end
        end
        for spot, keys in pairs(SPOT[CLASS]) do
            local p = pos[spot]
            for i, key in ipairs(keys) do
                local a = byKey[key]
                if a then
                    -- Shield Block must not share the dump/Bloodrage helper slot.
                    local p = key == "block" and {width + 44 * alertScale, -actionTop, 40}
                        or key == "cleave" and {width + 44 * alertScale, -actionTop - 68 * alertScale, 40} or p
                    a.hudSpot, a.inSpot = spot, true
                    a.root:ClearAllPoints(); a.root:SetSize(p[3], p[3])
                    a.root:SetScale(alertScale)
                    a.root:SetPoint("TOPLEFT", main, "TOPLEFT", (p[1]+cueX) / alertScale, (p[2]+cueY) / alertScale)
                    setLevels(a, main:GetFrameLevel() + 10 + (#keys - i + 1) * 8)
                    a.c.text:Hide(); a.c.plate:Hide()
                    if spot == "next" and DB.names then
                        a.c.plate:ClearAllPoints(); a.c.plate:SetPoint("TOP", a.root, "BOTTOM", 0, -3)
                        a.c.plate:SetSize(78, 28); a.c.plate:SetColorTexture(0, 0, 0, 0.7)
                        a.c.plate:Show()
                        a.c.text:ClearAllPoints(); a.c.text:SetPoint("CENTER", a.c.plate, "CENTER")
                        a.c.text:SetWidth(76); a.c.text:SetJustifyH("CENTER"); a.c.text:SetWordWrap(true)
                        styleText(a.c.text, 12, 0.94, 0.93, 0.98); a.c.text:Show()
                    end
                    colorBorder(a.c.edge, spot == "danger" and 0.95 or 0.45, spot == "danger" and 0.23 or 0.32, spot == "danger" and 0.2 or 0.66, 1)
                    if key == "block" or key == "cleave" then
                        local gl = rawget(a.c, "glowF")
                        if not gl then
                            gl = CreateFrame("Frame", nil, a.c)
                            gl:SetPoint("CENTER")
                            gl.t = gl:CreateTexture(nil, "OVERLAY")
                            gl.t:SetAllPoints(); gl.t:SetTexture(MEDIA .. "ProcGlow.tga")
                            gl.t:SetBlendMode("ADD"); gl.t:SetVertexColor(1, 0.82, 0.25)
                            local pulse = gl:CreateAnimationGroup(); pulse:SetLooping("BOUNCE")
                            local alpha = pulse:CreateAnimation("Alpha")
                            alpha:SetFromAlpha(1); alpha:SetToAlpha(0.4); alpha:SetDuration(0.5)
                            pulse:Play(); a.c.glowF = gl
                        end
                        gl:SetSize(40 / 0.64, 40 / 0.64)
                        gl:SetFrameLevel(a.c:GetFrameLevel() + 3); gl:SetShown(DB.glow ~= false)
                        a.c.plate:ClearAllPoints(); a.c.plate:SetPoint("TOP", a.root, "BOTTOM", 0, -3)
                        a.c.plate:SetSize(50, 16); a.c.plate:SetColorTexture(0, 0, 0, 0.7)
                        a.c.text:ClearAllPoints(); a.c.text:SetPoint("CENTER", a.c.plate, "CENTER")
                        styleText(a.c.text, 12, 1, 0.85, 0.25)
                        a.c.plate:Show(); a.c.text:Show()
                    end
                    if DRU.restLabel then DRU.restLabel(a) end
                    if not DB.off[key] then a.root:Show() end
                end
            end
        end
        -- The anchor is invisible. Missing alerts leave the game view clear.
        for _, f in ipairs(dots) do f:Hide() end
        wipe(used)
        local list = dotList()
        local y = actionTop
        local _,_,dotsX,dotsY=DRU.geometry("dots")
        dotX=PAD+dotsX;dotY=y-dotsY
        for i, name in ipairs(list) do
            local f = tile(i); f.name = name
            f:SetSize(40, 40); f:ClearAllPoints()
            f:SetScale(dotScale)
            f:SetPoint("TOPLEFT", main, "TOPLEFT", dotX / dotScale + ((i - 1) % dotColumns) * 46, -dotY / dotScale - math.floor((i - 1) / dotColumns) * 47)
            f.icon:SetTexture(C_Spell.GetSpellTexture(spell[name])); f:Show()
            used[#used + 1] = f
        end
        if #list > 0 or CLASS == "DRUID" then
            y = y + math.ceil((CLASS == "DRUID" and 6 or #list) / dotColumns) * 47 * dotScale
        end
        local healthScale=playerScale*DRU.partScale("health")
        local healthH=DRU.placePart(healthBar,"health",blockW,14,PAD,y,healthScale)
        healthBar:SetStatusBarTexture(BAR_TEX); healthBar:SetStatusBarColor(0.19, 0.55, 0.38)
        healthBar.frame:Hide(); styleText(healthBar.text, 12, 1, 1, 1)
        healthBar.left:SetText("")
        healthBar.bg:SetVertexColor(0.06, 0.06, 0.07, 0.5)
        y = y + (healthH+3) * healthScale
        local powerScale=playerScale*DRU.partScale("power")
        local powerH=DRU.placePart(rageBar,"power",blockW,18,PAD,y,powerScale)
        rageBar:SetStatusBarTexture(BAR_TEX); rageBar.frame:Hide(); rageBar.tick:Hide()
        if POWER == RAGE then rageBar:SetStatusBarColor(0.85, 0.12, 0.12)
        elseif POWER == DRU.ENERGY then rageBar:SetStatusBarColor(1, 0.85, 0.1)
        else rageBar:SetStatusBarColor(0.2, 0.42, 0.78) end
        rageBar.left:SetText("")
        rageBar.bg:SetVertexColor(0.06, 0.06, 0.07, 0.5)
        styleText(rageBar.text, 14, 1, 1, 1)
        y = y + (powerH+6) * powerScale
        -- Melee keeps useful timing/threat as quiet 3 px strips, instead of bulky bars.
        if not DRU.caster then
            local threatScale=playerScale*DRU.partScale("threat")
            local swingScale=playerScale*DRU.partScale("swing")
            local threatH=DRU.placePart(threatBar,"threat",blockW,3,PAD,y,threatScale)
            threatBar.frame:Hide();threatBar:Show()
            local swingH=DRU.placePart(swingBar,"swing",blockW,3,PAD,y+threatH*threatScale+2,swingScale)
            swingBar.frame:Hide()
            y=y+threatH*threatScale+swingH*swingScale+7*playerScale
        elseif CLASS=="WARLOCK" and not DB.off.swing then
            local scale=playerScale*DRU.partScale("swing")
            local height=DRU.placePart(swingBar,"swing",blockW,10,PAD,y,scale)
            y=y+(height+4)*scale
        end
        castY = y
        local cc = CLASS == "PALADIN" and {0.80, 0.54, 0.62}
            or CLASS == "DRUID" and {0.68, 0.44, 0.20}
            or CLASS == "WARRIOR" and {0.67, 0.53, 0.37} or {0.48, 0.32, 0.70}
        castPlayer.col = cc
        castPlayer:SetStatusBarColor(cc[1], cc[2], cc[3])
        castPlayer:SetStatusBarTexture(BAR_TEX); castPlayer.frame:Hide()
        local playerCastScale=castScale*DRU.partScale("playerCast")
        local _,playerCastH=DRU.geometry("playerCast",blockW-27,26)
        DRU.placePart(castPlayer,"playerCast",blockW-27,26,PAD+(playerCastH+1)*playerCastScale,y,playerCastScale)
        castPlayer.icon:SetSize(playerCastH,playerCastH)
        styleText(castPlayer.name, 14, 1, 1, 1); styleText(castPlayer.left, 14, 1, 1, 1)
        if DB.casts then y = y + (playerCastH+6) * playerCastScale end
        utilityY = y
        shardText:ClearAllPoints(); shardText:SetPoint("TOPRIGHT", main, "TOPLEFT", width - PAD, -(y + 6))
        local n = 0
        local _,_,cdX,cdY=DRU.geometry("cooldowns")
        local cdColumns = math.max(1, math.min(6, math.floor((width - 2 * PAD) / (31 * cdScale))))
        if not DB.off.cooldowns then
            for _, name in ipairs(CD_SPELLS) do
                if spell[name] then
                    local f = cdIcons[name] or makeCD(name); cdIcons[name] = f
                    f.icon:SetTexture(C_Spell.GetSpellTexture(spell[name]))
                    f:ClearAllPoints(); f:SetSize(26, 26)
                    f:SetScale(cdScale); f:SetPoint("TOPLEFT", main, "TOPLEFT", (PAD+cdX) / cdScale + (n % cdColumns) * 31, (-y+cdY) / cdScale - math.floor(n / cdColumns) * 31)
                    f.glow:SetSize(26, 26); f.glow:SetAlpha(0) -- no duplicate glowing suggestions
                    f:Show(); n = n + 1
                end
            end
        end
        if n > 0 then y = y + math.ceil(n / cdColumns) * 31 * cdScale end
        DRU.restY, DRU.restPad, DRU.restW, DRU.restPS = y + 4, PAD, blockW, playerScale
        if CLASS ~= "WARLOCK" then shardText:SetText("") end
        main:SetSize(W, 260); main:SetScale(DB.scale)
        main:ClearAllPoints(); main:SetPoint(DB.point[1], UIParent, DB.point[2], DB.point[3], DB.point[4])
        main:EnableMouse(not DB.locked); main:EnableMouseWheel(not DB.locked); main.bg:SetShown(not DB.locked)
        -- Target is a compact header attached to the same column.
        tf:ClearAllPoints(); tf:SetScale(targetScale); tf:SetPoint("TOPLEFT", main, "TOPLEFT", (PAD + targetX) / targetScale, (-8 + targetY) / targetScale)
        tf:SetSize(targetW, 21 + targetH)
        tf.name:ClearAllPoints(); tf.name:SetPoint("TOPLEFT"); tf.name:SetWidth(targetW - 34); styleText(tf.name, 14, 0.9, 0.9, 0.94)
        tf.level:ClearAllPoints(); tf.level:SetPoint("TOPRIGHT"); styleText(tf.level, 12, 0.8, 0.77, 0.63)
        tf.hp:ClearAllPoints(); tf.hp:SetPoint("TOPLEFT", tf, "TOPLEFT", 0, -19)
        tf.hp:SetSize(targetW, targetH); styleText(tf.hp.text, 10, 1, 1, 1)
        tf.hp:SetStatusBarTexture(BAR_TEX); tf.hp.frame:Hide()
        tf.pw:Hide(); tf.tot:SetShown(DB.targetOfTarget and true or false)
        tf.totBar:ClearAllPoints(); tf.totBar:SetPoint("TOPLEFT",tf.hp,"BOTTOMLEFT",0,-4)
        tf.totBar:SetWidth(targetW); tf.tot:SetWidth(targetW - 8); tf.totBar:SetShown(DB.targetOfTarget and plain(UnitExists("targettarget"), false) and true or false)
        -- Target casts get a separate lane above the header, clear of helper icons.
        local targetCastScale=castScale*DRU.partScale("targetCast")
        local tcW,tcH,tcX,tcY=DRU.geometry("targetCast",blockW-23,20)
        tf.cast:ClearAllPoints();tf.cast:SetScale(targetCastScale/targetScale)
        tf.cast:SetPoint("BOTTOMLEFT",tf,"TOPLEFT",tcH+3+tcX/targetCastScale,12+tcY/targetCastScale)
        tf.cast:SetSize(tcW,tcH);tf.cast.icon:SetSize(tcH,tcH);tf.cast.frame:Hide()
        tDirty.all = true
        DBagsAlertsState.dotTiles = used
        DBagsAlertsState.casterHUD = {width=width, dotY=dotY, castY=castY, utilityY=utilityY, frame=deck, frameless=true, class=CLASS, form=ctx.form, power=POWER, melee=not DRU.caster}
        if DBagsAlertsState.placeClickers then DBagsAlertsState.placeClickers() end
    end
    local elapsed, shardAt = 0, 0
    -- Native own-aura display: no spell-name lookup or target GUID required.
    -- Secret icons/timing pass straight to Blizzard display widgets.
    local nativeAt, nativeCache = -1, nil
    local function nativeDruidDots(now)
        if CLASS ~= "DRUID" then return false end
        -- Secret aura access can be forbidden outright, not merely return
        -- hidden fields. Check permission BEFORE enumerating any aura IDs.
        local allowed = not InCombatLockdown()
        if C_Secrets and C_Secrets.ShouldAurasBeSecret then
            local ok, restricted = pcall(C_Secrets.ShouldAurasBeSecret)
            allowed = ok and not secret(restricted) and restricted == false
        end
        if not allowed then
            if DRU.nativeDotsMode ~= false then trackedDots() end
            nativeAt, nativeCache = -1, nil
            return false -- use readable own-cast timers, never inspect hidden auras
        end
        local api = C_UnitAuras
        if not (api and api.GetUnitAuraInstanceIDs and api.GetAuraDataByAuraInstanceID and api.GetAuraDuration) then return false end
        if DRU.nativeDotsMode ~= true then nativeAt = -1 end
        DRU.nativeDotsMode = true
        if nativeCache ~= DRU.targetAuraCache or now - nativeAt >= 0.5 then
            nativeAt, nativeCache = now, DRU.targetAuraCache
            for _, f in ipairs(dots) do f:Hide() end
            wipe(used)
            if ctx.hostile then
                local ids = api.GetUnitAuraInstanceIDs("target", "HARMFUL|PLAYER", 6)
                if not secret(ids) and not sectable(ids) and type(ids) == "table" then
                    for _, id in ipairs(ids) do
                        if not secret(id) and type(id) == "number" and #used < 6 then
                            local aura = api.GetAuraDataByAuraInstanceID("target", id)
                            if not secret(aura) and not sectable(aura) and aura then
                                local i = #used + 1
                                local f = tile(i)
                                f.name = plain(aura.name, nil)
                                f.auraID = id
                                f:SetSize(40,40); f:ClearAllPoints()
                                f:SetScale(dotScale)
                                f:SetPoint("TOPLEFT", main, "TOPLEFT", dotX / dotScale + ((i - 1) % dotColumns) * 46, -dotY / dotScale - math.floor((i - 1) / dotColumns) * 47)
                                f.icon:SetTexture(aura.icon)
                                f.icon:SetDesaturated(false); f.shade:SetAlpha(0); f:SetAlpha(1)
                                f.num:SetText(""); f.bar:SetValue(0)
                                local exp, duration = plain(aura.expirationTime, nil), plain(aura.duration, nil)
                                local threshold = f.name and refreshAt[f.name] or 0
                                setRefreshGlow(f, ctx.combat and exp and duration and duration > 0
                                    and exp > now and exp - now <= duration * threshold)
                                local ok, durationObject = pcall(api.GetAuraDuration, "target", id)
                                if ok and durationObject then f.nativeCD:SetCooldownFromDurationObject(durationObject)
                                else f.nativeCD:Clear() end
                                f.nativeCD:Show(); f:Show()
                                used[#used + 1] = f
                            end
                        end
                    end
                end
            end
        end
        return true
    end
    local driver = CreateFrame("Frame")
    driver:SetScript("OnUpdate", function(_, dt)
        if not DRU.lux or not DB then return end
        elapsed = elapsed + dt
        if elapsed < 0.1 then return end
        elapsed = 0
        local now = GetTime()
        if now >= shardAt then
            shardAt = now + 0.5
            if CLASS == "WARLOCK" and spell["Drain Soul"] and not (DBagsAlertsState.suite and DBagsAlertsState.suite.on) then shardText:SetFormattedText("Shards %d/%d", DRU.bags(), DB.shardGoal or 5)
            else shardText:SetText("") end
        end
        -- The unit frame shows every target; combat helpers still require an enemy.
        tf:SetShown(DB.target and plain(UnitExists("target"), false) and true or false)
        if nativeDruidDots(now) then DRU.dotBigShow(nil, now) return end
        local key = ctx.hostile and targetKey()
        local wantBig, wantGate
        for _, f in ipairs(used) do
            f:SetShown(ctx.hostile and true or false)
            local left, length, nativeDuration, onNoTime
            if ctx.hostile then left, length, nativeDuration, onNoTime = dotLeft(f.name, now, key) end
            local refreshSoon = left ~= nil and length ~= nil and length > 0
                and left <= length * (refreshAt[f.name] or 0)
            local needs = ctx.hostile and ctx.combat and not nativeDuration and not onNoTime and (not left or left <= 0 or refreshSoon)
            setRefreshGlow(f, needs)
            if DBagsAlertsDebug and DBagsAlertsDebug.dot then
                -- one trace line each time a tile changes what it shows
                local cached = DRU.targetAuraCache and DRU.targetAuraCache[f.name]
                local state = (ctx.hostile and "enemy" or "no enemy") .. (ctx.combat and " fight" or " calm")
                    .. " key=" .. tostring(key) .. " game says=" .. tostring(cached and cached.real)
                    .. " shows=" .. (nativeDuration and "game timer" or onNoTime and "on, no time" or (left and left > 0) and "countdown" or "dark")
                if f.traceState ~= state then f.traceState = state; DBagsAlertsDebug.dot("tile " .. tostring(f.name) .. ": " .. state) end
            end
            -- Big alert = a reapply reminder: only a DoT you already put on THIS target,
            -- from its last 30% (pandemic window) or once it falls off. A fresh mob shows nothing.
            local had = key and DRU.dotAt[f.name] and DRU.dotAt[f.name][key]
            local win = DRU.bigWindow[f.name] or 0.3
            local bigNeeds = had and ctx.hostile and ctx.combat and not nativeDuration and not onNoTime
                and (not left or left <= 0 or (length and length > 0 and left <= length * win))
            if bigNeeds and not wantBig and not DRU.noBig[f.name] then
                local worth = DRU.bigWorth(f.name)
                if worth == true then wantBig, wantGate = f.name, nil
                elseif worth then wantBig, wantGate = f.name, worth end   -- hidden answer: the game shows or hides it
            end
            f.nativeCD:SetShown(nativeDuration ~= nil)
            if nativeDuration then
                f.nativeCD:SetCooldownFromDurationObject(nativeDuration)
                f.shade:SetAlpha(0); f.icon:SetDesaturated(false); f:SetAlpha(1)
                f.num:SetText(""); f.bar:SetValue(0)
            elseif onNoTime then
                f.shade:SetAlpha(0); f.icon:SetDesaturated(false); f:SetAlpha(1)
                f.num:SetText(""); f.bar:SetValue(1)
            elseif left and left > 0 then
                f.shade:SetAlpha(0); f.icon:SetDesaturated(false); f:SetAlpha(1)
                f.num:SetFormattedText("%d", math.max(1, math.floor(left + 0.5)))   -- round like the game's own timers
                f.bar:SetValue(length > 0 and left / length or 0)
                local soon = refreshSoon
                f.num:SetTextColor(1, soon and 0.73 or 1, soon and 0.28 or 1)
                f.bar:SetStatusBarColor(soon and 0.95 or 0.55, soon and 0.62 or 0.38, soon and 0.20 or 0.78)
            else
                f.shade:SetAlpha(1); f.icon:SetDesaturated(true)
                f:SetAlpha(ctx.hostile and 0.8 or 0.35)
                f.num:SetText(""); f.bar:SetValue(0)
            end
        end
        DRU.dotBigShow(not plain(UnitIsDead("target"), false) and wantBig or nil, now, wantGate)
    end)
    if DBagsAlertsDebug then
        local callback = driver:GetScript("OnUpdate")
        if callback then driver:SetScript("OnUpdate", DBagsAlertsDebug.guard("DoT HUD", callback)) end
    end
end

local REACTION = { [1] = { 0.85, 0.1, 0.1 }, [2] = { 0.85, 0.1, 0.1 }, [3] = { 0.85, 0.35, 0.1 },
                   [4] = { 0.9, 0.8, 0.1 }, [5] = { 0.1, 0.8, 0.1 }, [6] = { 0.1, 0.8, 0.1 },
                   [7] = { 0.1, 0.8, 0.1 }, [8] = { 0.1, 0.8, 0.1 } }
local POWER_COLOR = { [0] = { 0.2, 0.45, 1 }, [1] = { 0.85, 0.15, 0.15 }, [2] = { 1, 0.5, 0.25 },
                      [3] = { 1, 0.85, 0.1 }, [6] = { 0, 0.8, 1 } }

local function updateTargetHealth()
    pcall(tf.hp.SetMinMaxValues, tf.hp, 0, UnitHealthMax("target"))
    setBar(tf.hp, UnitHealth("target"))
    local h, m = UnitHealth("target"), UnitHealthMax("target")
    if not secret(h) and not secret(m) and m and m > 0 then
        tf.hp.text:SetFormattedText("%d%%", h / m * 100 + 0.5)
    elseif UnitHealthPercent and CurveConstants and CurveConstants.ScaleTo100 then
        local ok, pct = pcall(UnitHealthPercent, "target", false, CurveConstants.ScaleTo100)
        if ok then pcall(tf.hp.text.SetFormattedText, tf.hp.text, "%.0f%%", pct) end
    end
end

local function updateTargetPower()
    local pt = plain(UnitPowerType("target"), 0)
    local c = POWER_COLOR[pt] or POWER_COLOR[0]
    tf.pw:SetStatusBarColor(c[1], c[2], c[3])
    pcall(tf.pw.SetMinMaxValues, tf.pw, 0, UnitPowerMax("target", pt))
    setBar(tf.pw, UnitPower("target", pt))
end

local function updateToT()
    local show = DB.target and DB.targetOfTarget and plain(UnitExists("targettarget"), false)
    tf.totBar:SetShown(show and true or false); tf.tot:SetShown(show and true or false)
    if not show then tf.tot:SetText("") return end
    tf.totBar:SetMinMaxValues(0, UnitHealthMax("targettarget"))
    tf.totBar:SetValue(UnitHealth("targettarget"), Enum.StatusBarInterpolation and Enum.StatusBarInterpolation.ExponentialEaseOut)
    pcall(tf.tot.SetFormattedText, tf.tot, "> %s", UnitName("targettarget"))
    tf.tot:SetTextColor(1, 1, 1)
end

local function updateTarget()
    if not DB.target or not plain(UnitExists("target"), false) then tf:Hide() return end
    tf:Show()
    if DBagsAlertsState.placeClickers then DBagsAlertsState.placeClickers() end   -- keep the right-click area on it
    pcall(tf.name.SetText, tf.name, UnitName("target"))
    local lvl = UnitLevel("target")
    local cls = plain(UnitClassification("target"), "normal")
    local elite = (cls == "elite" or cls == "rareelite" or cls == "worldboss") and "+" or ""
    if secret(lvl) then tf.level:SetText(elite)
    else tf.level:SetText((lvl == -1 and "??" or tostring(lvl)) .. elite) end
    local r, g, b = 0.85, 0.1, 0.1
    if plain(UnitIsPlayer("target"), false) then
        local _, c = UnitClass("target")
        c = plain(c, nil)
        local cc = c and RAID_CLASS_COLORS and RAID_CLASS_COLORS[c]
        if cc then r, g, b = cc.r, cc.g, cc.b end
    else
        local re = plain(UnitReaction("target", "player"), nil)
        if re and REACTION[re] then r, g, b = REACTION[re][1], REACTION[re][2], REACTION[re][3] end
    end
    if plain(UnitIsTapDenied("target"), false) then r, g, b = 0.5, 0.5, 0.5 end   -- someone else's mob
    tf.hp:SetStatusBarColor(r, g, b)
    updateTargetHealth(); updateTargetPower(); updateToT()
    refreshCast(tf.cast, "target", true)
end

-- Place your cast bar under the bars, and the target frame to the right of the block.
layoutExtras = function(width, x, y)
    local gb = classic() and 9 or 1           -- room for the gold frames in Classic style
    if not DRU.caster then                    -- caster look: the cast bar sits under your mana instead
        castPlayer:ClearAllPoints()
        castPlayer:SetWidth(blockW - 23)
        castPlayer:SetPoint("TOPLEFT", main, "TOPLEFT", x + 23, -(y + gb + 2))
        y = y + 22 + gb + 6
    end
    local rowTop = (DB.stack ~= false and SPOT[CLASS]) and (SPOT_SIZE.buff + (classic() and 15 or 2)) or 0
    tf:ClearAllPoints()
    tf:SetPoint("TOPLEFT", main, "TOPLEFT", width + 22, -rowTop)
    tf.name:ClearAllPoints(); tf.name:SetPoint("TOPLEFT", tf, "TOPLEFT", 0, 0); tf.name:SetWidth(TARGET_W - 40)
    tf.level:ClearAllPoints(); tf.level:SetPoint("TOPRIGHT", tf, "TOPRIGHT", 0, 0)
    tf.hp:SetWidth(TARGET_W); tf.hp:ClearAllPoints(); tf.hp:SetPoint("TOPLEFT", tf, "TOPLEFT", 0, -(18 + gb))
    tf.pw:SetWidth(TARGET_W); tf.pw:ClearAllPoints(); tf.pw:SetPoint("TOPLEFT", tf.hp, "BOTTOMLEFT", 0, -gb)
    tf.totBar:ClearAllPoints(); tf.totBar:SetPoint("TOPLEFT",tf.pw,"BOTTOMLEFT",0,-4)
    tf.cast:SetScale(1); tf.cast:SetWidth(TARGET_W - 23); tf.cast:ClearAllPoints()
    tf.cast:SetPoint("TOPLEFT", DB.targetOfTarget and tf.totBar or tf.pw, "BOTTOMLEFT", 23, -(gb + 2))
    tf.totBar:SetWidth(TARGET_W)
    tf.tot:ClearAllPoints(); tf.tot:SetPoint("LEFT", tf.totBar, "LEFT", 4, 0); tf.tot:SetWidth(TARGET_W - 8)
    tf:SetScale(DRU.partScale("target")); tf.totBar:SetShown(DB.targetOfTarget and plain(UnitExists("targettarget"), false) and true or false)
    tDirty.all = true
    return y
end

-- Hide Blizzard's own frames (out of combat only; /reload brings them back).
local blizzHider = CreateFrame("Frame"); blizzHider:Hide()
local function hideBlizzard()
    if not DB.hideBlizz or InCombatLockdown() then return end
    for _, f in ipairs({ PlayerFrame, TargetFrame, PlayerCastingBarFrame or CastingBarFrame }) do
        if f then pcall(function() f:UnregisterAllEvents(); f:SetParent(blizzHider) end) end
    end
end

do   -- missing buff reminder (own block: Lua's 200 top-level locals limit)
    -- Battle Shout fell off? A gold-glowing icon sits left of the block, in or out of
    -- combat. Out of combat with too little rage it shows Bloodrage first (free rage),
    -- then Battle Shout. Hidden in towns/inns, on a mount, and when dead.
    local NAG = { WARRIOR = { buff = "Battle Shout", helper = "Bloodrage" } }
    do      -- class is only known after login, so the frame is always made and checks it live
        local cfg
        local f = CreateFrame("Frame", nil, main)
        f:SetSize(44, 44)
        f:SetPoint("TOPRIGHT", main, "TOPLEFT", -10, 0)
        f:Hide()
        f.icon = f:CreateTexture(nil, "ARTWORK")
        f.icon:SetAllPoints(); f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        addBorder(f, 0, 0, 0, 1, 1)
        f.gold = goldFrame(f, 4)
        f.glow = f:CreateTexture(nil, "OVERLAY", nil, 7)
        f.glow:SetTexture(MEDIA .. "ProcGlow.tga"); f.glow:SetBlendMode("ADD")
        f.glow:SetVertexColor(1, 0.82, 0.25); f.glow:SetPoint("CENTER")
        f.glow:SetSize(44 / 0.64, 44 / 0.64)
        local ga = f:CreateAnimationGroup()
        ga:SetLooping("BOUNCE")
        local fa = ga:CreateAnimation("Alpha")
        fa:SetFromAlpha(1); fa:SetToAlpha(0.55); fa:SetDuration(0.6)
        ga:Play()
        f.text = f:CreateFontString(nil, "OVERLAY")
        styleText(f.text, 13, 1, 0.82, 0.2)
        f.text:SetPoint("TOP", f, "BOTTOM", 0, -3)
        DBagsAlertsState.buffNag = f

        -- seconds of buff left: the real aura when the game shows it, else our cast timer
        -- In combat WoW hides auras from addons: then "no aura" does NOT mean "no buff".
        -- So: read the aura only when the game isn't hiding them, remember the end time
        -- we last saw, and in combat use that (or our own cast timer, whichever is later).
        local seenEnd                   -- plain expiration time from the last real read
        local seenNone                  -- last real read said: not on you
        local function aurasHidden()
            if not (C_Secrets and C_Secrets.ShouldAurasBeSecret) then return false end
            local ok, r = pcall(C_Secrets.ShouldAurasBeSecret)
            return not ok or secret(r) or r == true
        end
        local function buffLeft()   -- (cfg set by check)
            local now = GetTime()
            if not aurasHidden() and C_UnitAuras and C_UnitAuras.GetAuraDataBySpellName then
                local ok, a = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", cfg.buff, "HELPFUL")
                if ok and not secret(a) and not sectable(a) then
                    if not a then seenEnd = nil; seenNone = true; return 0 end
                    seenNone = false
                    local e = a.expirationTime
                    if not secret(e) then
                        if not e or e == 0 then seenEnd = math.huge; return 999 end
                        seenEnd = e
                        return e - now
                    end
                end
            end
            local mine = (expires[cfg.buff] or 0) - now
            local seen = seenEnd and (seenEnd - now) or 0
            -- the game hides the buff: its Cooldown Manager may still show it. A real "up" or "gone"
            -- from there beats both of our remembered end times.
            local left, up = DRU.cdmLeft(cfg.buff, math.max(mine, seen))
            if up == false then seenEnd = nil; seenNone = true; return left end
            if up == true then return left end
            -- never seen it either way and no cast of ours: don't guess "missing"
            if not seenEnd and not seenNone and mine <= 0 then return 999 end
            return math.max(mine, seen)
        end
        local function plainYes(v) return v == true end    -- secret or table -> no
        local shownKey, floatingAnchor
        local function check()
            cfg = CLASS and NAG[CLASS]
            -- Both layouts use this single reminder. Keep it above the helper cues
            -- in the floating HUD, clear of the Rend timer and next-spell icon.
            local floating = DRU.lux and true or false
            if floatingAnchor ~= floating then
                floatingAnchor = floating
                f:ClearAllPoints()
                local _,_,x,y=DRU.geometry("buff")
                local scale=DRU.partScale("helpers")*DRU.partScale("buff")
                if floating then f:SetPoint("BOTTOMLEFT", main, "TOPRIGHT", (12+x)/scale, (8+y)/scale)
                else f:SetPoint("TOPRIGHT", main, "TOPLEFT", (-10+x)/scale, y/scale) end
            end
            if not cfg or not DB or DB.buffNag == false or not spell[cfg.buff] or UnitIsDeadOrGhost("player") or IsMounted()
               or (IsResting() and not ctx.combat) or (DRU.suiteQuiet and DRU.suiteQuiet(cfg.buff)) then
                f:Hide(); shownKey = nil return
            end
            if buffLeft() > 10 then f:Hide(); shownKey = nil return end
            -- out of combat, rage too low to shout: Bloodrage first
            local show = cfg.buff
            if not ctx.combat and not plainYes(usable(cfg.buff)) and spell[cfg.helper] and plainYes(ready(cfg.helper)) then
                show = cfg.helper
            end
            if show ~= shownKey then
                shownKey = show
                f.icon:SetTexture(C_Spell.GetSpellTexture(spell[show]) or DEFAULT_ICON)
                f.text:SetText(show == cfg.helper and "BLOODRAGE" or "SHOUT")
            end
            f.gold:SetShown(classic())
            -- no enemy targeted and no fight: soft (dim, no pulse); else loud
            local soft = DRU.softCue(nil)
            f:SetAlpha(soft and 0.45 or 1)
            if soft ~= f.soft then                 -- the pulse stops while soft, comes back when loud
                f.soft = soft
                if soft then ga:Stop() else ga:Play() end
            end
            f:Show()
        end
        local t = 0
        local drv = CreateFrame("Frame")
        drv:SetScript("OnUpdate", function(_, e)
            t = t + e
            if t < 0.25 then return end
            t = 0
            pcall(check)
        end)
    end
end

do   -- stance reminder (own block: Lua's 200 top-level locals limit)
    -- Icy Veins (Forever prot leveling): "Open with Charge when possible, then swap to
    -- Defensive Stance" - Revenge and your main tank tools need it. So: in a fight with
    -- an enemy, out of Defensive for more than 2 seconds (time to Charge / Overpower /
    -- Intercept), a big DEFENSIVE icon flashes a bit above the middle of the screen.
    local f = CreateFrame("Frame", nil, UIParent)
    f:SetSize(64, 64)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 190)
    f:SetFrameStrata("HIGH")
    f:Hide()
    f.icon = f:CreateTexture(nil, "ARTWORK")
    f.icon:SetAllPoints(); f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    addBorder(f, 0, 0, 0, 1, 1)
    f.gold = goldFrame(f, 4)
    f.glow = f:CreateTexture(nil, "OVERLAY", nil, 7)
    f.glow:SetTexture(MEDIA .. "ProcGlow.tga"); f.glow:SetBlendMode("ADD")
    f.glow:SetVertexColor(1, 0.3, 0.2); f.glow:SetPoint("CENTER")
    f.glow:SetSize(64 / 0.64, 64 / 0.64)
    f.text = f:CreateFontString(nil, "OVERLAY")
    styleText(f.text, 22, 1, 0.3, 0.25)
    f.text:SetPoint("TOP", f, "BOTTOM", 0, -4)
    f.text:SetText("DEFENSIVE")
    local ga = f:CreateAnimationGroup()          -- flashing
    ga:SetLooping("BOUNCE")
    local fa = ga:CreateAnimation("Alpha")
    fa:SetFromAlpha(1); fa:SetToAlpha(0.25); fa:SetDuration(0.4)
    DBagsAlertsState.stanceNag = f
    -- The stance ghost: you sit in the wrong stance (not the one your spec fights in) for a few
    -- seconds in a fight, and that stance's own icon fills the screen, very faint. You see it, and
    -- you can still play through it: it never takes a click and sits behind every window.
    -- Its size is set here and between fights, never in one. In a fight it is only shown, hidden,
    -- given its icon and its faintness.
    local ghost = CreateFrame("Frame", nil, UIParent)
    ghost:SetFrameStrata("BACKGROUND")
    ghost:EnableMouse(false)
    ghost:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    ghost:Hide()
    ghost.icon = ghost:CreateTexture(nil, "BACKGROUND")
    ghost.icon:SetAllPoints(); ghost.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    ghost.fit = function()
        if InCombatLockdown() then return end
        local h = UIParent:GetHeight()
        if type(h) ~= "number" or h <= 0 then h = 768 end
        if ghost.side ~= h then ghost.side = h; ghost:SetSize(h, h) end
    end
    ghost.fit()
    DBagsAlertsState.stanceGhost = ghost

    -- is this stance the active one? true / false, or nil when we can't tell
    local function inStance(stance)
        local id = spell[stance]
        if not id or not GetNumShapeshiftForms or not GetShapeshiftFormInfo then return nil end
        local okN, n = pcall(GetNumShapeshiftForms)
        if not okN or secret(n) or not n then return nil end
        for i = 1, n do
            local ok, _, active, _, sid = pcall(GetShapeshiftFormInfo, i)
            if ok and not secret(sid) and not secret(active) then
                local okName, nm = pcall(C_Spell.GetSpellName, sid)
                if sid == id or (okName and nm == stance) then return active and true or false end
            end
        end
        return nil
    end
    local function inDefensive() return inStance("Defensive Stance") end
    DBagsAlertsState.inDefensive = inDefensive
    -- Fury (Icy Veins Forever): stay in Berserker; Battle only for a quick Overpower.
    local function wanted()
        if DRU.warDps() and DRU.warArms() then return "Battle Stance", "BATTLE", 3 end      -- Arms: Battle Stance
        if DRU.warDps() and spell["Berserker Stance"] then return "Berserker Stance", "BERSERKER", 3 end
        if DRU.warDps() then return nil end
        return "Defensive Stance", "DEFENSIVE", 2
    end

    -- the icon of the stance you are in right now, or nil when the game will not say
    local function activeIcon()
        if not GetNumShapeshiftForms or not GetShapeshiftFormInfo then return nil end
        local okN, n = pcall(GetNumShapeshiftForms)
        if not okN or secret(n) or not n then return nil end
        for i = 1, n do
            local ok, icon, active = pcall(GetShapeshiftFormInfo, i)
            if ok and not secret(active) and active and not secret(icon) and icon then return icon end
        end
        return nil
    end
    local offSince, shownStance, ghostSince
    local t = 0
    local drv = CreateFrame("Frame")
    drv:SetScript("OnUpdate", function(_, e)
        t = t + e
        if t < 0.2 then return end
        t = 0
        pcall(function()
            -- the ghost first: its own switch, and it stays when the small cue below is hidden
            ghost.fit()
            local home, wait
            if DB and DB.stanceGhost ~= false and CLASS == "WARRIOR" and ctx.combat and not UnitIsDeadOrGhost("player")
                and not (IsMounted and plain(IsMounted(), false))
                and not (UnitOnTaxi and plain(UnitOnTaxi("player"), false))
                and not (UnitInVehicle and plain(UnitInVehicle("player"), false)) then
                home, wait = wanted()
                if home then wait = 3 end                -- 3 s: a quick swap for Overpower never flashes it
            end
            local icon = home and inStance(home) == false and activeIcon()
            if icon then
                ghostSince = ghostSince or GetTime()
                if GetTime() - ghostSince >= wait then
                    local a = tonumber(DB.stanceGhostAlpha) or 0.12
                    if a < 0.05 then a = 0.05 elseif a > 0.4 then a = 0.4 end
                    ghost.icon:SetTexture(icon)
                    ghost:SetAlpha(a)
                    ghost:Show()
                end
            else
                ghostSince = nil
                if ghost:IsShown() then ghost:Hide() end
            end
            local want = DB and DB.stanceNag ~= false and CLASS == "WARRIOR" and ctx.combat and ctx.hostile
                         and not UnitIsDeadOrGhost("player")
            local stance, word, grace
            if want then stance, word, grace = wanted() end
            if stance and DRU.suiteQuiet and DRU.suiteQuiet(stance) then stance = nil end   -- the partner shows the stance button
            local def = stance and inStance(stance)
            if stance and def == false then
                offSince = offSince or GetTime()
                if GetTime() - offSince >= grace then
                    if not f:IsShown() or shownStance ~= stance then
                        shownStance = stance
                        f.text:SetText(word)
                        f.icon:SetTexture(C_Spell.GetSpellTexture(spell[stance]) or DEFAULT_ICON)
                        f.gold:SetShown(classic()); f.glow:SetShown(not DRU.lux)
                        f:SetSize(DRU.lux and 40 or 64, DRU.lux and 40 or 64)
                        styleText(f.text, DRU.lux and 12 or 22, 1, 0.3, 0.25)
                        f:ClearAllPoints()
                        if DRU.lux then f:SetPoint("TOPLEFT", main, "TOPRIGHT", 2, -146)
                        else f:SetPoint("CENTER", UIParent, "CENTER", 0, 190) end
                        f:Show(); ga:Play()
                    end
                    return
                end
            else
                offSince = nil
            end
            if f:IsShown() then ga:Stop(); f:Hide() end
        end)
    end)
end

do   -- eat-food reminder (own block: Lua's 200 top-level locals limit)
    -- Forever: every cooked food gives Well Fed + "Well Fed XP Boost" (+5% XP from
    -- kills, Wowhead spell 1243969, a hidden aura). Out of combat, when you have no
    -- Well Fed and a food in your bags says "well fed", an EAT button shows. Click it
    -- to eat (one click = one use, like an action button). Hidden in combat, on a
    -- mount, when dead, at max level, and while you're already eating.
    local XP_AURA = 1243969
    local b = CreateFrame("Button", "DBagsAlertsEatButton", UIParent, "SecureActionButtonTemplate")
    b:SetSize(44, 44)
    b:SetPoint("TOPRIGHT", main, "TOPLEFT", -10, -72)
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:SetAttribute("type", "item")
    b:Hide()
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetAllPoints(); b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    addBorder(b, 0, 0, 0, 1, 1)
    b.gold = goldFrame(b, 4)
    b.glow = b:CreateTexture(nil, "OVERLAY", nil, 7)
    b.glow:SetTexture(MEDIA .. "ProcGlow.tga"); b.glow:SetBlendMode("ADD")
    b.glow:SetVertexColor(0.4, 1, 0.4); b.glow:SetPoint("CENTER")
    b.glow:SetSize(44 / 0.64, 44 / 0.64)
    local ga = b:CreateAnimationGroup()
    ga:SetLooping("BOUNCE")
    local fa = ga:CreateAnimation("Alpha")
    fa:SetFromAlpha(1); fa:SetToAlpha(0.6); fa:SetDuration(0.7)
    ga:Play()
    b.text = b:CreateFontString(nil, "OVERLAY")
    styleText(b.text, 13, 0.45, 1, 0.45)
    b.text:SetPoint("TOP", b, "BOTTOM", 0, -3)
    b.text:SetText("EAT")
    b:SetScript("OnEnter", function(self)
        if not self.itemID then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        pcall(GameTooltip.SetItemByID, GameTooltip, self.itemID)
        GameTooltip:AddLine("Click to eat: +5% XP (Well Fed).", 0.45, 1, 0.45)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    DBagsAlertsState.eatButton = b

    -- true = fed (or eating), false = not, nil = the game hides auras right now
    local function hasAura(name)
        local ok, a = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", name, "HELPFUL")
        if not ok or secret(a) or sectable(a) then return nil end
        return a ~= nil
    end
    -- Out of combat buffs are readable; the "secret" flag is only trusted in combat
    -- (this only runs out of combat anyway). Second value = which buff, for /bb food.
    local function fed()
        if not C_UnitAuras then return nil, "no aura API" end
        if InCombatLockdown() and C_Secrets and C_Secrets.ShouldAurasBeSecret then
            local ok, r = pcall(C_Secrets.ShouldAurasBeSecret)
            if not ok or secret(r) or r == true then return DRU.cdmFed() end
        end
        local wf, food, fd = hasAura("Well Fed"), hasAura("Food"), hasAura("Food & Drink")
        if wf == nil then return DRU.cdmFed() end       -- hidden: the Cooldown Manager may show it
        if wf then return true, "Well Fed" end
        if food or fd then return true, "eating" end
        return false, "not fed"
    end

    -- Does this item's tooltip promise Well Fed? Cached per item (nil = not loaded yet).
    local isFood = {}
    local function wellFedFood(id)
        if isFood[id] ~= nil then return isFood[id] end
        -- only real food (a Consumable item). A cooking recipe's tooltip also says "well fed"
        -- (it shows the food it teaches), so recipes and plans never count.
        if C_Item and C_Item.GetItemInfoInstant then
            local okI, _, _, _, _, _, classID = pcall(C_Item.GetItemInfoInstant, id)
            if okI and type(classID) == "number" and classID ~= 0 then isFood[id] = false return false end
        end
        if not (C_TooltipInfo and C_TooltipInfo.GetItemByID) then return false end
        local ok, data = pcall(C_TooltipInfo.GetItemByID, id)
        if not ok or type(data) ~= "table" or sectable(data) or type(data.lines) ~= "table" then return nil end
        local yes, hasUse = false, false
        for _, line in ipairs(data.lines) do
            local t = line.leftText
            if type(t) == "string" and not secret(t) then
                local low = t:lower()
                if low:find("well fed", 1, true) then yes = true break end
                if low:find("use:", 1, true) or low:find("sell price", 1, true) or low:find("max stack", 1, true) then hasUse = true end
            end
        end
        -- a half-loaded tooltip (item not cached yet) has only a line or two: ask again later
        if not yes and not hasUse and #data.lines < 4 then return nil end
        isFood[id] = yes
        return yes
    end
    local function minLevel(id)
        local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        if not getInfo then return 0 end
        local ok, _, _, _, _, lvl = pcall(getInfo, id)
        if ok and type(lvl) == "number" then return lvl end
        return 0
    end
    -- the best well-fed food you can eat now: highest required level wins
    local function findFood()
        if not (C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerItemInfo) then return nil end
        local myLevel = plain(UnitLevel("player"), 1) or 1
        local best, bestLvl, bestIcon
        local seen, done = {}, {}         -- what we looked at, for /bb food
        for bag = 0, 4 do
            local okN, n = pcall(C_Container.GetContainerNumSlots, bag)
            for slot = 1, (okN and type(n) == "number" and n or 0) do
                local ok, info = pcall(C_Container.GetContainerItemInfo, bag, slot)
                if ok and type(info) == "table" and not sectable(info) and info.itemID then
                    local id = info.itemID
                    local wf = wellFedFood(id)
                    local lvl = minLevel(id)
                    if not done[id] and #seen < 12 then
                        done[id] = true
                        seen[#seen + 1] = id .. "=" .. (wf == nil and "?" or (wf and "food" or "no")) .. "/lv" .. lvl
                    end
                    if wf and lvl <= myLevel and (not bestLvl or lvl > bestLvl) then
                        best, bestLvl, bestIcon = id, lvl, info.iconFileID
                    end
                end
            end
        end
        return best, bestIcon, table.concat(seen, " ")
    end

    local driven = false
    local function hide()
        if driven and UnregisterStateDriver then UnregisterStateDriver(b, "visibility") end
        driven = false
        b:Hide()
    end
    -- why the button is hidden, for "/bb food" and "check logs" (saved in DBagsAlertsDB)
    local function note(why, extra)
        if DB then DB.foodDebug = { why = why, extra = extra, at = date and date("%H:%M:%S") or "" } end
    end
    local function update()
        if InCombatLockdown() then return end          -- secure button: only change it out of combat
        local okM, maxLvl = pcall(GetMaxPlayerLevel or function() return 60 end)
        if not okM or type(maxLvl) ~= "number" or secret(maxLvl) or maxLvl < 10 then maxLvl = 60 end
        if not DB or DB.foodNag == false then hide() note("turned off") return end
        if UnitIsDeadOrGhost("player") then hide() note("dead") return end
        local lvl = plain(UnitLevel("player"), 1) or 1
        if lvl >= maxLvl then hide() note("max level", maxLvl) return end
        local f, which = fed()
        if f ~= false then hide() note(f == nil and "can't read buffs" or "already fed / eating", which) return end
        local id, icon, seen = findFood()
        if not id then hide() note("no well-fed food found", seen) return end
        note("showing", id)
        if b.itemID ~= id then
            b.itemID = id
            b:SetAttribute("item", "item:" .. id)
            b.icon:SetTexture(icon or (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)) or DEFAULT_ICON)
        end
        b.gold:SetShown(classic()); b.glow:SetAlpha(DRU.lux and 0 or 1)
        if not driven and RegisterStateDriver then
            RegisterStateDriver(b, "visibility", "[combat][mounted][dead] hide; show")
            driven = true
        elseif not RegisterStateDriver then
            b:Show()
        end
    end
    DBagsAlertsState.foodUpdate = update
    DBagsAlertsState.fed = fed

    local ev = CreateFrame("Frame")
    for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "BAG_UPDATE_DELAYED", "PLAYER_REGEN_ENABLED", "PLAYER_LEVEL_UP" }) do
        pcall(ev.RegisterEvent, ev, e)
    end
    pcall(ev.RegisterUnitEvent, ev, "UNIT_AURA", "player")
    local due = 0
    ev:SetScript("OnEvent", function() due = 0 end)   -- check again on the next tick
    ev:SetScript("OnUpdate", function(_, e)
        due = due - e
        if due > 0 then return end
        due = 2                                          -- also every 2 s (buff running out)
        pcall(update)
    end)
end

do   -- weapon stone reminder (own block: Lua's 200 top-level locals limit)
    -- Main hand has no stone on it (sharpening stone for blades, weightstone for
    -- blunt)? Out of combat a button shows: click = use the stone on your main hand
    -- (a normal 2-line macro: /use stone, /use 16). No stone in your bags: a grey
    -- "NO STONE" icon instead (can be turned off). Hidden in combat, mounted, dead.
    local SHARP = { [0] = true, [1] = true, [6] = true, [7] = true, [8] = true, [9] = true, [15] = true, [13] = true }
    local BLUNT = { [4] = true, [5] = true, [10] = true, [13] = true }
    local b = CreateFrame("Button", "DBagsAlertsStoneButton", UIParent, "SecureActionButtonTemplate")
    b:SetSize(44, 44)
    b:SetPoint("TOPRIGHT", main, "TOPLEFT", -10, -144)
    b:RegisterForClicks("AnyUp", "AnyDown")
    b:Hide()
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetAllPoints(); b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    addBorder(b, 0, 0, 0, 1, 1)
    b.gold = goldFrame(b, 4)
    b.glow = b:CreateTexture(nil, "OVERLAY", nil, 7)
    b.glow:SetTexture(MEDIA .. "ProcGlow.tga"); b.glow:SetBlendMode("ADD")
    b.glow:SetVertexColor(0.55, 0.8, 1); b.glow:SetPoint("CENTER")
    b.glow:SetSize(44 / 0.64, 44 / 0.64)
    local ga = b:CreateAnimationGroup()
    ga:SetLooping("BOUNCE")
    local fa = ga:CreateAnimation("Alpha")
    fa:SetFromAlpha(1); fa:SetToAlpha(0.6); fa:SetDuration(0.7)
    ga:Play()
    b.text = b:CreateFontString(nil, "OVERLAY")
    styleText(b.text, 13, 0.6, 0.85, 1)
    b.text:SetPoint("TOP", b, "BOTTOM", 0, -3)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if self.itemID then
            pcall(GameTooltip.SetItemByID, GameTooltip, self.itemID)
            GameTooltip:AddLine("Click: put it on your main hand weapon.", 0.6, 0.85, 1)
        else
            GameTooltip:SetText(self.need or "Weapon stone", 1, 0.82, 0.2)
            GameTooltip:AddLine("No stone in your bags. Blacksmiths make them; trade goods vendors and the Auction House sell them.", 1, 1, 1, true)
            GameTooltip:AddLine("Turn this off: /bb > Show if I have none.", 0.7, 0.7, 0.7, true)
        end
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    DBagsAlertsState.stoneButton = b

    -- "sharp", "blunt" or nil for your main hand weapon
    local function weaponKind()
        local okI, id = pcall(GetInventoryItemID, "player", 16)
        if not okI or not id or secret(id) then return nil end
        local getI = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
        if not getI then return nil end
        local ok, _, _, _, _, _, classID, subID = pcall(getI, id)
        if not ok or classID ~= 2 then return nil end      -- 2 = weapon
        if SHARP[subID] and BLUNT[subID] then return "both" end
        if SHARP[subID] then return "sharp" end
        if BLUNT[subID] then return "blunt" end
        return nil
    end
    -- stone on the main hand? true / false / nil (can't tell)
    local function stoned()
        if not GetWeaponEnchantInfo then return nil end
        local ok, has, ms = pcall(GetWeaponEnchantInfo)
        if not ok or secret(has) then return nil end
        if not has then return false end
        if not secret(ms) and type(ms) == "number" and ms < 60000 then return false end   -- under a minute left
        return true
    end
    local function stoneKind(name)
        if type(name) ~= "string" or secret(name) then return nil end
        if name:find("Sharpening Stone", 1, true) then return "sharp" end
        if name:find("Weightstone", 1, true) then return "blunt" end
        return nil
    end
    local function itemName(id)
        local getInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        if not getInfo then return nil end
        local ok, name, _, _, _, lvl = pcall(getInfo, id)
        if ok then return name, (type(lvl) == "number" and lvl or 0) end
    end
    -- best stone for this weapon in your bags (highest required level you can use)
    local function findStone(kind)
        if not (C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerItemInfo) then return nil end
        local myLevel = plain(UnitLevel("player"), 1) or 1
        local best, bestLvl, bestIcon
        for bag = 0, 4 do
            local okN, n = pcall(C_Container.GetContainerNumSlots, bag)
            for slot = 1, (okN and type(n) == "number" and n or 0) do
                local ok, info = pcall(C_Container.GetContainerItemInfo, bag, slot)
                if ok and type(info) == "table" and not sectable(info) and info.itemID then
                    local name, lvl = itemName(info.itemID)
                    local k = stoneKind(name or info.itemName)
                    if k and (kind == "both" or k == kind) and (lvl or 0) <= myLevel
                       and (not bestLvl or lvl > bestLvl) then
                        best, bestLvl, bestIcon = info.itemID, lvl, info.iconFileID
                    end
                end
            end
        end
        return best, bestIcon
    end

    local driven = false
    local function hide()
        if driven and UnregisterStateDriver then UnregisterStateDriver(b, "visibility") end
        driven = false
        b:Hide()
    end
    local function show()
        b.gold:SetShown(classic()); b.glow:SetAlpha(DRU.lux and 0 or 1)
        if not driven and RegisterStateDriver then
            RegisterStateDriver(b, "visibility", "[combat][mounted][dead] hide; show")
            driven = true
        elseif not RegisterStateDriver then
            b:Show()
        end
    end
    local function update()
        if InCombatLockdown() then return end          -- secure button: only change it out of combat
        if not DB or DB.stoneNag == false or CLASS == "DRUID" or CLASS == "WARLOCK" or CLASS == "PRIEST" or CLASS == "MAGE" or CLASS == "HUNTER" or CLASS == "ROGUE" or CLASS == "SHAMAN" or UnitIsDeadOrGhost("player") then hide() return end
        local kind = weaponKind()
        if not kind or stoned() ~= false then hide() return end
        local id, icon = findStone(kind)
        if id then
            if b.itemID ~= id then
                b.itemID = id
                b:SetAttribute("type", "macro")
                b:SetAttribute("macrotext", "/use item:" .. id .. "\n/use 16")
                b.icon:SetTexture(icon or (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)) or DEFAULT_ICON)
                b.icon:SetDesaturated(false)
                b.text:SetText(kind == "blunt" and "WEIGHT" or "SHARPEN")
                b.text:SetTextColor(0.6, 0.85, 1)
                b.glow:Show()
            end
            show()
        elseif DB.stoneNeed ~= false then
            if b.itemID or not b.need then
                b.itemID = nil
                b:SetAttribute("type", nil)
                b.icon:SetTexture(kind == "blunt" and "Interface\\Icons\\INV_Stone_WeightStone_01"
                                  or "Interface\\Icons\\INV_Stone_SharpeningStone_01")
                b.icon:SetDesaturated(true)
                b.text:SetText("NO STONE")
                b.text:SetTextColor(0.6, 0.6, 0.6)
                b.glow:Hide()
            end
            b.need = kind == "blunt" and "Weightstone" or "Sharpening Stone"
            show()
        else
            hide()
        end
    end
    DBagsAlertsState.stoneUpdate = update

    local ev = CreateFrame("Frame")
    for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "BAG_UPDATE_DELAYED", "PLAYER_REGEN_ENABLED",
                         "PLAYER_EQUIPMENT_CHANGED", "UNIT_INVENTORY_CHANGED" }) do
        pcall(ev.RegisterEvent, ev, e)
    end
    local due = 0
    ev:SetScript("OnEvent", function() due = 0 end)
    ev:SetScript("OnUpdate", function(_, e)
        due = due - e
        if due > 0 then return end
        due = 3                                          -- also every 3 s (stone wearing off)
        pcall(update)
    end)
end

function DRU.applyHelperSize()
    if not DB then return end
    local relative=DRU.partScale("helpers")
    for _,entry in ipairs({{"buffNag","buff","TOPRIGHT","TOPLEFT",-10,0},{"stanceNag","stance","CENTER","CENTER",0,190},
        {"eatButton","food","TOPRIGHT","TOPLEFT",-10,-72},{"stoneButton","stone","TOPRIGHT","TOPLEFT",-10,-144}}) do
        local frame=DBagsAlertsState[entry[1]]
        if frame and ((entry[2]~="food" and entry[2]~="stone") or not InCombatLockdown()) then
            local _,_,x,y=DRU.geometry(entry[2])
            local scale=relative*DRU.partScale(entry[2])
            if entry[2]=="food" or entry[2]=="stone" or entry[2]=="stance" then scale=scale*(DB.scale or 1) end
            frame:SetScale(scale);frame:ClearAllPoints()
            if entry[2]=="buff" and DRU.lux then
                frame:SetPoint("BOTTOMLEFT",main,"TOPRIGHT",(12+x)/scale,(8+y)/scale)
            else
                frame:SetPoint(entry[3],entry[2]=="stance" and UIParent or main,entry[4],(entry[5]+x)/scale,(entry[6]+y)/scale)
            end
        end
    end
    local follow=DBagsAlertsState.followBuddy
    if follow and follow.frame then follow.frame:SetScale((DB.scale or 1)*relative) end
    local pet=DBagsAlertsState.petPanel
    if pet and pet.configure then pet.configure() end
end

do   -- click buttons (own block: Lua's 200 top-level locals limit)
    -- Blizzard's secure unit buttons over our frames: right-click = the normal WoW
    -- menu (invite, whisper, trade...), left-click = target, mouseover = tooltip.
    -- They sit on UIParent (not inside our frames) so hiding/moving our frames in
    -- combat never touches them; they can only be moved out of combat.
    local function makeClicker(unit, name)
        local b = CreateFrame("Button", name, UIParent, "SecureUnitButtonTemplate")
        b:SetAttribute("unit", unit)
        b:SetAttribute("*type1", "target")
        b:SetAttribute("*type2", "togglemenu")
        b:RegisterForClicks("AnyUp")
        b.unit = unit
        b:SetScript("OnEnter", function(self)
            if GameTooltip_SetDefaultAnchor then GameTooltip_SetDefaultAnchor(GameTooltip, self)
            else GameTooltip:SetOwner(self, "ANCHOR_RIGHT") end
            GameTooltip:SetUnit(self.unit)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        return b
    end
    local tClick = makeClicker("target", "DBagsAlertsTargetClick")
    local pClick = makeClicker("player", "DBagsAlertsPlayerClick")
    if RegisterUnitWatch then RegisterUnitWatch(tClick) end   -- shows only while you have a target
    local wanted = false
    -- copy a frame's on-screen box onto a click button (positions in UIParent units)
    local function cover(btn, f, h)
        local l, t = f:GetLeft(), f:GetTop()
        if not l or not t then return end
        local k = f:GetEffectiveScale() / UIParent:GetEffectiveScale()
        btn:ClearAllPoints()
        btn:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l * k, t * k)
        btn:SetSize(f:GetWidth() * k, (h or f:GetHeight()) * k)
    end
    local function place()
        if InCombatLockdown() then wanted = true return end   -- Blizzard rule: move them after combat
        wanted = false
        cover(tClick, tf, DRU.lux and ((tf:GetHeight() or 30) + (DB.targetOfTarget and 20 or 0)) or (18 + 9 + 28 + 9 + 8))
        cover(pClick, healthBar)
        pClick:SetShown(DB.target ~= false)
        if DB.target == false then
            if UnregisterUnitWatch then UnregisterUnitWatch(tClick) end
            tClick:Hide()
        elseif RegisterUnitWatch then
            RegisterUnitWatch(tClick)
        end
    end
    DBagsAlertsState.placeClickers = place
    local w = CreateFrame("Frame")
    w:RegisterEvent("PLAYER_REGEN_ENABLED")
    w:SetScript("OnEvent", function() if wanted then place() end end)
end   -- click buttons

do   -- cursor ring (own block: Lua's 200 top-level locals limit)
    -- A smooth ring in your class color around the mouse. Hidden while you hold
    -- right-click to turn the camera (the cursor is hidden then too).
    local cr = CreateFrame("Frame", "DBagsAlertsCursorRing", UIParent)
    cr:SetFrameStrata("TOOLTIP")
    cr:SetSize(48, 48)
    cr:EnableMouse(false)
    cr.t = cr:CreateTexture(nil, "OVERLAY")
    cr.t:SetAllPoints()
    cr.t:SetTexture(MEDIA .. "Ring.tga")
    cr:Hide()
    local characterRing = CreateFrame("Frame", nil, UIParent)
    characterRing:SetFrameStrata("LOW")
    characterRing:EnableMouse(false)
    local markerBars = {}
    for _, layer in ipairs({"ARTWORK", "OVERLAY"}) do
        for axis = 1, 2 do
            local bar = characterRing:CreateTexture(nil, layer)
            bar:SetPoint("CENTER")
            markerBars[#markerBars + 1] = bar
        end
    end
    markerBars[1]:SetColorTexture(0.04, 0.03, 0.03, 0.95)
    markerBars[2]:SetColorTexture(0.04, 0.03, 0.03, 0.95)
    characterRing:Hide()

    local lastRingSize
    local function resizeCharacterRing()
        local size = math.max(12, math.floor(DB.characterRingSize / 4 + 0.5))
        if size ~= lastRingSize then
            characterRing:SetSize(size + 4, size + 4)
            markerBars[1]:SetSize(size + 4, 7)
            markerBars[2]:SetSize(7, size + 4)
            markerBars[3]:SetSize(size, 3)
            markerBars[4]:SetSize(3, size)
            lastRingSize = size
        end
    end


    local lastX, lastY
    local function refresh()
        if not DB then return end
        local s = DB.cursorSize or 48
        cr:SetSize(s, s)
        local cc = CLASS and RAID_CLASS_COLORS and RAID_CLASS_COLORS[CLASS]
        if cc then cr.t:SetVertexColor(cc.r, cc.g, cc.b, 0.9) else cr.t:SetVertexColor(1, 0.82, 0.2, 0.9) end
        if DB.characterRing then resizeCharacterRing() end
        characterRing:ClearAllPoints()
        characterRing:SetPoint("CENTER", UIParent, "CENTER", 0, DB.characterRingHeight + 56)
        if cc then
            markerBars[3]:SetColorTexture(cc.r, cc.g, cc.b, 1)
            markerBars[4]:SetColorTexture(cc.r, cc.g, cc.b, 1)
        end
        characterRing:SetShown(DB.characterRing == true and InCombatLockdown())
        lastX = nil
    end
    local markerEvents = CreateFrame("Frame")
    markerEvents:RegisterEvent("PLAYER_REGEN_DISABLED")
    markerEvents:RegisterEvent("PLAYER_REGEN_ENABLED")
    markerEvents:SetScript("OnEvent", function(_, event)
        characterRing:SetShown(DB ~= nil and DB.characterRing == true and event == "PLAYER_REGEN_DISABLED")
    end)
    DBagsAlertsState.cursorRefresh = refresh
    local drv = CreateFrame("Frame")
    drv:SetScript("OnUpdate", function()
        if not DB then return end
        local want = DB.cursor ~= false and not (IsMouselooking and IsMouselooking())
            and (not DB.cursorCombat or InCombatLockdown())
        if not want then
            if cr:IsShown() then cr:Hide() end
            return
        end
        if not cr:IsShown() then cr:Show() end
        local x, y = GetCursorPosition()
        if x ~= lastX or y ~= lastY then           -- only move it when the mouse moved
            lastX, lastY = x, y
            local sc = UIParent:GetEffectiveScale() or 1
            if sc <= 0 then sc = 1 end
            cr:ClearAllPoints()
            cr:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x / sc, y / sc)
        end
    end)
end   -- cursor ring

do   -- next-button partner (own block: Lua's 200 top-level locals limit)
    -- Another add-on can show the next button to press through BattleBuddyHUD. With both
    -- loaded, two next buttons flash side by side. One setting, "Suite layout: On / Off"
    -- (saved as DB.suiteMode), picks who shows it:
    --   "bb"  = Off: Battle Buddy shows its own cues (the default, nothing changes)
    --   "suite" = On: Battle Buddy hides its next + extra cues and the partner draws its
    --           icons in Battle Buddy's own spots. With a partner that knows the whole
    --           group (the partner's layout file) every piece is placed around the partner's button.
    --   "off" = an older saved choice; it counts as On.
    -- The cues only hide while the partner really has a button list for this character.
    -- Without the partner loaded nothing here does anything and no setting is shown.
    local MODES = { bb = "Off", suite = "On" }
    local spots, sizes, trims, listeners = {}, {}, {}, {}
    local hiding = false
    local function partner()
        local p = DBagsAlertsState.partner     -- the partner puts itself here when it loads
        return type(p) == "table" and p or nil
    end
    local function mode()
        local saved = DB and DB.suiteMode
        return (saved == "suite" or saved == "off") and "suite" or "bb"
    end
    -- Called by the layouts. pos = the layout's spot table ({x, y, size} each); nil = no spots.
    DRU.partnerPlace = function(pos, scale, dx, dy)
        wipe(sizes)
        if not pos or not partner() then return end
        for _, name in ipairs({ "next", "extra" }) do
            local p = pos[name]
            if p then
                local f = spots[name]
                if not f then f = CreateFrame("Frame", nil, main); spots[name] = f end
                f:ClearAllPoints(); f:SetScale(scale); f:SetSize(p[3], p[3])
                f:SetPoint("TOPLEFT", main, "TOPLEFT", (p[1] + dx) / scale, (p[2] + dy) / scale)
                f:SetFrameLevel(main:GetFrameLevel() + 10)
                f:Show()
                sizes[name] = p[3]
            end
        end
    end
    -- Hide or bring back the next + extra cues. Plain show/hide of our own frames, so it
    -- is fine in combat too. Eat / drink style reminders that share the extra spot stay.
    DRU.partnerApply = function()
        local p = partner()
        local hide = false
        if p and mode() ~= "bb" and type(p.IsDriving) == "function" then hide = p.IsDriving() and true or false end
        hiding = hide
        local sp = SPOT[CLASS]
        if DRU.suiteApply and DRU.suiteApply(hide) then
            -- the Suite layout hides cue by cue: only what the partner really shows
        elseif sp and ALERTS then
            local byKey = {}
            for _, a in ipairs(ALERTS) do byKey[a.key] = a end
            for _, keys in ipairs({ sp.next, sp.extra }) do
                for _, key in ipairs(keys) do
                    local a = byKey[key]
                    if a and a.root and key ~= "lowmana" and not DRU.REST_CUES[key] then
                        if hide then
                            if a.inSpot ~= false then a.partnerHid = true; a.inSpot = false; a.root:Hide() end
                        elseif a.partnerHid then
                            a.partnerHid = nil; a.inSpot = true
                            if not DB.off[key] then a.root:Show() end
                        end
                    end
                end
            end
        end
        for i = 1, #listeners do pcall(listeners[i]) end
    end
    local function setMode(new)
        if new == "off" then new = "suite" end    -- the older third choice
        if not DB or not MODES[new] then return false end
        DB.suiteMode = new
        layout()                                  -- the two looks place things differently (waits out a fight)
        DRU.partnerApply()
        local window = DBagsAlertsState.settingsFrame
        local b = window and window.controls and window.controls.suiteMode
        if b then b:SetText("Suite layout: " .. MODES[new]) end
        return true
    end
    DRU.suiteLabel = function() return "Suite layout: " .. MODES[mode()] end
    DRU.suiteCycle = function() setMode(mode() == "bb" and "suite" or "bb") end
    -- /bb suite [on | off | test]. Returns false when the partner is not loaded (the caller shows help).
    -- The older /bb next bb | off still works.
    DRU.suiteSlash = function(rest, cmd)
        if not partner() then return false end
        if cmd == "next" then
            if rest == "battle buddy" or rest == "buddy" or rest == "bb" then rest = "off"
            elseif rest == "off" then rest = "on" end
        end
        if rest == "test" then
            if not (DRU.suiteTest and DRU.suiteTest()) then say("Turn it on first: /bb suite on.") end
            return true
        end
        if rest == "on" then setMode("suite")
        elseif rest == "off" then setMode("bb")
        elseif rest ~= "" then say("Use /bb suite on, off or test.") return true end
        say("%s.", DRU.suiteLabel())
        return true
    end

    -- The small public table other add-ons can talk to.
    BattleBuddyHUD = {
        -- "bb" (Suite layout off) or "suite" (on)
        GetMode = mode,
        SetMode = setMode,
        -- true while Battle Buddy's next + extra cues are hidden
        IsHiding = function() return hiding end,
        -- "next" or "extra" -> frame, icon size. Nothing when this layout has no such spot.
        -- The frame sits exactly on the spot and moves and scales with the HUD.
        -- With the Suite layout up there are more: "now" ("next" is the same spot), "danger",
        -- "kick", "totem", "switches", "flurry".
        GetSpot = function(name)
            if DRU.suiteSpot then
                local g, size = DRU.suiteSpot(name)
                if g then return g, size end
            end
            local f = spots[name]
            if f and sizes[name] then return f, sizes[name] end
        end,
        -- true while the Suite layout is up: every partner piece has a spot of its own
        Suite = function() return (DRU.suiteOn and DRU.suiteOn()) and true or false end,
        -- true while /bb suite test lights every piece
        SuiteTesting = function() return (DRU.suiteTesting and DRU.suiteTesting()) and true or false end,
        -- Draw this HUD's icon frame (black line, colored edge, gold border) on a partner frame.
        Dress = function(frame)
            local t = trims[frame]
            if not t then
                t = { line = addBorder(frame, 0, 0, 0, 1, 1) }
                t.edgeFrame = CreateFrame("Frame", nil, frame)
                t.edgeFrame:SetPoint("TOPLEFT", 1, -1); t.edgeFrame:SetPoint("BOTTOMRIGHT", -1, 1)
                t.edge = addBorder(t.edgeFrame, 0, 0, 0, 0, 2)
                t.gold = goldFrame(frame, 4)
                trims[frame] = t
            end
            local level = frame:GetFrameLevel()
            t.edgeFrame:SetFrameLevel(level + 2); t.gold:SetFrameLevel(level + 2)
            colorBorder(t.line, 0, 0, 0, 1); t.edgeFrame:Show()
            colorBorder(t.edge, 0.45, 0.32, 0.66, DRU.lux and 1 or 0)
            t.gold:SetShown(classic())
        end,
        Undress = function(frame)
            local t = trims[frame]
            if not t then return end
            colorBorder(t.line, 0, 0, 0, 0); t.edgeFrame:Hide(); t.gold:Hide()
        end,
        -- fn() runs after every layout and every mode change
        OnChange = function(fn) if type(fn) == "function" then listeners[#listeners + 1] = fn end end,
        -- the partner says: my state changed (turned on or off, new spec)
        Refresh = function() if DB then DRU.partnerApply() end end,
    }
    -- What the partner's layout file needs from this file (it cannot have new locals here: the 200 limit).
    DBagsAlertsState.suiteHooks = {
        main = main, spots = SPOT, spell = spell, say = say, layout = layout, setLevels = setLevels,
        styleText = styleText, addBorder = addBorder, colorBorder = colorBorder, font = FONT, media = MEDIA,
        barTex = BAR_TEX, partner = partner, mode = mode,
        -- a Seal or Blessing is timed under its group ("SEAL"), not under its own name
        buffLeft = function(name) return timeLeft(GROUP_OF[name] or name) end,
        durationOf = durationOf,
        secret = secret, plain = plain,
        class = function() return CLASS end,
        cds = function() return CD_SPELLS end,
        timed = function(name) return GROUP_OF[name] ~= nil end,      -- a buff / shout this file times itself
        alerts = function() return ALERTS end,
        notify = function() for i = 1, #listeners do pcall(listeners[i]) end end,
        test = function(seconds) testUntil = GetTime() + seconds end,
        -- Sunder Armor on your target: stacks and seconds left, the same numbers the Sunder cue uses
        sunder = function()
            local d = durationOf("Sunder Armor")
            local s = sunder[targetKey()]
            local on = s and GetTime() - s.last < d
            local n, left = on and s.n or 0, on and d - (GetTime() - s.last) or nil
            local real, aura = targetDebuff("Sunder Armor")
            if real == "off" then return 0, nil end
            if real == "on" then
                n = plain(aura.applications, n) or n
                local exp = plain(aura.expirationTime, nil)
                if exp and exp > 0 then left = exp - GetTime() end
            end
            return n, left
        end,
    }
end   -- next-button partner

do   -- events block (own scope: Lua's 200 top-level locals limit)
---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
-- How it runs (copied from smooth addons): events mark what changed; work happens
-- once, on the next frame. Alerts: at most 10x a second, and only when something
-- changed - plus a slow check (3x a second in a fight, 2x out) for timers running out.
local elapsed, auraDirty, errShown = 0, false, false
local alertsDirty, lastAlerts = true, 0
local spellsDirty, spellsAt = false, 0

local function run(f)
    local ok, err = pcall(f)
    if not ok and DBagsAlertsDebug then DBagsAlertsDebug.record("Core update: " .. tostring(err)) end
    if not ok and not errShown then   -- report once, never spam
        errShown = true
        say("|cffff5555error:|r %s", tostring(err))
    end
end

local function rebuildSpells()
    local before = 0
    for _, id in pairs(spell) do before = before + id end
    buildSpells()
    findNearSpell()
    wipe(durCache)
    local after = 0
    for _, id in pairs(spell) do after = after + id end
    if after ~= before then          -- only redo the layout when your spells really changed
        for _, a in ipairs(ALERTS) do a.iconName = nil end
        layout()
    end
    DRU.cdmSetup()
end

DRU.hpAge = 0
main:SetScript("OnUpdate", function(_, dt)
    if not DB then return end
    if barsDirty.health then barsDirty.health = false; run(updateHealth) end
    if barsDirty.power then barsDirty.power = false; run(updatePower) end
    if barsDirty.threat then barsDirty.threat = false; run(updateThreat) end
    if tDirty.all then
        tDirty.all, tDirty.hp, tDirty.pw, tDirty.tot = false, false, false, false
        run(updateTarget)
    else
        if tDirty.hp then tDirty.hp = false; run(updateTargetHealth) end
        if tDirty.pw then tDirty.pw = false; run(updateTargetPower) end
        if tDirty.tot then tDirty.tot = false; run(updateToT) end
    end
    if tDirty.castP then tDirty.castP = false; run(function() refreshCast(castPlayer, "player", false) end) end
    if tDirty.castT then tDirty.castT = false; run(function() refreshCast(tf.cast, "target", true) end) end
    -- the game can hold back the target's health event for a moment (the nameplate showed 75%
    -- while this frame still said 81%): read it again ten times a second as well
    DRU.hpAge = DRU.hpAge + dt
    if DRU.hpAge >= 0.1 then DRU.hpAge = 0; if tf:IsShown() then run(updateTargetHealth) end end
    elapsed = elapsed + dt
    if elapsed < 0.1 then return end
    local now = GetTime()
    local fight = ctx.combat or ctx.hostile
    if not alertsDirty and now - lastAlerts < (fight and 0.33 or 0.5) then return end
    elapsed, alertsDirty, lastAlerts = 0, false, now
    if spellsDirty and now - spellsAt > 0.5 and not InCombatLockdown() then
        spellsDirty = false
        run(rebuildSpells)
    end
    if auraDirty and not InCombatLockdown() then auraDirty = false; readAll() end
    if DRU.cdmDirty and not InCombatLockdown() then run(DRU.cdmSetup) end
    run(update)
end)

-- Swing bar: its own every-frame driver so it slides smoothly (one SetValue per frame).
local swingDriver = CreateFrame("Frame")
local rangeAt = 0
swingDriver:SetScript("OnUpdate", function(_, dt)
    if not DB then return end
    updateSwing()
    fadeCDs(dt)
    local now = GetTime()
    if now - rangeAt >= 0.1 then rangeAt = now; run(updateRange) end   -- range dot keeps up as you move
end)

-- Druid: power type follows the form (mana / rage / energy)
DRU.refreshPower = function()
    if CLASS ~= "DRUID" then return end
    local p = plain(UnitPowerType("player"), POWER)
    local id = plain(GetShapeshiftFormID and GetShapeshiftFormID(), nil)
    local form = DRU.FORM[id or 0] or "caster"
    local powerChanged = type(p) == "number" and p ~= POWER
    if not powerChanged and form == DRU.layoutForm then return end
    if powerChanged then POWER = p end
    barsDirty.power = true
    pcall(layout)
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function(self, event, ...)
    if event == "PLAYER_LOGIN" then
        local _, class = UnitClass("player")
        if not CLASS_ALERTS[class] then main:Hide(); return end
        CLASS, ALERTS, CD_SPELLS = class, CLASS_ALERTS[class], CLASS_CDS[class]
        POWER = (class == "PALADIN" or class == "WARLOCK" or class == "PRIEST" or class == "MAGE"
            or class == "HUNTER" or class == "SHAMAN") and MANA or RAGE
        if class == "ROGUE" then POWER = DRU.ENERGY end
        if class == "DRUID" then POWER = plain(UnitPowerType("player"), MANA) or MANA end
        if POWER == MANA then rageBar:SetStatusBarColor(0.15, 0.4, 1) end
        DBagsAlertsState.alerts = ALERTS
        -- Was "ProtAlerts": take its settings once, then turn the old addon off
        -- (both at once = two of everything on screen).
        if not DBagsAlertsDB and type(ProtAlertsDB) == "table" then DBagsAlertsDB = CopyTable(ProtAlertsDB) end
        local A = C_AddOns or {}
        local loaded = (A.IsAddOnLoaded or IsAddOnLoaded or function() return false end)("ProtAlerts")
        if loaded then
            pcall(A.DisableAddOn or DisableAddOn, "ProtAlerts")
            say("|cffff5555The old ProtAlerts addon is now turned off. Type /reload once.|r")
        end
        DBagsAlertsDB = DBagsAlertsDB or {}
        DB = DBagsAlertsDB
        if DB.characterRingZoom == nil and DB.characterRingSize == 132 then
            DB.characterRingSize = DEFAULTS.characterRingSize
        end
        for k, v in pairs(DEFAULTS) do if DB[k] == nil then DB[k] = type(v) == "table" and CopyTable(v) or v end end
        buildSpells()
        findNearSpell()
        layout()
        self:RegisterEvent("SPELLS_CHANGED")
        self:RegisterEvent("LEARNED_SPELL_IN_SKILL_LINE")
        self:RegisterEvent("PLAYER_REGEN_ENABLED")
        self:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
        self:RegisterUnitEvent("UNIT_AURA", "player", "target")
        -- "something changed" events: they only set flags; the work happens once per frame
        local function reg(e, u1, u2)
            if u1 then pcall(self.RegisterUnitEvent, self, e, u1, u2) else pcall(self.RegisterEvent, self, e) end
        end
        reg("UNIT_HEALTH", "player", "target", "targettarget"); reg("UNIT_MAXHEALTH", "player", "target", "targettarget")
        reg("UNIT_POWER_FREQUENT", "player", "target"); reg("UNIT_MAXPOWER", "player", "target")
        reg("UNIT_TARGET", "target")
        for _, e in ipairs({ "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_DELAYED", "UNIT_SPELLCAST_CHANNEL_UPDATE" }) do
            reg(e, "player", "target")
        end
        reg("UNIT_THREAT_LIST_UPDATE"); reg("UNIT_THREAT_SITUATION_UPDATE")
        reg("PLAYER_TARGET_CHANGED"); reg("PLAYER_REGEN_DISABLED")
        reg("SPELL_UPDATE_COOLDOWN"); reg("SPELL_UPDATE_USABLE")
        reg("NAME_PLATE_UNIT_ADDED"); reg("NAME_PLATE_UNIT_REMOVED")
        reg("UPDATE_SHAPESHIFT_FORM"); reg("UNIT_DISPLAYPOWER", "player")
        for _, e in ipairs({ "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_INTERRUPTED",
            "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_CHANNEL_STOP" }) do reg(e, "player", "target") end
        swing.hasEvent = pcall(self.RegisterEvent, self, "PLAYER_SWING")
        pcall(self.RegisterUnitEvent, self, "UNIT_COMBAT", "player", "target")
        pcall(self.RegisterUnitEvent, self, "UNIT_ATTACK_SPEED", "player")
        pcall(self.RegisterUnitEvent, self, "UNIT_RANGEDDAMAGE", "player")
        reg("START_AUTOREPEAT_SPELL"); reg("STOP_AUTOREPEAT_SPELL")
        reg("PLAYER_EQUIPMENT_CHANGED")
        readSpeed()
        readAll()
        DRU.cdmSetup()
        hideBlizzard()
        if DBagsAlertsState.cursorRefresh then DBagsAlertsState.cursorRefresh() end
        DRU.applyHelperSize()
        say("%s loaded. /bb for settings.",
            CLASS == "PALADIN" and (DB.tank and "Paladin (tank)" or "Paladin (damage)")
            or CLASS == "DRUID" and "Druid" or CLASS == "WARLOCK" and "Warlock" or CLASS == "PRIEST" and "Priest"
            or CLASS == "MAGE" and "Mage" or CLASS == "HUNTER" and "Hunter" or CLASS == "ROGUE" and "Rogue"
            or CLASS == "SHAMAN" and "Shaman" or "Warrior")
        return
    end
    alertsDirty = true                 -- every event below can change what should light up
    if event == "SPELLS_CHANGED" or event == "LEARNED_SPELL_IN_SKILL_LINE" then
        -- fires a lot (stance swaps...): rebuild once, half a second after it settles
        spellsDirty, spellsAt = true, GetTime()
    elseif event == "UPDATE_SHAPESHIFT_FORM" or event == "UNIT_DISPLAYPOWER" then
        DRU.refreshPower()
    elseif event == "UNIT_HEALTH" or event == "UNIT_MAXHEALTH" then
        local unit = ...
        if unit == "target" then tDirty.hp = true elseif unit == "targettarget" then tDirty.tot = true else barsDirty.health = true end
    elseif event == "UNIT_POWER_FREQUENT" or event == "UNIT_MAXPOWER" then
        local unit, ptype = ...
        if unit == "target" then tDirty.pw = true
        else
            barsDirty.power = true
            if ptype == "RAGE" then onRage() end
        end
    elseif event == "UNIT_TARGET" then
        tDirty.tot = true
    elseif event == "NAME_PLATE_UNIT_REMOVED" and DRU.forgetPlate then
        DRU.forgetPlate(...)
    elseif event == "PLAYER_TARGET_CHANGED" then
        DRU.targetAuraCache = {}
        barsDirty.threat = true
        tDirty.all = true
        -- if the game hides mob IDs, all mobs share one memory slot: wipe it for the new mob
        rendAt["?"], sunder["?"], lastDebuff = nil, nil, nil
        for _, t in pairs(DRU.dotAt) do t["?"] = nil end
    elseif event == "UNIT_THREAT_LIST_UPDATE" or event == "UNIT_THREAT_SITUATION_UPDATE" then
        barsDirty.threat = true
        tDirty.tot = true
    elseif event:find("^UNIT_SPELLCAST_") and event ~= "UNIT_SPELLCAST_SUCCEEDED" then
        local unit, castGUID = ...
        if event == "UNIT_SPELLCAST_START" and unit == "player" and castGUID ~= nil and not secret(castGUID) then
            DRU.pendingKey[castGUID] = castKey() or false
        end
        if unit == "player" then tDirty.castP = true elseif unit == "target" then tDirty.castT = true end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local _, castGUID, spellID = ...
        local key   -- nil = look now; false = started on a mob we can't tell apart
        if castGUID ~= nil and not secret(castGUID) then
            key = DRU.pendingKey[castGUID]
            DRU.pendingKey[castGUID] = nil
        end
        onCast(spellID, key)
    elseif event == "PLAYER_SWING" then
        onSwing(...)
    elseif event == "UNIT_COMBAT" then
        local unit, action, _, amount, school = ...
        if unit == "target" then onTargetCombat(action, amount, school) else onUnitCombat(...) end
    elseif event == "UNIT_ATTACK_SPEED" or event == "UNIT_RANGEDDAMAGE" then
        onAttackSpeed()
    elseif event == "START_AUTOREPEAT_SPELL" or event == "STOP_AUTOREPEAT_SPELL" then
        -- Wait for a real shot event; starting Shoot does not mean a shot landed.
        swing.ranged = event == "START_AUTOREPEAT_SPELL"
        swing.start, swing.dur = 0, 0
        readSpeed()
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        local slot = ...
        if slot == 16 or slot == 18 then
            swing.start, swing.dur = 0, 0
            swing.speed, swing.rangedSpeed = nil, nil
            readSpeed()
        end
    elseif event == "UNIT_AURA" then
        if ... == "target" then DRU.targetAuraCache = {} end
        auraDirty = true          -- read once on the next tick, not on every aura event
    elseif event == "PLAYER_REGEN_ENABLED" then
        wipe(DRU.pendingKey)
        if DRU.layoutPending then layout() end
        if DRU.applyHelperSize then DRU.applyHelperSize() end
        readAll()
        DRU.cdmDirty = true           -- learned lengths may have changed the seconds we watch for
        if event == "PLAYER_REGEN_ENABLED" then readSpeed() end
    end
end)

---------------------------------------------------------------------------
-- "ATTACK!" reminder: you are in a fight, an enemy is targeted and in reach, and your
-- auto-attack is off. Display only: the game does not let an addon start attacking for you.
-- Auto-attack on/off comes from the game's own events (PLAYER_ENTER_COMBAT / PLAYER_LEAVE_COMBAT).
-- Anything the game hides in combat is never compared: it goes to a nested gate frame as an
-- alpha, or the reminder stays quiet.
-- (Built inside a function: the main file is at Lua's limit of 200 locals.)
---------------------------------------------------------------------------
DRU.attackBuild = function()
    local A = { on = nil, casting = false, since = nil, lit = false, soundAt = 0, placing = false }
    DBagsAlertsState.attack = A
    DRU.attack = A
    local ATTACK = 6603                     -- the Attack "spell"
    local MELEE = { WARRIOR = true, ROGUE = true, PALADIN = true, SHAMAN = true, DRUID = true }

    -- `f` holds the place, size and opacity you picked; the gates hide it for hidden answers;
    -- `body` does the pulsing so the pulse never overrides your opacity.
    local f = CreateFrame("Frame", "DBagsAlertsAttackAlert", UIParent)
    f:SetSize(84, 84); f:SetFrameStrata("HIGH"); f:Hide()
    f:SetMovable(true); f:SetClampedToScreen(true); f:RegisterForDrag("LeftButton"); f:EnableMouse(false)
    A.frame = f
    f.gates = {}
    local parent = f
    for i = 1, 4 do
        local g = CreateFrame("Frame", nil, parent); g:SetAllPoints()
        f.gates[i] = g; parent = g
    end
    local body = CreateFrame("Frame", nil, parent); body:SetAllPoints()
    f.body = body
    f.icon = body:CreateTexture(nil, "ARTWORK"); f.icon:SetAllPoints(); f.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    addBorder(body, 0, 0, 0, 1, 2)
    f.glow = body:CreateTexture(nil, "OVERLAY"); f.glow:SetPoint("CENTER"); f.glow:SetSize(84 / 0.64, 84 / 0.64)
    f.glow:SetTexture(MEDIA .. "ProcGlow.tga"); f.glow:SetBlendMode("ADD"); f.glow:SetVertexColor(1, 0.25, 0.2)
    f.word = body:CreateFontString(nil, "OVERLAY"); styleText(f.word, 30, 1, 0.82, 0)
    f.word:SetPoint("TOP", f, "BOTTOM", 0, -6)
    f.pulse = body:CreateAnimationGroup(); f.pulse:SetLooping("BOUNCE")
    do
        local a = f.pulse:CreateAnimation("Alpha"); a:SetFromAlpha(1); a:SetToAlpha(0.55); a:SetDuration(0.45)
    end

    local function pick(value, lo, hi, default)
        return math.max(lo, math.min(hi, tonumber(value) or default))
    end
    local function word()
        local other = DBagsAlertsLocale
        return other and other.T("ATTACK!") or "ATTACK!"
    end
    local function setIcon()
        local ok, tex = pcall(C_Spell.GetSpellTexture, ATTACK)
        if not ok or tex == nil or secret(tex) then tex = "Interface\\Icons\\INV_Sword_04" end
        f.icon:SetTexture(tex)
    end
    function A.apply()
        if not DB then return end
        local scale = (tonumber(DB.scale) or 1) * pick(DB.attackBigSize, 0.5, 3, 1)
        f:SetScale(scale)
        f:ClearAllPoints()
        local sx, sy = pick(DB.attackBigX, -1000, 1000, 0), pick(DB.attackBigY, -600, 600, 250)
        -- the Suite layout: far above the partner's button, moving with the group
        if not (DRU.suiteAnchor and DRU.suiteAnchor(f, "attack", scale, sx, sy - 250)) then
            f:SetPoint("CENTER", UIParent, "CENTER", sx / scale, sy / scale)
        end
        f:SetAlpha(pick(DB.attackBigAlpha, 0.2, 1, 1))
    end
    local function hide()
        A.since = nil
        if A.lit then A.lit = false; f.pulse:Stop(); f:Hide() end
    end
    -- Settings preview: shows it so you can see your changes and drag it.
    function A.isPlacing() return A.placing end
    function A.place(on)
        on = on and true or false
        if on == A.placing then if on then A.apply() end return end
        A.placing = on
        A.lit = false; A.since = nil
        f:EnableMouse(on)
        if on then
            A.apply(); setIcon()
            for i = 1, 4 do f.gates[i]:SetAlpha(1) end
            -- (the Suite layout keeps it in its block: shown, not dragged)
            f.word:SetText("DRAG ME")
            f:Show(); f.pulse:Play()
        else
            f.pulse:Stop(); f:Hide()
        end
    end
    f:SetScript("OnDragStart", function(self) if A.placing then self:StartMoving() end end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if self.SetUserPlaced then self:SetUserPlaced(false) end   -- we save the place ourselves
        local x, y = self:GetCenter()
        local midX, midY = UIParent:GetCenter()
        local mine, screen = self:GetEffectiveScale(), UIParent:GetEffectiveScale()
        if DRU.suiteDrop and DRU.suiteDrop(self) then      -- the Suite layout keeps its own place for it
        elseif x and y and midX and midY and mine and screen and screen > 0 then
            DB.attackBigX = math.floor(x * mine / screen - midX + 0.5)
            DB.attackBigY = math.floor(y * mine / screen - midY + 0.5)
        end
        A.apply()
        if A.moved then A.moved() end
    end)

    -- true = attacking, false = not attacking, nil = the game will not say (stay quiet)
    local function attacking()
        if A.on == true then return true end
        local ok, cur = pcall(IsCurrentSpell, ATTACK)
        local known = ok and cur ~= nil and not secret(cur)
        if known and cur == true then return true end
        if A.on == false then return false end
        if known and cur == false then return false end
        return nil
    end
    A.attacking = attacking
    local function casting()
        local ok1, cast = pcall(UnitCastingInfo, "player")
        local ok2, channel = pcall(UnitChannelInfo, "player")
        if ok1 and ok2 and not secret(cast) and not secret(channel) then return cast ~= nil or channel ~= nil end
        return A.casting           -- hidden: go by the cast events we saw
    end
    local function meleeMinded()
        if not MELEE[CLASS] then return false end
        if CLASS == "DRUID" then return ctx.form == "cat" or ctx.form == "bear" end
        if CLASS == "SHAMAN" then      -- Elemental casts from range
            return not ((DRU.passive["Elemental Focus"] or spell["Lightning Mastery"] or spell["Elemental Mastery"]) and not spell["Stormstrike"])
        end
        return true
    end
    local function yes(v) return v ~= nil and not secret(v) and v ~= false end   -- a plain "yes"

    local st = { ok = true, n = 0 }
    local function check()
        st.ok, st.n = true, 0
        st[1], st[2], st[3], st[4] = nil, nil, nil, nil
        if not DB or DB.attackNag == false or not meleeMinded() then return false end
        if not InCombatLockdown() then return false end
        if plain(UnitExists("target"), false) ~= true then return false end
        if attacking() ~= false then return false end
        if casting() then return false end
        if IsMounted and yes(IsMounted()) then return false end
        if UnitIsDeadOrGhost and yes(UnitIsDeadOrGhost("player")) then return false end
        if IsStealthed and yes(IsStealthed()) then return false end
        if HasFullControl then               -- stunned, feared, charmed: nothing you can do
            local ok, free = pcall(HasFullControl)
            if ok and not secret(free) and free == false then return false end
        end
        -- enemy and alive: plain answers are checked, hidden ones go to the gate frames
        need(st, UnitCanAttack("player", "target"))
        need(st, UnitIsDead("target"), true)
        return st.ok
    end

    local function update()
        if not DB then return end
        local ok = check()
        if A.placing then
            if not ok then return end
            A.place(false)                   -- a real lapse takes over from the settings preview
        end
        if not ok then hide() return end
        local now = GetTime()             -- no wait: shows the moment you fight without attacking
        for i = 1, 4 do
            if st[i] then safeAlpha(f.gates[i], st[i]) else f.gates[i]:SetAlpha(1) end
        end
        if A.lit then return end
        A.lit = true
        A.apply(); setIcon()
        f.word:SetText(word())
        f:Show(); f.pulse:Play()
        -- one sound per lapse, only when nothing about it is hidden (same rule as danger alerts)
        if st.n == 0 and (DB.sound or DB.voice) and now > A.soundAt then
            A.soundAt = now + 3
            local spoken = DB.voice and DRU.speak and DRU.speak("Attack")
            if DB.sound and not spoken and PlaySound and SOUNDKIT and SOUNDKIT.RAID_WARNING then
                PlaySound(SOUNDKIT.RAID_WARNING, "Master")
            end
        end
    end
    A.update = update

    local watch = CreateFrame("Frame")
    for _, e in ipairs({ "PLAYER_ENTER_COMBAT", "PLAYER_LEAVE_COMBAT", "PLAYER_ENTERING_WORLD",
                         "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PLAYER_TARGET_CHANGED" }) do
        pcall(watch.RegisterEvent, watch, e)
    end
    for _, e in ipairs({ "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_FAILED",
                         "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_CHANNEL_STOP" }) do
        pcall(watch.RegisterUnitEvent, watch, e, "player")
    end
    pcall(watch.RegisterUnitEvent, watch, "UNIT_HEALTH", "target")
    watch:SetScript("OnEvent", function(_, event, unit)
        if event == "PLAYER_ENTER_COMBAT" then A.on = true
        elseif event == "PLAYER_LEAVE_COMBAT" then A.on = false
        elseif event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_REGEN_ENABLED" then
            -- no word from the game yet and no fight going on: you are not attacking
            if A.on == nil and not InCombatLockdown() then A.on = false end
        elseif event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_CHANNEL_START" then
            if plain(unit, nil) == "player" then A.casting = true end
        elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_INTERRUPTED"
            or event == "UNIT_SPELLCAST_CHANNEL_STOP" then
            if plain(unit, nil) == "player" then A.casting = false end
        end
        if DB and not pcall(update) then hide() end
    end)
    local wait = 0
    watch:SetScript("OnUpdate", function(_, dt)
        wait = wait + dt
        if wait < 0.1 then return end
        wait = 0
        if DB and not pcall(update) then hide() end
    end)
end
DRU.attackBuild(); DRU.attackBuild = nil

---------------------------------------------------------------------------
-- Totem bar (Shaman). Four big icons in Earth, Fire, Water, Air order for the totems that are
-- down, each with the time left under it. It sits under the HUD. The point: see at a glance when
-- you walked away from a buff totem. Green edge = its buff is on you. Red, grey and "FAR" = you
-- are out of its range. A totem with no buff (Searing, Magma, Tremor ...) never says FAR.
--
-- In a fight the game hides totems, buffs, spell names and icons from add-ons. So:
--   * WHICH totem and its TIME come from your own cast. The cast's spell id stays plain, and the
--     id -> totem table and the icons are made out of combat (never by spell name in a fight).
--   * A hidden totem we did not see you cast gets the game's own icon and time, handed straight
--     to the icon (never read). No icon from the game = no slot. Never a "?".
--   * "Far", best answer first: the Cooldown Manager (if the buff is in Tracked Buffs); how far
--     you are from the spot where you dropped it; else the icon stays plain, never a guess.
--     Buffs themselves are only read out of combat.
-- DISPLAY ONLY: it never casts or drops a totem. Facts and ids: TOTEM-RESEARCH.md.
-- (Built inside a function: the main file is at Lua's limit of 200 locals.)
---------------------------------------------------------------------------
DRU.totemBuild = function()
    local T = { slots = {}, placing = false, warn = false, soundAt = 0, nextWarn = 0,
                ids = {}, icons = {}, len = {}, unknown = {}, stale = true, learnAt = 0 }
    DBagsAlertsState.totems = T
    DRU.totems = T
    local ORDER = { 2, 1, 3, 4 }            -- game slots are 1 Fire, 2 Earth, 3 Water, 4 Air
    local ELEMENT = { [1] = "FIRE", [2] = "EARTH", [3] = "WATER", [4] = "AIR" }
    -- one fixed icon per element: the Settings preview, and a totem whose own icon is not known
    local ELEMENT_ICON = { [1] = "Interface\\Icons\\Spell_Fire_SearingTotem",
                           [2] = "Interface\\Icons\\Spell_Nature_StrengthOfEarthTotem02",
                           [3] = "Interface\\Icons\\Spell_Nature_ManaRegenTotem",
                           [4] = "Interface\\Icons\\Spell_Nature_Windfury" }
    local RANGE = 30                        -- yards: every buff totem in Forever (Wowhead tooltips)
    local FAR_WAIT, WARN_SHOWN, WARN_GAP = 1.5, 5, 10
    local SIZE, GAP = 46, 6                 -- as big as the HUD's top row icons
    -- slot = element, id = rank 1 cast (for the name in other languages), cast = the cast per rank,
    -- buff = the aura's name, ids = the aura on you per rank, len = seconds when not the usual 5 min.
    local INFO = {
        ["Strength of Earth Totem"] = { slot = 2, id = 8075, cast = { 8075, 8160, 8161, 10442, 25361 },
                                        buff = "Strength of Earth", ids = { 8076, 8162, 8163, 10441, 25362 } },
        ["Stoneskin Totem"] = { slot = 2, id = 8071, cast = { 8071, 8154, 8155, 10406, 10407, 10408 },
                                buff = "Stoneskin", ids = { 8072, 8156, 8157, 10403, 10404, 10405 } },
        ["Tremor Totem"] = { slot = 2, id = 8143, cast = { 8143 } },
        ["Stoneclaw Totem"] = { slot = 2, id = 5730, cast = { 5730, 6390, 6391, 6392, 10427, 10428 }, len = 15 },
        ["Earthbind Totem"] = { slot = 2, id = 2484, cast = { 2484 }, len = 45 },
        ["Decoy Totem"] = { slot = 2, id = 425874, cast = { 425874 }, len = 10 },
        ["Searing Totem"] = { slot = 1, id = 3599, cast = { 3599, 6363, 6364, 6365, 10437, 10438 }, len = 30 },
        ["Magma Totem"] = { slot = 1, id = 8190, cast = { 8190, 10585, 10586, 10587 }, len = 20 },
        ["Flametongue Totem"] = { slot = 1, id = 8227, cast = { 8227, 8249, 10526, 16387 },
                                  buff = "Flametongue Totem", ids = { 8230, 8250, 10521 } },
        ["Frost Resistance Totem"] = { slot = 1, id = 8181, cast = { 8181, 10478, 10479 },
                                       buff = "Frost Resistance", ids = { 8182, 10476, 10477 } },
        ["Mana Spring Totem"] = { slot = 3, id = 5675, cast = { 5675, 10495, 10496, 10497 },
                                  buff = "Mana Spring", ids = { 5677, 10491, 10493, 10494 } },
        ["Healing Stream Totem"] = { slot = 3, id = 5394, cast = { 5394, 6375, 6377, 10462, 10463 },
                                     buff = "Healing Stream", ids = { 5672, 6371, 6372, 10460, 10461 } },
        ["Mana Tide Totem"] = { slot = 3, id = 16190, cast = { 16190, 17354, 17359, 1325256 },
                                buff = "Mana Tide", ids = { 16191, 17355, 17360, 1325257 }, len = 12 },
        ["Fire Resistance Totem"] = { slot = 3, id = 8184, cast = { 8184, 10537, 10538 },
                                      buff = "Fire Resistance", ids = { 8185, 10534, 10535 } },
        ["Poison Cleansing Totem"] = { slot = 3, id = 8166, cast = { 8166 } },
        ["Disease Cleansing Totem"] = { slot = 3, id = 8170, cast = { 8170 } },
        -- Forever: Windfury Totem is a buff on you (an area aura), so it works with Windfury Weapon.
        -- weapon = the old Classic way (a short weapon enchant), kept as a second look only.
        ["Windfury Totem"] = { slot = 4, id = 8512, cast = { 8512, 10613, 10614 },
                               buff = "Windfury Totem", ids = { 8515, 10609, 10612 },
                               weapon = { [1783] = true, [563] = true, [564] = true } },
        ["Grace of Air Totem"] = { slot = 4, id = 8835, cast = { 8835, 10627, 25359 },
                                   buff = "Grace of Air", ids = { 8836, 10626, 25360 } },
        ["Grounding Totem"] = { slot = 4, id = 8177, cast = { 8177 }, buff = "Grounding Totem",
                                also = "Grounding Totem Effect", ids = { 8178 }, len = 45 },
        ["Windwall Totem"] = { slot = 4, id = 15107, cast = { 15107, 15111, 15112 },
                               buff = "Windwall", ids = { 15108, 15109, 15110 } },
        ["Nature Resistance Totem"] = { slot = 4, id = 10595, cast = { 10595, 10600, 10601 },
                                        buff = "Nature Resistance", ids = { 10596, 10598, 10599 } },
        ["Tranquil Air Totem"] = { slot = 4, buff = "Tranquil Air", ids = { 25909 } },
        ["Sentry Totem"] = { slot = 4, id = 6495, cast = { 6495 } },
    }
    T.INFO = INFO
    T.elementIcon, T.order = ELEMENT_ICON, ORDER
    local RECALL, CALL = "Totemic Recall", "Totemic Call"

    local function tr(s)
        local other = DBagsAlertsLocale
        return other and other.T(s) or s
    end
    local function pick(value, lo, hi, default)
        return math.max(lo, math.min(hi, tonumber(value) or default))
    end
    -- Debug recording (/bb debug): one short line per totem event, newest 60, so the saved file
    -- shows what the game let us read. Only plain words and numbers go in.
    local function debugOn()
        local c = DB and DB.debugLog
        return type(c) == "table" and c.enabled == true
    end
    local function log(fmt, ...)
        if not debugOn() then return end
        local c = DB.debugLog
        c.events = c.events or {}
        while #c.events >= 60 do table.remove(c.events, 1) end
        c.events[#c.events + 1] = string.format("%.1f totem " .. fmt, GetTime(), ...)
    end
    local function spellName(id)
        if not (id and C_Spell and C_Spell.GetSpellName) then return nil end
        local ok, name = pcall(C_Spell.GetSpellName, id)
        if ok and type(name) == "string" and not secret(name) and name ~= "" then return name end
        return nil
    end
    -- the game's own names (other languages): totem name -> our key. Filled out of combat.
    local alias = { by = {} }
    -- "Strength of Earth Totem II" (the game adds the rank) -> "Strength of Earth Totem", its row
    local function lookup(name)
        if type(name) ~= "string" or secret(name) or name == "" then return nil end
        if INFO[name] then return name, INFO[name] end
        local by = alias.by
        if by[name] then return by[name], INFO[by[name]] end
        for key, info in pairs(INFO) do
            if name:find(key, 1, true) == 1 then return key, info end
        end
        for other, key in pairs(by) do
            if name:find(other, 1, true) == 1 then return key, INFO[key] end
        end
        return nil
    end
    -- a readable spell name -> totem key, or RECALL / CALL
    local function keyOf(name)
        if type(name) ~= "string" or secret(name) then return nil end
        if name == RECALL or name == alias.recall then return RECALL end
        if name == CALL or name == alias.call then return CALL end
        return (lookup(name))
    end
    -- The cast ids we know from the research table. Plain numbers, so they work from the first
    -- moment, even after a /reload in the middle of a fight.
    T.fixed = { [36936] = RECALL, [437009] = CALL }
    for key, info in pairs(INFO) do
        for _, id in ipairs(info.cast or {}) do T.fixed[id] = key end
    end
    for id, key in pairs(T.fixed) do T.ids[id] = key end
    -- Out of combat only: spell id -> totem (every rank), each totem's icon and length, the names
    -- in your language, and the totem buffs handed to the Cooldown Manager reader. In a fight the
    -- game hides spell names and icons, so none of this can be asked for then.
    local function learn(now)
        if InCombatLockdown() or not DB then return end
        T.stale, T.learnAt = false, now + 1
        local ids, by, known = {}, {}, {}
        local function add(id, key)
            if type(id) == "number" and not secret(id) and key then ids[id] = key end
        end
        alias.recall, alias.call = spellName(36936), spellName(437009)
        for key, info in pairs(INFO) do
            local name = spellName(info.id)
            if name and not INFO[name] then by[name] = key end
            info.own = info.ids and spellName(info.ids[1]) or info.own
        end
        alias.by = by
        for id, key in pairs(DB.totemIds or {}) do                 -- ids seen in earlier casts
            if INFO[key] or key == RECALL or key == CALL then add(id, key) end
        end
        for id, key in pairs(T.fixed) do ids[id] = key end
        -- your spellbook: every totem and rank it lists
        pcall(function()
            local B = C_SpellBook
            if not (B and B.GetNumSpellBookSkillLines) then return end
            local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0
            for line = 1, B.GetNumSpellBookSkillLines() do
                local l = B.GetSpellBookSkillLineInfo(line)
                if l then
                    for i = l.itemIndexOffset + 1, l.itemIndexOffset + l.numSpellBookItems do
                        local item = B.GetSpellBookItemInfo(i, bank)
                        local key = item and not item.isPassive and keyOf(item.name)
                        if key then
                            add(item.spellID, key)
                            if INFO[key] then known[key] = plain(item.spellID, nil) end
                        end
                    end
                end
            end
        end)
        for name, id in pairs(spell) do
            local key = keyOf(name)
            if key then
                add(id, key)
                if INFO[key] then known[key] = id end
            end
        end
        T.ids, T.known = ids, known
        for key, info in pairs(INFO) do
            local id = known[key] or info.id
            if id and C_Spell and C_Spell.GetSpellTexture then
                local ok, tex = pcall(C_Spell.GetSpellTexture, id)
                if ok and tex ~= nil and not secret(tex) then T.icons[key] = tex end
            end
            -- "Lasts 5 min." / "for 30 sec" in the spell's own text (rank and talents counted)
            if known[key] and C_Spell and C_Spell.GetSpellDescription then
                local ok, d = pcall(C_Spell.GetSpellDescription, known[key])
                if ok and type(d) == "string" and not secret(d) then
                    local n, unit = d:match("[Ll]asts (%d+) (%a+)")
                    if not n then n, unit = d:match("for (%d+) (%a+)") end
                    n = tonumber(n)
                    if n and unit and unit:find("^min") then n = n * 60 elseif not (unit and unit:find("^sec")) then n = nil end
                    if n and n >= 5 and n <= 900 then T.len[key] = n end
                end
            end
            -- the totem's buff, for the Cooldown Manager reader (the list is rebuilt at the next quiet moment)
            if info.buff and known[key] then
                local id2 = "player:" .. info.buff
                if not (DRU.cdmExtra[id2] and DRU.cdmExtra[id2].ids) then
                    local x = { key = info.buff, unit = "player", names = { info.buff }, ids = {} }
                    for _, n in pairs({ key, info.also, info.own }) do
                        if n ~= info.buff then x.names[#x.names + 1] = n end
                    end
                    x.ids[1] = known[key]
                    for _, n in ipairs(info.ids) do x.ids[#x.ids + 1] = n end
                    for _, n in ipairs(info.cast or {}) do x.ids[#x.ids + 1] = n end
                    DRU.cdmExtra[id2] = x
                    DRU.cdmDirty = true
                end
            end
        end
    end

    -- where you stand, in yards (the open world only: the game gives nothing inside dungeons)
    local function where()
        if not UnitPosition then return nil end
        local ok, y, x, _, map = pcall(UnitPosition, "player")
        if not ok or secret(x) or secret(y) or type(x) ~= "number" or type(y) ~= "number" then return nil end
        return { x = x, y = y, map = plain(map, nil) }
    end
    local function yards(pos)
        if not pos then return nil end
        local me = where()
        if not me or me.map ~= pos.map then return nil end
        local dx, dy = me.x - pos.x, me.y - pos.y
        return math.sqrt(dx * dx + dy * dy)
    end

    -- the totem's buff on you, read from the game: true, false, or nil when it cannot be read.
    -- OUT OF COMBAT ONLY: in a fight the game hides buffs, and asking for them there is an error.
    local function buffOn(info)
        local U = C_UnitAuras
        if not U or DRU.auraLock() then return nil end
        local unsure, asked = false, false
        if U.GetPlayerAuraBySpellID then
            for _, id in ipairs(info.ids) do
                asked = true
                local ok, data = pcall(U.GetPlayerAuraBySpellID, id)
                if not ok or secret(data) or sectable(data) then unsure = true
                elseif data ~= nil then return true end
            end
        end
        if U.GetAuraDataBySpellName then
            for _, name in pairs({ info.buff, info.also, info.own }) do
                asked = true
                local ok, data = pcall(U.GetAuraDataBySpellName, "player", name, "HELPFUL")
                if not ok or secret(data) or sectable(data) then unsure = true
                elseif data ~= nil then return true end
            end
        end
        if unsure or not asked then return nil end
        return false
    end
    -- true = on you, false = far, nil = no buff to check or the game will not say.
    -- The second value names the answer's source (for /bb totems check and the debug log).
    local function reach(s, now)
        local info = s.info
        if not (info and info.buff) then return nil, "no buff" end
        local fresh = now - (s.start or now) <= 2       -- the buff needs a moment to land
        if info.weapon and GetWeaponEnchantInfo then
            local ok, has, _, _, id = pcall(GetWeaponEnchantInfo)
            if ok and plain(has, false) == true and not secret(id) and id ~= nil and info.weapon[id] then
                DB.totemSeen = DB.totemSeen or {}
                DB.totemSeen[info.buff] = true
                return true, "weapon"
            end
        end
        if DRU.auraLock() then
            -- a fight: the Cooldown Manager is the only way to see a buff (plain yes / no / no answer)
            local up = DRU.cdmUp(info.buff, "player", true)
            if up == true then return true, "Cooldown Manager" end
            if up == false and not fresh then return false, "Cooldown Manager" end
        else
            local on = buffOn(info)
            if on == true then
                DB.totemSeen = DB.totemSeen or {}
                DB.totemSeen[info.buff] = true
                return true, "buff"
            end
            -- "buff missing" only counts for a buff this game has shown on you before
            if on == false and DB.totemSeen and DB.totemSeen[info.buff] and not fresh then return false, "buff" end
        end
        local d = yards(s.pos)
        if not d then return nil, "can't tell" end
        return d <= (s.far and RANGE or RANGE + 1.5), "distance"
    end

    -- the bar -----------------------------------------------------------------------------
    local f = CreateFrame("Frame", "DBagsAlertsTotemBar", UIParent)
    f:SetSize(SIZE * 4 + GAP * 3, SIZE + 24); f:SetFrameStrata("MEDIUM"); f:Hide()
    f:SetMovable(true); f:SetClampedToScreen(true); f:RegisterForDrag("LeftButton"); f:EnableMouse(false)
    T.frame = f
    f.buttons = {}
    for i = 1, 4 do
        local b = CreateFrame("Frame", nil, f)
        b:SetSize(SIZE, SIZE); b:SetPoint("TOPLEFT", (i - 1) * (SIZE + GAP), 0); b:Hide()
        b.gate = CreateFrame("Frame", nil, b); b.gate:SetAllPoints()      -- hidden "is it still up" answers
        b.icon = b.gate:CreateTexture(nil, "ARTWORK"); b.icon:SetAllPoints(); b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        b.red = b.gate:CreateTexture(nil, "ARTWORK", nil, 2); b.red:SetAllPoints(); b.red:SetColorTexture(0.75, 0, 0, 0.45); b.red:Hide()
        b.edge = addBorder(b.gate, 0, 0, 0, 1, 2)
        -- the game's own sweep, for a hidden totem's time (it takes hidden values as they are)
        b.cd = CreateFrame("Cooldown", nil, b.gate, "CooldownFrameTemplate")
        b.cd:SetAllPoints(); b.cd:Hide()
        pcall(b.cd.SetDrawEdge, b.cd, false); pcall(b.cd.SetDrawBling, b.cd, false)
        pcall(b.cd.SetSwipeColor, b.cd, 0, 0, 0, 0.6)
        b.top = CreateFrame("Frame", nil, b.gate); b.top:SetAllPoints()   -- words sit over the sweep
        b.far = b.top:CreateFontString(nil, "OVERLAY"); styleText(b.far, 18, 1, 0.15, 0.1)
        b.far:SetPoint("CENTER", 0, 0); b.far:Hide()
        b.time = b.top:CreateFontString(nil, "OVERLAY"); styleText(b.time, 18, 1, 1, 1)
        b.time:SetPoint("TOP", b, "BOTTOM", 0, -3)
        f.buttons[i] = b
    end
    -- the loud one: a big word over the bar, on its own frame so the pulse leaves the icons alone
    local w = CreateFrame("Frame", nil, f)
    w:SetSize(SIZE * 4 + GAP * 3, 30); w:SetPoint("BOTTOM", f, "TOP", 0, 8); w:Hide()
    w.word = w:CreateFontString(nil, "OVERLAY"); styleText(w.word, 28, 1, 0.15, 0.1); w.word:SetPoint("CENTER")
    w.pulse = w:CreateAnimationGroup(); w.pulse:SetLooping("BOUNCE")
    do
        local a = w.pulse:CreateAnimation("Alpha"); a:SetFromAlpha(1); a:SetToAlpha(0.45); a:SetDuration(0.45)
    end
    f.warn = w

    -- Where the bar goes by default: right under the HUD's bars (and under the EAT / DRINK row
    -- when one is up), in the middle. Returned from the HUD's top left corner, in HUD units.
    local function home()
        if DRU.suiteHome then                  -- the Suite layout: the bar is the start of the Keep up row
            local sx, sy, sk = DRU.suiteHome("totems")
            if sx then return sx, sy, sk end
        end
        local hud = DBagsAlertsState.main
        local rows = 0
        for _, r in ipairs(DRU.restRows or {}) do
            if r.IsShown and r:IsShown() then rows = rows + 1 end
        end
        if DRU.lux and DRU.restY then
            local ps = DRU.restPS or 1
            return (DRU.restPad or 0) + (DRU.restW or 240) / 2, DRU.restY + rows * 30 * ps + 2
        end
        local wide = hud and tonumber((hud:GetWidth())) or 252
        local tall = hud and tonumber((hud:GetHeight())) or 0
        return wide / 2, tall + 4 + rows * 30
    end
    T.home = home                           -- the trinket icons sit on the same line
    function T.apply()
        if not DB then return end
        if DRU.suiteHold and DRU.suiteHold("totems") then return end   -- the Suite layout placed it; never moved in a fight
        if DB.totemBarAt ~= 2 then         -- the first version sat left of the character: back under the HUD
            DB.totemBarAt, DB[DRU.pk("totemBarX")], DB[DRU.pk("totemBarY")] = 2, 0, 0
        end
        local hud = DBagsAlertsState.main
        local all = tonumber(DB.scale) or 1
        local x, y = pick(DB[DRU.pk("totemBarX")], -1000, 1000, 0), pick(DB[DRU.pk("totemBarY")], -600, 600, 0)
        local ax, ay, fit = home()             -- fit: the Suite layout draws the bar at its block's icon size
        local scale = all * pick(DB.totemBarSize, 0.5, 3, 1) * (fit or 1)
        T.ax, T.ay, T.all = ax, ay, all
        f:SetScale(scale)
        f:ClearAllPoints()
        if hud then
            f:SetPoint("TOP", hud, "TOPLEFT", (ax * all + x) / scale, (-ay * all + y) / scale)
        else
            f:SetPoint("CENTER", UIParent, "CENTER", x / scale, (y - 260) / scale)
        end
        f:SetAlpha(pick(DB.totemBarAlpha, 0.2, 1, 1))
    end
    f:SetScript("OnDragStart", function(self) if T.placing or (DB and DB.locked == false) then self:StartMoving() end end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if self.SetUserPlaced then self:SetUserPlaced(false) end   -- we save the place ourselves
        local hud = DBagsAlertsState.main
        local x, top = self:GetCenter(), self:GetTop()
        local left, hudTop = hud and hud:GetLeft(), hud and hud:GetTop()
        local mine, screen, theirs = self:GetEffectiveScale(), UIParent:GetEffectiveScale(), hud and hud:GetEffectiveScale()
        if x and top and left and hudTop and mine and theirs and screen and screen > 0 then
            local ax, ay = home()
            local all = tonumber(DB.scale) or 1
            -- saved as the distance from the home spot, in screen pixels
            DB[DRU.pk("totemBarX")] = math.floor(x * mine / screen - left * theirs / screen - ax * all + 0.5)
            DB[DRU.pk("totemBarY")] = math.floor(top * mine / screen - hudTop * theirs / screen + ay * all + 0.5)
        end
        T.apply()
        if T.moved then T.moved() end
    end)

    local function clock(left)
        if left >= 60 then return string.format("%d:%02d", math.floor(left / 60), math.floor(left % 60)) end
        return string.format("%d", math.max(0, math.ceil(left)))
    end
    local function paint(b, state)
        if b.state == state then return end
        b.state = state
        local far = state == "far"
        b.icon:SetDesaturated(far)
        b.red:SetShown(far); b.far:SetShown(far)
        if far then b.far:SetText(tr("FAR")); colorBorder(b.edge, 1, 0.1, 0.1, 1)
        elseif state == "on" then colorBorder(b.edge, 0.1, 0.9, 0.2, 1)
        else colorBorder(b.edge, 0, 0, 0, 1) end
    end
    local function quiet()
        T.farSince = nil
        if T.warn then T.warn = false; w.pulse:Stop(); w:Hide() end
    end
    -- Put an icon on a slot. A hidden icon is handed to the game as it is (never looked at).
    -- fallback = the element's icon when there is none; without it, false = nothing to show.
    local function setIcon(b, tex, fallback)
        if tex ~= nil and secret(tex) then
            b.shownIcon = nil
            if pcall(b.icon.SetTexture, b.icon, tex) then return true end
            tex = nil
        end
        tex = tex or fallback
        if not tex then return false end
        if b.shownIcon ~= tex then b.shownIcon = tex; b.icon:SetTexture(tex) end
        return true
    end
    -- A hidden totem's time: the game's own seconds as a number under the icon and a sweep on it.
    local function hiddenTime(b, slot, s)
        local text = false
        if GetTotemTimeLeft then
            local ok, left = pcall(GetTotemTimeLeft, slot)
            if ok and left ~= nil then
                if secret(left) then text = pcall(b.time.SetFormattedText, b.time, "%d", left)
                elseif type(left) == "number" then b.time:SetText(clock(left)); text = true end
            end
        end
        b.time._t = nil
        if not text then b.time:SetText("") end
        local sweep = s.cdStart ~= nil and s.cdDur ~= nil and pcall(b.cd.SetCooldown, b.cd, s.cdStart, s.cdDur)
        if sweep then
            if b.cd.SetHideCountdownNumbers then pcall(b.cd.SetHideCountdownNumbers, b.cd, text) end
            b.cd:Show()
        else
            b.cd:Hide()
        end
        return text or sweep
    end

    -- One slot from the game. Plain answers are used as they are. Hidden ones (in a fight) keep
    -- what your own cast told us, and the hidden "still up" answer goes to the icon's gate.
    -- Returns how the game answered: "plain", "hidden", "error" or "none".
    local gateState = { ok = true, n = 0 }
    local function read(slot, now)
        local s = T.slots[slot]
        if s and s.gone and now >= s.gone then s = nil; T.slots[slot] = nil end
        if not GetTotemInfo then return "none" end
        local ok, have, name, start, dur, icon = pcall(GetTotemInfo, slot)
        if not ok then
            if s then s.gate = nil end
            return "error"
        end
        if secret(have) or secret(name) or secret(start) or secret(dur) then
            if not secret(have) and not have then               -- a plain "nothing here"
                if not (s and s.cast and now - s.start < 1) then T.slots[slot] = nil end
                return "hidden"
            end
            if not s then s = { key = "hidden", mystery = true, start = now, dur = 0 }; T.slots[slot] = s end
            s.gate = have
            if s.mystery then s.icon, s.cdStart, s.cdDur = icon, start, dur end
            return "hidden"
        end
        if s then s.gate = nil end
        if not have or name == nil or name == "" then
            if not (s and s.cast and now - s.start < 1) then T.slots[slot] = nil end   -- a fresh cast: the game is a beat behind
            return "plain"
        end
        start = type(start) == "number" and start > 0 and start or now
        dur = type(dur) == "number" and dur or 0
        local key, info = lookup(name)
        key = key or name
        if not (s and s.key == key and math.abs(s.start - start) < 1.5) then
            s = { key = key, pos = (now - start < 1.5) and where() or nil }
            T.slots[slot] = s
        end
        s.name, s.info, s.start, s.dur, s.cast, s.mystery = name, info, start, dur, nil, nil
        if icon ~= nil and not secret(icon) then
            s.icon = icon
            if INFO[key] then T.icons[key] = icon end
        end
        s.gone = dur > 0 and start + dur or nil
        if dur > 0 and INFO[key] then DB.totemLen = DB.totemLen or {}; DB.totemLen[key] = dur end
        return "plain"
    end
    -- Your own casts. The spell id stays plain in a fight; its name and icon do not, so the totem
    -- is found by id in the table made out of combat (by name only when the name can be read).
    local function cast(id)
        local now = GetTime()
        if T.stale and now >= T.learnAt then learn(now) end
        if secret(id) or type(id) ~= "number" then log("cast: spell id hidden") return end
        local name = spellName(id)
        local key, via = T.ids[id], "id"
        if not key then
            key, via = keyOf(name), "name"
            if key then
                T.ids[id] = key
                DB.totemIds = DB.totemIds or {}
                DB.totemIds[id] = key
            end
        end
        if not key then
            -- not a totem, or one whose id we do not know while the game hides its name
            if not name and not T.unknown[id] then
                T.unknown[id] = true
                log("cast %d: name hidden, id not a known totem", id)
            end
            return
        end
        if key == RECALL then
            wipe(T.slots)
            log("cast %d Totemic Recall by %s", id, via)
            return
        end
        if key == CALL then                                   -- moves every totem to you
            local here = where()
            for _, s in pairs(T.slots) do s.pos = here; s.far = nil end
            log("cast %d Totemic Call by %s, spot %s", id, via, here and "ok" or "hidden")
            return
        end
        local info = INFO[key]
        local len = (DB.totemLen and DB.totemLen[key]) or T.len[key] or info.len or 300
        local icon, from = T.icons[key], "saved"
        if not icon then
            from = "none"
            local okT, tex = pcall(C_Spell.GetSpellTexture, id)
            if okT and tex ~= nil then
                icon = tex
                if secret(tex) then from = "hidden" else from = "read"; T.icons[key] = tex end
            end
        end
        local pos = where()
        T.slots[info.slot] = { key = key, name = name or key, info = info, start = now, dur = len, gone = now + len,
                               icon = icon, pos = pos, cast = true }
        log("cast %d %s by %s, name %s, icon %s, spot %s, %.0fs", id, key, via, name and "ok" or "hidden", from,
            pos and "ok" or "hidden", len)
    end

    local tick
    local function update()
        if not DB then return end
        local mine = CLASS == "SHAMAN" and DB.totemBar ~= false
        local preview = T.placing or (mine and DB.locked == false)
        f:EnableMouse(preview and true or false)
        if not mine and not preview then
            quiet(); f.up = false; f:Hide(); f:SetScript("OnUpdate", nil)
            return
        end
        local now = GetTime()
        if mine and T.stale and now >= T.learnAt then learn(now) end
        local any, far = false, 0
        local debug = debugOn()
        -- the Suite layout: a slot the game plainly says is empty stays as a dark square (the partner's layout file draws it)
        local row = mine and DRU.suiteHome and DRU.suiteHome("totems") and true or false
        for i, slot in ipairs(ORDER) do
            local b = f.buttons[i]
            local game = mine and read(slot, now) or "off"
            local s = mine and T.slots[slot] or nil
            gateState.ok, gateState.n, gateState[1] = true, 0, nil
            if s and s.gate ~= nil then need(gateState, s.gate) end
            -- a totem we know nothing about needs the game's hidden "it is up" answer, or it stays off
            if s and s.mystery and not gateState[1] then s = nil end
            local shown, on, path = false, nil, "-"
            if s and s.mystery then
                -- hidden and not our cast: the game's own icon and time, or nothing at all
                shown = setIcon(b, s.icon, nil)
                if shown then hiddenTime(b, slot, s) end
                b.time:SetTextColor(1, 1, 1)
            elseif s then
                shown = setIcon(b, s.icon or T.icons[s.key], ELEMENT_ICON[slot])
                b.cd:Hide()
                local left = s.dur and s.dur > 0 and (s.start + s.dur - now) or nil
                setText(b.time, left and clock(left) or "")
                if left and left <= 10 then b.time:SetTextColor(1, 0.3, 0.2) else b.time:SetTextColor(1, 1, 1) end
                on, path = reach(s, now)
            end
            if shown then
                any = true
                if gateState[1] then safeAlpha(b.gate, gateState[1]) else b.gate:SetAlpha(1) end
                s.far = on == false
                if s.far then far = far + 1 end
                paint(b, (on == true and "on") or (on == false and "far") or "plain")
                b:Show()
            elseif preview then                      -- unlocked or Settings: show where each element sits
                b.gate:SetAlpha(1); b.cd:Hide()
                setIcon(b, nil, ELEMENT_ICON[slot])
                paint(b, "plain")
                setText(b.time, tr(ELEMENT[slot])); b.time:SetTextColor(1, 0.82, 0)
                b:Show()
            elseif row and T.slots[slot] == nil and (game == "plain" or game == "hidden") then
                b.state = nil; b.shownIcon = nil
                b.cd:Hide(); b.gate:SetAlpha(0); b:Show()
            else
                b.state = nil; b.shownIcon = nil
                b.cd:Hide(); b:Hide()
            end
            if debug then
                local sig = game .. "|" .. (s and s.key or "-") .. "|" .. tostring(shown) .. "|" .. path .. "|" .. tostring(on)
                if b.sig ~= sig then
                    b.sig = sig
                    log("%s: game %s, %s, %s, range %s by %s", ELEMENT[slot], game,
                        s and (s.mystery and "not our cast" or s.cast and ("own cast " .. s.key) or ("read " .. s.key)) or "empty",
                        shown and "shown" or "not shown",
                        (on == true and "on") or (on == false and "far") or "unknown", path)
                end
            end
        end
        if any or preview or row then
            local ax, ay = home()
            if f.up ~= true or ax ~= T.ax or ay ~= T.ay or (tonumber(DB.scale) or 1) ~= T.all then T.apply() end
            if f.up ~= true then f.up = true; f:Show() end
        elseif f.up ~= false then
            f.up = false; f:Hide()
        end
        f:SetScript("OnUpdate", any and tick or nil)
        -- the loud warning: in a fight, far for 1.5 s, shown for a few seconds, not again for 10.
        -- A fight = in combat AND a live enemy targeted: a short "in combat" blip while you run past
        -- something (no target) is no reason to shout about totems you left behind.
        if far > 0 and DB.totemFar ~= false and InCombatLockdown() and ctx.hostile == true and not T.placing then
            T.farSince = T.farSince or now
            local t = now - T.farSince
            if not T.warn and t >= FAR_WAIT and t < FAR_WAIT + WARN_SHOWN and now >= T.nextWarn then
                T.warn = true; T.nextWarn = now + WARN_GAP
                w.word:SetText(tr("TOTEMS FAR"))
                w:Show(); w.pulse:Play()
                if (DB.sound or DB.voice) and now > T.soundAt then
                    T.soundAt = now + WARN_GAP
                    local spoken = DB.voice and DRU.speak and DRU.speak("Totems far")
                    if DB.sound and not spoken and PlaySound and SOUNDKIT and SOUNDKIT.RAID_WARNING then
                        PlaySound(SOUNDKIT.RAID_WARNING, "Master")
                    end
                end
            elseif T.warn and t >= FAR_WAIT + WARN_SHOWN then
                T.warn = false; w.pulse:Stop(); w:Hide()
            end
        else
            quiet()
        end
    end
    local function safeUpdate()
        if DB and not pcall(update) then quiet(); f.up = false; f:Hide() end
    end
    T.update = safeUpdate
    local wait = 0
    tick = function(_, dt)                 -- runs only while a totem is down
        wait = wait + dt
        if wait < 0.2 then return end
        wait = 0
        safeUpdate()
    end

    -- Settings preview: shows the bar so you can see your changes and drag it.
    function T.isPlacing() return T.placing end
    function T.place(on)
        on = on and true or false
        if on == T.placing then if on then T.apply() end return end
        T.placing = on
        if on then T.apply() end
        safeUpdate()
    end

    -- /bb totems check: what the bar sees right now (handy to run once in a fight)
    function T.report()
        local now = GetTime()
        local function yn(v) return v and "yes" or "no" end
        local canRead, canName = false, false
        if GetTotemInfo then
            local ok, have = pcall(GetTotemInfo, 1)
            canRead = ok and not secret(have)
        end
        for _, id in pairs(T.known or {}) do canName = spellName(id) ~= nil break end
        say("can read: totems %s, buffs %s, spell names %s, your spot %s.", yn(canRead), yn(not DRU.auraLock()),
            yn(canName), yn(where() ~= nil))
        local n = 0
        for _, slot in ipairs(ORDER) do
            local s = T.slots[slot]
            if s and s.mystery then
                n = n + 1
                say("  %s: hidden by the game, not seen as your cast", ELEMENT[slot])
            elseif s then
                n = n + 1
                local on, path = reach(s, now)
                local d = yards(s.pos)
                say("  %s: %s, %s%s", ELEMENT[slot], tostring(s.name),
                    (not (s.info and s.info.buff) and "no buff to check") or (on == true and ("ON YOU (" .. path .. ")"))
                        or (on == false and ("FAR (" .. path .. ")")) or "can't tell",
                    d and string.format(", %d yd away", d) or "")
            end
        end
        if n == 0 then say("  no totems down.") end
        -- the Cooldown Manager: the only way to see a totem's buff in a fight
        local A = DBagsAlertsState.auras
        local buffs = {}
        for key, info in pairs(INFO) do
            local s = T.slots[info.slot]
            if info.buff and ((T.known and T.known[key]) or (s and s.key == key)) then buffs[#buffs + 1] = info.buff end
        end
        table.sort(buffs)
        if #buffs == 0 then return end
        local cdm = DBagsAlertsState.cdm
        if not (A and cdm and C_CooldownViewer) then say("Cooldown Manager: this game version has none.") return end
        if cdm.off then say("Cooldown Manager: it is off. Turn it on in the game's Options.") return end
        local add = {}
        for _, buff in ipairs(buffs) do
            local up, e = DRU.cdmUp(buff, "player", true)
            local watch = e and e.m and e.m[1] and e.m[1].up
            local words
            if watch and watch.state == "ready" then
                words = (up == true and "ON YOU") or (up == false and "NOT ON YOU") or "no answer yet"
            elseif watch and watch.state ~= "pending" and watch.reason == "no-entry" then
                words = "can't be tracked"
            elseif watch and watch.state ~= "pending" then
                words = "not added"; add[#add + 1] = buff
            else
                words = "not read yet"
            end
            say("  Cooldown Manager, %s: %s", buff, words)
        end
        if #add > 0 then
            say("For FAR in a fight, add to Cooldown Manager > Tracked Buffs: %s.", table.concat(add, ", "))
        end
    end

    local watch = CreateFrame("Frame")
    local EVENTS = { PLAYER_TOTEM_UPDATE = true, PLAYER_ENTERING_WORLD = true, PLAYER_REGEN_DISABLED = true,
                     PLAYER_REGEN_ENABLED = true, PLAYER_DEAD = true }
    local BOOK = { SPELLS_CHANGED = true, LEARNED_SPELL_IN_TAB = true, PLAYER_ENTERING_WORLD = true, PLAYER_REGEN_ENABLED = true }
    local MINE = { UNIT_AURA = true, UNIT_INVENTORY_CHANGED = true, UNIT_SPELLCAST_SUCCEEDED = true }
    for e in pairs(EVENTS) do pcall(watch.RegisterEvent, watch, e) end
    for e in pairs(BOOK) do pcall(watch.RegisterEvent, watch, e) end
    for e in pairs(MINE) do pcall(watch.RegisterUnitEvent, watch, e, "player") end
    watch:SetScript("OnEvent", function(_, event, unit, _, id)
        if not DB or CLASS ~= "SHAMAN" then return end
        if BOOK[event] then T.stale = true end          -- the id table is made again at the next calm moment
        if MINE[event] then
            if plain(unit, nil) ~= "player" then return end
            if event == "UNIT_SPELLCAST_SUCCEEDED" and DB.totemBar ~= false then pcall(cast, id) end
        elseif not EVENTS[event] and not BOOK[event] then
            return
        end
        safeUpdate()
    end)
end
DRU.totemBuild(); DRU.totemBuild = nil

---------------------------------------------------------------------------
-- Trinket icons (every class). Your two trinket slots as big icons, but only a trinket with a
-- Use. Gold edge and glow = ready to press. Dark with a sweep and big seconds = cooling down
-- (its own cooldown, the 30 s lock after you put it on, or a lock from your other trinket).
--
-- In a fight the game may hide item cooldowns, ids and icons from add-ons. So:
--   * WHAT is in each slot (item, its Use spell, icon, cooldown length) is read out of combat
--     and saved. Trinkets cannot be swapped in a fight, so it stays true.
--   * A plain cooldown answer from the game always wins.
--   * A hidden one is never compared. Your own cast of the trinket's Use spell (the cast's
--     spell id stays plain) starts our own timer, and the game's hidden cooldown is handed
--     straight to the sweep so the game still draws the truth.
--   * No icon known = that icon is not shown. Never a "?".
-- DISPLAY ONLY: it never uses a trinket. Facts: TRINKET-RESEARCH.md.
-- (Built inside a function: the main file is at Lua's limit of 200 locals.)
---------------------------------------------------------------------------
DRU.trinketBuild = function()
    local K = { slots = {}, placing = false, stale = true, learnAt = 0 }
    DBagsAlertsState.trinkets = K
    DRU.trinkets = K
    local SLOTS = { 13, 14 }                -- the two trinket slots
    local SIZE, GAP = 46, 6                 -- as big as the totem bar and the HUD's top row icons
    local EQUIP_LOCK, DOUBT = 30, 30        -- seconds: the lock after putting one on; "not sure" time
    local PREVIEW = "Interface\\Icons\\INV_Jewelry_Talisman_07"    -- Settings preview only

    local function pick(value, lo, hi, default)
        return math.max(lo, math.min(hi, tonumber(value) or default))
    end
    local function num(v)                   -- a plain number, or nil
        if secret(v) or type(v) ~= "number" then return nil end
        return v
    end
    local function debugOn()
        local c = DB and DB.debugLog
        return type(c) == "table" and c.enabled == true
    end
    local function log(fmt, ...)
        if not debugOn() then return end
        local c = DB.debugLog
        c.events = c.events or {}
        while #c.events >= 60 do table.remove(c.events, 1) end
        c.events[#c.events + 1] = string.format("%.1f trinket " .. fmt, GetTime(), ...)
    end
    local function who()                    -- saved facts belong to one character
        local ok, name = pcall(UnitName, "player")
        if ok and not secret(name) and type(name) == "string" then return name end
        return "?"
    end

    -- "use" + the Use spell's id, "none" (a passive trinket), or nil when the game will not say yet
    local function itemUse(id)
        local get = (C_Item and C_Item.GetItemSpell) or GetItemSpell
        if not get then return nil end
        local ok, name, sid = pcall(get, id)
        if not ok or secret(name) or secret(sid) then return nil end
        if name == nil then
            local cached = C_Item and C_Item.IsItemDataCachedByID
            if cached then                  -- an item the game has not loaded yet also answers nothing
                local okC, yes = pcall(cached, id)
                if okC and not secret(yes) and yes == false then
                    if C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
                    return nil
                end
            end
            return "none"
        end
        return "use", num(sid)
    end
    -- "(2 Min Cooldown)" in the trinket's own text -> seconds (English game text only)
    local function tipLen(slot, id)
        local I = C_TooltipInfo
        if not I then return nil end
        local ok, data
        if I.GetInventoryItem then ok, data = pcall(I.GetInventoryItem, "player", slot) end
        if not (ok and not secret(data) and type(data) == "table") and I.GetItemByID then
            ok, data = pcall(I.GetItemByID, id)
        end
        if not ok or secret(data) or type(data) ~= "table" or sectable(data) then return nil end
        if secret(data.lines) or type(data.lines) ~= "table" then return nil end
        for _, line in ipairs(data.lines) do
            local t = line.leftText
            if not secret(t) and type(t) == "string" then
                local part = t:lower():match("%(([^()]-)cooldown%)")
                if part then
                    local total = 0
                    for n, unit in part:gmatch("(%d+%.?%d*)%s*(%a+)") do
                        n = tonumber(n) or 0
                        if unit:find("^hour") or unit:find("^hr") then total = total + n * 3600
                        elseif unit:find("^min") then total = total + n * 60
                        elseif unit:find("^sec") then total = total + n end
                    end
                    if total >= 2 then return total end
                end
            end
        end
        return nil
    end
    -- how long this trinket's own cooldown is: seen in the game, its text, the spell, or saved
    local function length(rec)
        local seen = DB and DB.trinketLen and DB.trinketLen[rec.id]
        return num(seen) or rec.tip or rec.base or rec.len or nil
    end
    local function save(slot, rec)
        if not DB then return end
        local S = DB.trinketSaved
        local me = who()
        if type(S) ~= "table" or S.who ~= me then S = { who = me }; DB.trinketSaved = S end
        if not rec then S[slot] = nil return end
        S[slot] = { id = rec.id, use = rec.use, spell = rec.spell, len = length(rec),
                    icon = (type(rec.icon) == "number" or type(rec.icon) == "string") and rec.icon or nil,
                    start = rec.start, dur = rec.dur }
    end
    -- What was saved for this slot (same character, and the same item when the item can be read):
    -- fills the gaps after a /reload, even one in the middle of a fight.
    local function adopt(slot, rec, now)
        local S = DB and DB.trinketSaved
        local old = type(S) == "table" and S.who == who() and S[slot]
        if type(old) ~= "table" or type(old.id) ~= "number" then return rec end
        if rec and rec.id ~= old.id then return rec end
        rec = rec or { id = old.id }
        if rec.use == nil and type(old.use) == "boolean" then rec.use = old.use end
        rec.spell = rec.spell or num(old.spell)
        rec.icon = rec.icon or old.icon
        rec.len = num(old.len)
        local s, d = num(old.start), num(old.dur)
        if not rec.start and s and d and s <= now and s + d > now then rec.start, rec.dur, rec.why = s, d, "saved" end
        return rec
    end
    local function setTimer(slot, rec, start, dur, why)
        rec.start, rec.dur, rec.why, rec.setAt = start, dur, why, GetTime()
        save(slot, rec)
    end

    -- Reads both slots. Every answer is checked: a hidden one never replaces what we know.
    local function learn(now)
        if not DB then return end
        K.stale, K.learnAt = false, now + 1
        -- the first seconds after login are not a "swap": the game is still handing out your gear
        K.first = K.first or now
        local booted = now - K.first >= 3
        for _, slot in ipairs(SLOTS) do
            local ok, id = pcall(GetInventoryItemID, "player", slot)
            local rec = K.slots[slot]
            if not ok or secret(id) then
                if not rec then K.slots[slot] = adopt(slot, nil, now) end
            elseif type(id) ~= "number" then
                if rec then log("slot %d: empty", slot) end
                K.slots[slot] = nil
                save(slot, nil)
            else
                local swapped = false
                if not rec or rec.id ~= id then
                    swapped = booted
                    rec = { id = id }
                    if not swapped then rec = adopt(slot, rec, now) end
                    K.slots[slot] = rec
                end
                local use, sid = itemUse(id)
                if use then
                    rec.use = use == "use"
                    rec.spell = sid or rec.spell
                elseif rec.use == nil then
                    K.stale = true          -- not loaded yet: ask again in a second
                end
                local tex
                if GetInventoryItemTexture then
                    local okT, t = pcall(GetInventoryItemTexture, "player", slot)
                    if okT and not secret(t) and t ~= nil then tex = t end
                end
                if not tex and C_Item and C_Item.GetItemIconByID then
                    local okT, t = pcall(C_Item.GetItemIconByID, id)
                    if okT and not secret(t) and t ~= nil then tex = t end
                end
                rec.icon = tex or rec.icon
                if rec.use then
                    if rec.tip == nil then rec.tip = tipLen(slot, id) or false end
                    if rec.base == nil and rec.spell and GetSpellBaseCooldown then
                        local okB, ms = pcall(GetSpellBaseCooldown, rec.spell)
                        ms = okB and num(ms)
                        rec.base = ms and ms > 1500 and ms / 1000 or false
                    end
                    -- a trinket you just put on is locked for 30 s (the game's answer, when plain, wins)
                    if swapped then setTimer(slot, rec, now, EQUIP_LOCK, "equip") end
                end
                if swapped or not rec.logged then
                    rec.logged = true
                    log("slot %d: item %d, %s, spell %s, icon %s, length %s", slot, id,
                        (rec.use == true and "use") or (rec.use == false and "passive") or "not loaded",
                        tostring(rec.spell), rec.icon and "ok" or "none", tostring(length(rec) or "?"))
                end
                save(slot, rec)
            end
        end
    end

    -- the icons ---------------------------------------------------------------------------
    local f = CreateFrame("Frame", "DBagsAlertsTrinkets", UIParent)
    f:SetSize(SIZE * 2 + GAP, SIZE); f:SetFrameStrata("MEDIUM"); f:Hide()
    f:SetMovable(true); f:SetClampedToScreen(true); f:RegisterForDrag("LeftButton"); f:EnableMouse(false)
    K.frame = f
    f.buttons = {}
    for i = 1, 2 do
        local b = CreateFrame("Frame", nil, f)
        b:SetSize(SIZE, SIZE); b:SetPoint("TOPLEFT", (i - 1) * (SIZE + GAP), 0); b:Hide()
        -- the ready glow sits on its own frame, so its flash never changes the icon's opacity
        local level = b:GetFrameLevel()
        b.shine = CreateFrame("Frame", nil, b); b.shine:SetAllPoints(); b.shine:SetFrameLevel(level + 1); b.shine:Hide()
        b.glow = b.shine:CreateTexture(nil, "BACKGROUND"); b.glow:SetPoint("CENTER"); b.glow:SetSize(SIZE / 0.64, SIZE / 0.64)
        b.glow:SetTexture(MEDIA .. "ProcGlow.tga"); b.glow:SetBlendMode("ADD"); b.glow:SetVertexColor(1, 0.82, 0.2, 0.8)
        b.pulse = b.shine:CreateAnimationGroup(); b.pulse:SetLooping("BOUNCE")
        do
            local a = b.pulse:CreateAnimation("Alpha"); a:SetFromAlpha(1); a:SetToAlpha(0.25); a:SetDuration(0.3)
        end
        b.icon = b:CreateTexture(nil, "ARTWORK"); b.icon:SetAllPoints(); b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        b.dark = b:CreateTexture(nil, "ARTWORK", nil, 2); b.dark:SetAllPoints(); b.dark:SetColorTexture(0, 0, 0, 0.5); b.dark:Hide()
        b.edge = addBorder(b, 0, 0, 0, 1, 2)
        -- the game's own sweep (it takes hidden values as they are)
        b.cd = CreateFrame("Cooldown", nil, b, "CooldownFrameTemplate")
        b.cd:SetAllPoints(); b.cd:SetFrameLevel(level + 2); b.cd:Hide()
        pcall(b.cd.SetDrawEdge, b.cd, false); pcall(b.cd.SetDrawBling, b.cd, false)
        pcall(b.cd.SetSwipeColor, b.cd, 0, 0, 0, 0.6)
        b.top = CreateFrame("Frame", nil, b); b.top:SetAllPoints(); b.top:SetFrameLevel(level + 3)   -- the number sits over the sweep
        b.num = b.top:CreateFontString(nil, "OVERLAY"); styleText(b.num, 22, 1, 1, 1)
        b.num:SetPoint("CENTER", 0, 0)
        b.s = {}                            -- what this icon shows right now
        f.buttons[i] = b
    end

    -- Where it goes by default: under the HUD's bars, in the middle (the totem bar's spot). A
    -- Shaman with the totem bar on gets it just right of the totem bar, on the same line.
    local function home()
        local T = DRU.totems
        local ax, ay = 126, 264
        if DRU.suiteHome then                  -- the Suite layout: right end of the cooldown row
            local sx, sy, sk = DRU.suiteHome("trinkets")
            if sx then return sx, sy, sk end
        end
        if T and T.home then ax, ay = T.home() end
        if CLASS == "SHAMAN" and T and DB.totemBar ~= false then
            ax = ax + (46 * 4 + 6 * 3) / 2 + 12 + (SIZE * 2 + GAP) / 2
        end
        return ax, ay
    end
    function K.apply()
        if not DB then return end
        local hud = DBagsAlertsState.main
        local all = tonumber(DB.scale) or 1
        local x, y = pick(DB[DRU.pk("trinketX")], -1000, 1000, 0), pick(DB[DRU.pk("trinketY")], -600, 600, 0)
        local ax, ay, fit = home()             -- fit: the Suite layout draws them at its block's icon size
        local scale = all * pick(DB.trinketSize, 0.5, 3, 1) * (fit or 1)
        K.ax, K.ay, K.all = ax, ay, all
        f:SetScale(scale)
        f:ClearAllPoints()
        if hud then
            f:SetPoint("TOP", hud, "TOPLEFT", (ax * all + x) / scale, (-ay * all + y) / scale)
        else
            f:SetPoint("CENTER", UIParent, "CENTER", x / scale, (y - 320) / scale)
        end
        f:SetAlpha(pick(DB.trinketAlpha, 0.2, 1, 1))
    end
    f:SetScript("OnDragStart", function(self) if K.placing or (DB and DB.locked == false) then self:StartMoving() end end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if self.SetUserPlaced then self:SetUserPlaced(false) end   -- we save the place ourselves
        local hud = DBagsAlertsState.main
        local x, top = self:GetCenter(), self:GetTop()
        local left, hudTop = hud and hud:GetLeft(), hud and hud:GetTop()
        local mine, screen, theirs = self:GetEffectiveScale(), UIParent:GetEffectiveScale(), hud and hud:GetEffectiveScale()
        if x and top and left and hudTop and mine and theirs and screen and screen > 0 then
            local ax, ay = home()
            local all = tonumber(DB.scale) or 1
            -- saved as the distance from the home spot, in screen pixels
            DB[DRU.pk("trinketX")] = math.floor(x * mine / screen - left * theirs / screen - ax * all + 0.5)
            DB[DRU.pk("trinketY")] = math.floor(top * mine / screen - hudTop * theirs / screen + ay * all + 0.5)
        end
        K.apply()
        if K.moved then K.moved() end
    end)

    local function clock(left)
        if left >= 3600 then return string.format("%dh", math.ceil(left / 3600)) end
        if left >= 600 then return string.format("%dm", math.ceil(left / 60)) end
        if left >= 60 then return string.format("%d:%02d", math.floor(left / 60), math.floor(left % 60)) end
        return string.format("%d", math.max(1, math.ceil(left)))
    end
    -- ready = gold edge + glow; cool = grey and dark; unsure = the plain icon (the game's sweep talks)
    local function paint(b, state)
        if b.s.state == state then return end
        b.s.state = state
        local cool = state == "cool"
        b.icon:SetDesaturated(cool)
        b.dark:SetShown(cool)
        b.shine:SetShown(state == "ready")
        if state == "ready" then colorBorder(b.edge, 1, 0.82, 0, 1) else colorBorder(b.edge, 0, 0, 0, 1) end
        if state ~= "ready" and b.s.flash then b.s.flash = nil; b.pulse:Stop() end
    end
    -- A hidden icon is handed to the game as it is (never looked at). false = nothing to show.
    local function setIcon(b, tex)
        if secret(tex) then
            b.s.shownIcon = nil
            return (pcall(b.icon.SetTexture, b.icon, tex))
        end
        if tex == nil then return false end
        if b.s.shownIcon ~= tex then b.s.shownIcon = tex; b.icon:SetTexture(tex) end
        return true
    end
    -- the game's cooldown for a slot: "plain" + numbers, "hidden" + values we must not look at, or nil
    local function gameCd(slot)
        if not GetInventoryItemCooldown then return nil end
        local ok, start, dur = pcall(GetInventoryItemCooldown, "player", slot)
        if not ok then return nil end
        if secret(start) or secret(dur) then return "hidden", start, dur end
        if type(start) ~= "number" or type(dur) ~= "number" then return nil end
        return "plain", start, dur
    end
    local function noSweep(b)
        b.s.cdStart, b.s.cdDur, b.s.cdGame = nil, nil, nil
        b.cd:Hide()
    end
    local function sweep(b, start, dur, gameNumbers)
        local known = not secret(start) and not secret(dur)
        if known and b.s.cdStart == start and b.s.cdDur == dur and b.s.cdGame == gameNumbers then return true end
        b.s.cdStart, b.s.cdDur, b.s.cdGame = nil, nil, nil
        if not pcall(b.cd.SetCooldown, b.cd, start, dur) then b.cd:Hide() return false end
        if known then b.s.cdStart, b.s.cdDur, b.s.cdGame = start, dur, gameNumbers end
        b.cd.noCooldownCount = not gameNumbers or nil       -- our own number is enough
        if b.cd.SetHideCountdownNumbers then pcall(b.cd.SetHideCountdownNumbers, b.cd, not gameNumbers) end
        b.cd:Show()
        return true
    end

    -- One slot's state: "cool", "ready" or "unsure". The second value says who answered.
    local function state(b, slot, rec, now)
        local how, gs, gd = gameCd(slot)
        if how == "plain" then
            rec.doubt = nil
            if gs > 0 and gd > 1.5 and gs + gd > now then
                if rec.start ~= gs or rec.dur ~= gd then
                    rec.start, rec.dur = gs, gd
                    if not (rec.setAt and now - rec.setAt < 2) then rec.why = "game" end
                    save(slot, rec)
                end
                -- the cooldown our own press started: that is this trinket's real length
                if rec.usedAt and math.abs(gs - rec.usedAt) < 2 then
                    DB.trinketLen = DB.trinketLen or {}
                    if DB.trinketLen[rec.id] ~= gd then log("slot %d: learned length %.0fs", slot, gd) end
                    DB.trinketLen[rec.id] = gd
                    rec.usedAt = nil
                end
            elseif rec.start and now - (rec.setAt or 0) > 1 then   -- (a fresh press: the game is a beat behind)
                rec.start, rec.dur, rec.why = nil, nil, nil
                save(slot, rec)
            end
            -- what pressing the OTHER trinket does to this one (a shared lock, or nothing)
            if rec.otherAt and now - rec.otherAt >= 0.4 then
                if gs > 0 and gd > 1.5 and math.abs(gs - rec.otherAt) < 2 then DB.trinketShare = gd
                elseif not (gs > 0 and gd > 1.5 and gs + gd > now) then DB.trinketShare = 0 end
                rec.otherAt = nil
            end
        end
        if rec.start and now >= rec.start + rec.dur then rec.start, rec.dur, rec.why = nil, nil, nil end
        if rec.start then
            sweep(b, rec.start, rec.dur, false)
            local left = rec.start + rec.dur - now
            setText(b.num, clock(left))
            if left <= 5 then b.num:SetTextColor(1, 0.82, 0) else b.num:SetTextColor(1, 1, 1) end
            return "cool", how == "plain" and "game" or (rec.why or "own timer")
        end
        setText(b.num, "")
        if how == "hidden" then
            -- our timer says nothing is running; the game still draws its own hidden answer
            sweep(b, gs, gd, true)
            if not length(rec) or (rec.doubt and now < rec.doubt) then return "unsure", "hidden" end
            return "ready", "own timer"
        end
        noSweep(b)
        if how == "plain" then return "ready", "game" end
        if not length(rec) then return "unsure", "no answer" end
        return "ready", "own timer"
    end

    -- Your own casts. The spell id stays plain in a fight: a trinket's Use spell starts its timer.
    local function cast(id)
        id = num(id)
        if not id then return end
        local now = GetTime()
        local hit
        for _, slot in ipairs(SLOTS) do
            local rec = K.slots[slot]
            if rec and rec.use and rec.spell == id then     -- two of the same: the one that is not cooling
                if not hit or (K.slots[hit].start and not rec.start) then hit = slot end
            end
        end
        if not hit then return end
        local rec = K.slots[hit]
        rec.usedAt = now
        local len = length(rec)
        if len then setTimer(hit, rec, now, len, "use") end
        log("slot %d: used (spell %d), %s", hit, id, len and string.format("%.0fs timer", len) or "length not known yet")
        for _, slot in ipairs(SLOTS) do
            local other = slot ~= hit and K.slots[slot]
            if other and other.use then
                other.otherAt = now
                local share = num(DB.trinketShare)
                if not share then
                    other.doubt = now + DOUBT               -- never seen what this does: no "ready" glow for a bit
                elseif share > 1.5 and not (other.start and other.start + other.dur >= now + share) then
                    setTimer(slot, other, now, share, "shared")
                end
            end
        end
    end

    local tick
    local function update()
        if not DB then return end
        local on = DB.trinkets ~= false
        local preview = K.placing or (on and DB.locked == false)
        f:EnableMouse(preview and true or false)
        if not on and not preview then
            f.up = false; f:Hide(); f:SetScript("OnUpdate", nil)
            return
        end
        local now = GetTime()
        if on and K.stale and now >= K.learnAt then learn(now) end
        local debug = debugOn()
        local n, fight = 0, InCombatLockdown()
        for i, slot in ipairs(SLOTS) do
            local b = f.buttons[i]
            local rec = on and K.slots[slot] or nil
            local shown = false
            if rec and rec.use then
                shown = setIcon(b, rec.icon)
                if not shown and GetInventoryItemTexture then      -- icon never saved: the game's own, or no icon at all
                    local ok, tex = pcall(GetInventoryItemTexture, "player", slot)
                    if ok then
                        shown = setIcon(b, tex)
                        if shown and not secret(tex) then rec.icon = tex end
                    end
                end
            end
            if shown then
                local was = b.s.state
                local st, by = state(b, slot, rec, now)
                paint(b, st)
                -- the moment it comes back in a fight: a short flash (and a sound, if you turned it on)
                if st == "ready" and was == "cool" and b.s.item == rec.id and fight then
                    b.s.flash = now + 1.5; b.pulse:Play()
                    if DB.trinketSound and PlaySound and SOUNDKIT then
                        local kit = SOUNDKIT.IG_PLAYER_INVITE or SOUNDKIT.RAID_WARNING
                        if kit then PlaySound(kit, "Master") end
                    end
                    log("slot %d: ready", slot)
                end
                if b.s.flash and now >= b.s.flash then b.s.flash = nil; b.pulse:Stop() end
                b.s.item = rec.id
                if debug then
                    local sig = st .. "|" .. by
                    if b.s.sig ~= sig then b.s.sig = sig; log("slot %d: %s by %s", slot, st, by) end
                end
            elseif preview then                      -- unlocked or Settings: show where the icons sit
                setIcon(b, PREVIEW); noSweep(b); setText(b.num, "")
                b.s.item = nil
                paint(b, "ready")
                shown = true
            else
                b.s.state = nil; b.s.shownIcon = nil; b.s.item = nil; b.s.sig = nil
                if b.s.flash then b.s.flash = nil; b.pulse:Stop() end
                noSweep(b); b:Hide()
            end
            if shown then
                n = n + 1
                b.s.want = n
            else
                b.s.want = nil
            end
        end
        -- one icon sits in the middle; two sit side by side
        for i = 1, 2 do
            local b = f.buttons[i]
            if b.s.want then
                local x = (2 - n) * (SIZE + GAP) / 2 + (b.s.want - 1) * (SIZE + GAP)
                if b.s.at ~= x then b.s.at = x; b:ClearAllPoints(); b:SetPoint("TOPLEFT", x, 0) end
                b:Show()
            end
        end
        if n > 0 then
            local ax, ay = home()
            if f.up ~= true or ax ~= K.ax or ay ~= K.ay or (tonumber(DB.scale) or 1) ~= K.all then K.apply() end
            if f.up ~= true then f.up = true; f:Show() end
        elseif f.up ~= false then
            f.up = false; f:Hide()
        end
        f:SetScript("OnUpdate", n > 0 and tick or nil)
    end
    local function safeUpdate()
        if DB and not pcall(update) then f.up = false; f:Hide() end
    end
    K.update = safeUpdate
    local wait = 0
    tick = function(_, dt)                 -- runs only while an icon is shown
        wait = wait + dt
        if wait < 0.2 then return end
        wait = 0
        safeUpdate()
    end

    -- Settings preview: shows the icons so you can see your changes and drag them.
    function K.isPlacing() return K.placing end
    function K.place(on)
        on = on and true or false
        if on == K.placing then if on then K.apply() end return end
        K.placing = on
        if on then K.apply() end
        safeUpdate()
    end

    -- /bb trinkets check: what it can read right now (handy to run once in a fight)
    function K.report()
        local now = GetTime()
        if not InCombatLockdown() then learn(now) end
        local function seen(ok, v)
            if not ok then return "error" end
            if secret(v) then return "HIDDEN" end
            return v == nil and "nothing" or "plain"
        end
        say("trinkets %s. In a fight: %s.", DB.trinkets ~= false and "ON" or "OFF", InCombatLockdown() and "yes" or "no")
        for _, slot in ipairs(SLOTS) do
            local rec = K.slots[slot]
            local okI, id = pcall(GetInventoryItemID, "player", slot)
            local tex, cd = "no such call", "no such call"
            if GetInventoryItemTexture then tex = seen(pcall(GetInventoryItemTexture, "player", slot)) end
            if GetInventoryItemCooldown then cd = seen(pcall(GetInventoryItemCooldown, "player", slot)) end
            local bag = "no such call"
            if rec and C_Container and C_Container.GetItemCooldown then bag = seen(pcall(C_Container.GetItemCooldown, rec.id)) end
            if not rec then
                say("  slot %d: empty or not read (item id %s).", slot, seen(okI, id))
            else
                local len = length(rec)
                local left = rec.start and rec.start + rec.dur - now
                say("  slot %d: item %d, %s, spell %s, cooldown %s, %s", slot, rec.id,
                    (rec.use == true and "has a Use") or (rec.use == false and "passive (not shown)") or "not loaded yet",
                    tostring(rec.spell or "none"), len and string.format("%ds", len) or "not known yet",
                    (left and left > 0) and string.format("cooling %ds (%s)", left, tostring(rec.why)) or "no timer running")
                say("    game says: item id %s, icon %s, slot cooldown %s, item cooldown %s; saved icon %s.",
                    seen(okI, id), tex, cd, bag, rec.icon and "yes" or "no")
            end
        end
        local share = num(DB.trinketShare)
        say("  other trinket's lock: %s.", (not share and "not seen yet") or (share > 1.5 and string.format("%ds", share)) or "none")
    end

    local watch = CreateFrame("Frame")
    local EVENTS = { PLAYER_ENTERING_WORLD = true, PLAYER_REGEN_DISABLED = true, PLAYER_REGEN_ENABLED = true,
                     BAG_UPDATE_COOLDOWN = true }
    local GEAR = { PLAYER_EQUIPMENT_CHANGED = true, GET_ITEM_INFO_RECEIVED = true, PLAYER_ENTERING_WORLD = true,
                   PLAYER_REGEN_ENABLED = true }
    local MINE = { UNIT_INVENTORY_CHANGED = true, UNIT_SPELLCAST_SUCCEEDED = true }
    for e in pairs(EVENTS) do pcall(watch.RegisterEvent, watch, e) end
    for e in pairs(GEAR) do pcall(watch.RegisterEvent, watch, e) end
    for e in pairs(MINE) do pcall(watch.RegisterUnitEvent, watch, e, "player") end
    watch:SetScript("OnEvent", function(_, event, unit, _, id)
        if not DB then return end
        if event == "GET_ITEM_INFO_RECEIVED" and not K.stale then return end   -- only while we wait for an item
        if GEAR[event] then K.stale = true; K.learnAt = 0 end
        if MINE[event] then
            if plain(unit, nil) ~= "player" then return end
            if event == "UNIT_INVENTORY_CHANGED" then K.stale = true; K.learnAt = 0
            elseif DB.trinkets ~= false then pcall(cast, id) end
        elseif not EVENTS[event] and not GEAR[event] then
            return
        end
        safeUpdate()
    end)
end
DRU.trinketBuild(); DRU.trinketBuild = nil

end   -- events block

-- (settings + macro code lives in its own block: Lua allows only 200 top-level locals)
local makeMacros, toggleSettings
do
---------------------------------------------------------------------------
-- Settings window (/bb). Plain words, big boxes, no commands to remember.
---------------------------------------------------------------------------
-- What each alert means, in plain words (shown in the settings window).
local PLAIN = {
    lowhp = { "Low health", "Shows your best defensive cooldown." },
    taunt = { "Taunt", "Your target isn't attacking you." },
    mocking = { "Mocking Blow", "Mark a loose enemy in melee when Taunt is on cooldown." },
    rescueShout = { "Challenging Shout", "Emergency recovery when enough loose enemies are within 10 yards." },
    kick = { "Interrupt", "Your target is casting." },
    loose = { "Loose mobs", "Mobs attacking your group." },
    block = { "Shield Block", "Less damage, more rage." },
    revenge = { "Revenge", "Ready after a block, dodge or parry. First attack on one enemy." },
    slam = { "Shield Slam", "Off cooldown." },
    vrush = { "Victory Rush", "Heal after a kill." },
    clap = { "Thunder Clap", "Use when ready. First attack when 2+ nearby enemies are detected." },
    demo = { "Demo Shout", "Mobs deal less damage." },
    execute = { "Execute", "Target under 20%." },
    cleave = { "Cleave", "Extra threat on 2+ enemies. 40 rage; 60 with Shield Slam or heavy hits. Hides when queued." },
    dump = { "Spend rage", "Heroic Strike on one enemy. Waits longer during heavy hits." },
    sunder = { "Sunder Armor", "Build your chosen stacks (5 on elites). Refresh with 5 seconds left." },
    rend = { "Rend", "Missing on your target (tanks and Arms)." },
    shout = { "Battle Shout", "Buff missing." },
    bloodrage = { "Bloodrage", "Low rage or before a pull. Hides below your low-health warning (at least 35%)." },
    fWhirl = { "Whirlwind", "Fury: your first attack, even on one enemy. Arms: 3 or more enemies." },
    fBlood = { "Bloodthirst (Fury)", "Ready. Second after Whirlwind." },
    fOver = { "Overpower", "The button lights up. Fury: only under 25 rage." },
    fDeath = { "Death Wish (Fury)", "Elites and packs of 2 or more." },
    fReck = { "Reckless Swings", "Ready and you have over 30% health. Arms: under 40 rage." },
    fBerserk = { "Berserker Rage (Fury)", "Under 30 rage, with Improved Berserker Rage." },
    aSpear = { "Spearing Strike (Arms)", "Ready and you have room for 15 rage." },
    aMortal = { "Mortal Strike (Arms)", "Ready." },
    aSlam = { "Slam (Arms)", "Ready and you are standing still." },
    aSweep = { "Sweeping Strikes (Arms)", "Ready, with 2 or more enemies." },
    oath = { "Oath of Light", "In a group, nobody has your Oath." },
    starfire = { "Starfire", "Eclipse is up." },
    rfury = { "Righteous Fury", "Tank threat buff missing." },
    seal = { "Seal", "No seal active." },
    holyshield = { "Holy Shield", "Not active." },
    swift = { "Swift Judgement", "Off cooldown." },
    judge = { "Judgement", "Off cooldown, seal active." },
    consecrate = { "Consecration", "Packs and elites." },
    holystrike = { "Holy Strike", "Off cooldown." },
    exorcism = { "Exorcism", "Undead and demons." },
    wrath = { "Hammer of Wrath", "Target under 20%." },
    lowmana = { "Low mana", "Under your Low mana setting." },
    bless = { "Blessing", "Blessing missing." },
    aura = { "Aura", "No aura active." },
    -- warlock
    fear = { "Fear", "Solo, 2+ mobs, health low." },
    trance = { "Free Shadow Bolt", "Nightfall proc." },
    soulfire = { "Soul Fire", "Decimation: fast and no shard, enemy under 35%." },
    drainlife = { "Drain Life", "Health under half." },
    drainsoul = { "Drain Soul", "Dying mob, shards low." },
    sburn = { "Shadowburn", "Finish a mob." },
    conflag = { "Conflagrate", "Immolate is on." },
    brand = { "Searing Pain", "Brand your pet's target." },
    corrupt = { "Corruption", "Missing on target." },
    bane = { "Bane of Agony", "Missing. Never early." },
    immolate = { "Immolate", "Missing on target." },
    siphon = { "Siphon Life", "Long fights." },
    wrack = { "Wrack", "DoTs are on. Channel for damage." },
    filler = { "Filler", "Shadow Bolt, wand or Incinerate." },
    armor = { "Demon Armor", "Buff missing." },
    pet = { "Summon pet", "No pet out." },
    soullink = { "Soul Link", "Not active." },
    curse = { "Curse", "Elites only." },
    mkstone = { "Make Healthstone", "None in bags." },
    lifetap = { "Life Tap", "Mana low, health fine." },
    funnel = { "Health Funnel", "Pet health low." },
    rest = { "Rest", "Between pulls: Life Tap or eat." },
    petrest = { "Heal pet", "Between pulls, pet under 60%." },
    noshards = { "No shards", "Drain Soul your next kill." },
    rof = { "Rain of Fire", "Group, 3+ mobs." },
}

---------------------------------------------------------------------------
-- Macro maker. WoW keeps macros inside the game (and on Blizzard's servers), so
-- editing the file on disk gets overwritten. The addon makes them in game instead,
-- using Blizzard's own CreateMacro. Normal macros: one press = one thing.
---------------------------------------------------------------------------
local Q = 134400   -- question-mark icon: with #showtooltip WoW shows the real spell icon

-- Sword and board: the shield macros put your shield on first (Icy Veins' "stance dance plus weapon
-- swap" idea), and BB Weapons puts your dual-wield off-hand (or two-hander) back. Items are found in
-- your bags and remembered per character by item number, so no names need typing. Weapons can be
-- swapped in combat; the macro text itself is only rewritten out of combat.
do
    local MH, OH = 16, 17
    local ONE = { INVTYPE_WEAPON = true, INVTYPE_WEAPONMAINHAND = true }
    local OFF = { INVTYPE_WEAPON = true, INVTYPE_WEAPONOFFHAND = true }
    local function slotOf(id)
        if type(id) ~= "number" or not (C_Item and C_Item.GetItemInfoInstant) then return nil end
        local ok, _, _, _, loc = pcall(C_Item.GetItemInfoInstant, id)
        return ok and type(loc) == "string" and loc or nil
    end
    local function level(id)
        local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        local ok, _, _, _, lvl = pcall(get, id)
        return ok and type(lvl) == "number" and lvl or 0
    end
    local function have(id)
        if type(id) ~= "number" then return false end
        local okE, eq = pcall(IsEquippedItem, id)
        if okE and eq == true then return true end
        local count = (C_Item and C_Item.GetItemCount) or GetItemCount
        local okC, n = pcall(count, id)
        return okC and type(n) == "number" and n > 0
    end
    local function equipped(slot)
        local ok, id = pcall(GetInventoryItemID, "player", slot)
        return ok and type(id) == "number" and id or nil
    end
    local function gear()
        DB.gear = DB.gear or {}
        local name = plain(UnitName("player"), "?") or "?"
        local key = name .. "-" .. tostring(GetRealmName and GetRealmName() or "")
        DB.gear[key] = DB.gear[key] or {}
        return DB.gear[key]
    end
    -- Returns shield id, one-hander id (only when your main hand is not one already), saved gear.
    function DRU.swordBoard()
        local g = gear()
        local mh, oh = equipped(MH), equipped(OH)
        local mhLoc, ohLoc = slotOf(mh), slotOf(oh)
        if ONE[mhLoc] then g.mh = mh elseif mhLoc == "INVTYPE_2HWEAPON" then g.two, g.oh = mh, nil end
        if OFF[ohLoc] then g.oh, g.two = oh, nil end
        if ohLoc == "INVTYPE_SHIELD" then g.shield = oh end
        local bestS, bestSL, best1, best1L = nil, -1, nil, -1
        local C = C_Container
        if C and C.GetContainerNumSlots and C.GetContainerItemID then
            for bag = 0, 4 do
                local okN, n = pcall(C.GetContainerNumSlots, bag)
                for slot = 1, (okN and type(n) == "number" and n or 0) do
                    local okI, id = pcall(C.GetContainerItemID, bag, slot)
                    local loc = okI and slotOf(id)
                    if loc == "INVTYPE_SHIELD" and level(id) > bestSL then bestS, bestSL = id, level(id) end
                    if ONE[loc] and level(id) > best1L then best1, best1L = id, level(id) end
                end
            end
        end
        local shield = (ohLoc == "INVTYPE_SHIELD" and oh) or (have(g.shield) and g.shield) or bestS
        local one
        if not ONE[mhLoc] then one = (have(g.mh) and g.mh) or best1 end
        return shield, one, g
    end
    -- the lines that put sword and board on (nothing when you have no shield)
    function DRU.boardLines()
        local shield, one = DRU.swordBoard()
        if not shield then return "" end
        local t = ""
        if one then t = string.format("/equipslot [noequipped:Shields] %d item:%d\n", MH, one) end
        return t .. string.format("/equipslot [noequipped:Shields] %d item:%d\n", OH, shield)
    end
    function DRU.weaponLines()
        local _, _, g = DRU.swordBoard()
        if have(g.two) then return string.format("/equipslot %d item:%d\n", MH, g.two) end
        if have(g.oh) then return string.format("/equipslot %d item:%d\n", OH, g.oh) end
        return ""
    end
    -- One button both ways, decided by stance (the macro reads the stance it started in, so the
    -- equip line and the stance line always agree): not in Defensive -> shield on + Defensive;
    -- in Defensive -> damage weapon back on + Berserker (Battle before you have it).
    function DRU.toggleLines()
        local shield, one, g = DRU.swordBoard()
        if not shield then return "" end
        one = one or (have(g.mh) and g.mh) or nil
        if have(g.two) and one then
            return string.format("/equipslot [stance:2] %d item:%d; %d item:%d\n", MH, g.two, MH, one)
                .. string.format("/equipslot [nostance:2] %d item:%d\n", OH, shield)
        end
        if have(g.oh) then
            return string.format("/equipslot [stance:2] %d item:%d; %d item:%d\n", OH, g.oh, OH, shield)
        end
        return string.format("/equipslot [nostance:2] %d item:%d\n", OH, shield)
    end
end
-- Every attack macro starts auto-attack. Defensive-only moves swap you back to
-- Defensive Stance first (press once = stance, again = the move), so they also
-- work after a stance dance. Shield Block rides along on Slam/Revenge - it is off
-- the global cooldown (Icy Veins' own "Shield Slam with Shield Block" macro idea).
local WARRIOR_MACROS = {
    -- rotation
    { "PA Slam", "#showtooltip Shield Slam\n/startattack\n/cast Shield Block\n/cast Shield Slam",
      "Shield Slam + Shield Block + auto-attack." },
    { "PA Revenge", "#showtooltip Revenge\n/startattack\n/cast [nostance:2] Defensive Stance; Shield Block\n/cast [stance:2] Revenge",
      "Revenge + Shield Block + auto-attack." },
    { "PA Clap", "#showtooltip Thunder Clap\n/startattack\n/cast Thunder Clap",
      "Thunder Clap + auto-attack." },
    { "PA Sunder", "#showtooltip Sunder Armor\n/startattack\n/cast Sunder Armor",
      "Sunder + auto-attack." },
    { "PA Rend", "#showtooltip Rend\n/startattack\n/cast Rend",
      "Rend + auto-attack." },
    { "PA Strike", "#showtooltip\n/startattack\n/cast [mod:shift] Cleave; Heroic Strike",
      "Heroic Strike. Shift: Cleave." },
    -- Execute does not work in Defensive Stance: first press swaps out (Berserker once you have it)
    { "PA Execute", function()
          local s = DRU.dpsStance()
          return "#showtooltip Execute\n/startattack\n/cast [stance:2] " .. s .. "; Execute"
      end, "Execute. In Defensive: 1st press leaves it, 2nd Execute." },
    { "PA VRush", "#showtooltip Victory Rush\n/startattack\n/cast Victory Rush",
      "Victory Rush + auto-attack." },
    { "PA Bloodrage", "#showtooltip Bloodrage\n/startattack\n/cast Bloodrage",
      "Bloodrage (free rage) + auto-attack." },
    { "PA Block", function()
          return "#showtooltip Shield Block\n/startattack\n" .. DRU.boardLines() .. "/cast [nostance:2] Defensive Stance; Shield Block"
      end, "Shield Block. Puts your shield on and goes Defensive first if needed (press again)." },
    -- threat / control
    { "PA Taunt", "#showtooltip Taunt\n/startattack\n/cast [nostance:2] Defensive Stance; [@mouseover,harm,nodead][] Taunt",
      "Mouseover taunt (goes Defensive first if needed)." },
    -- Wowhead's "clever interrupt": Pummel in Berserker, Shield Bash with a shield on,
    -- and with no shield outside Berserker the first press goes Berserker for Pummel
    { "PA Interrupt", function()
          if not spell["Berserker Stance"] then
              return "#showtooltip\n/startattack\n/cast [@mouseover,harm,nodead][] Shield Bash"
          end
          return "#showtooltip\n/startattack\n/cast [@mouseover,harm,nodead,stance:3][stance:3] Pummel; "
              .. "[@mouseover,harm,nodead,equipped:Shields][equipped:Shields] Shield Bash; Berserker Stance"
      end, "Mouseover interrupt: Pummel in Berserker, Shield Bash with a shield on." },
    { "PA Charge", function()
          -- Vanguard (talent, 25+): Charge works in Defensive, so don't leave it
          local okI, info = pcall(C_Spell.GetSpellInfo, "Vanguard")
          local vid = okI and type(info) == "table" and not sectable(info) and plain(info.spellID, nil)
          local known = vid and IsPlayerSpell and plain(IsPlayerSpell(vid), false)
          if known then return "#showtooltip Charge\n/startattack\n/cast Charge" end
          return "#showtooltip Charge\n/startattack\n/cast [nostance:1] Battle Stance; Charge"
      end,
      "Charge. Before Vanguard (25): 1st press Battle, 2nd Charge. Run /bb macros again after 25." },
    { "PA Pull", "#showtooltip\n/cast [equipped:Bows] Shoot Bow; [equipped:Guns] Shoot Gun; [equipped:Crossbows] Shoot Crossbow; Throw",
      "Ranged pull." },
    -- stance dancing in combat
    { "PA Overpower", "#showtooltip Overpower\n/startattack\n/cast [nostance:1] Battle Stance; Overpower",
      "Battle Stance, then Overpower." },
    { "PA Mocking", "#showtooltip Mocking Blow\n/startattack\n/cast [nostance:1] Battle Stance; Mocking Blow",
      "Battle Stance, then Mocking Blow." },
    { "PA Intercept", "#showtooltip Intercept\n/startattack\n/cast [nostance:3] Berserker Stance; Intercept",
      "Berserker Stance, then Intercept." },
    { "PA Fear Break", "#showtooltip Berserker Rage\n/cast [nostance:3] Berserker Stance; Berserker Rage",
      "Berserker Stance, then Berserker Rage." },
    -- Fury (dual wield): all in Berserker Stance
    { "PA Whirlwind", "#showtooltip Whirlwind\n/startattack\n/cast [nostance:3] Berserker Stance; Whirlwind",
      "Whirlwind (goes Berserker first if needed)." },
    { "PA Bloodthirst", "#showtooltip Bloodthirst\n/startattack\n/cast Bloodthirst",
      "Bloodthirst + auto-attack." },
    -- your burst racial rides along: it is off the global cooldown, so both go in one press
    { "PA Death Wish", function()
          local racial = ""
          for _, r in ipairs({ "Elune's Light", "Blood Fury", "Berserking" }) do
              if spell[r] then racial = "/cast " .. r .. "\n" break end
          end
          -- No spam (the user asked): BattleBuddyBurst(1) mutes the "not ready yet" voice while the lines
          -- run; BattleBuddyBurst() puts it back, wipes the red error lines and says the funny line only
          -- when Death Wish can really have gone off (not on every press while it cools down).
          -- both trinket slots by number (13, 14), so a new trinket works with no macro change
          return "#showtooltip Death Wish\n/startattack\n/run BattleBuddyBurst(1)\n" .. racial
              .. "/use 13\n/use 14\n/cast Death Wish\n/run BattleBuddyBurst()"
      end, "Death Wish + both trinket slots + your burst racial + auto-attack. Says a funny line once per Death Wish, no error spam." },
    -- Recklessness (level 50, Berserker Stance, 30 minute cooldown in Forever): its own button, never
    -- inside Death Wish (that one is ready every 3 minutes and would burn this one on trash).
    -- 1st press outside Berserker: stance only (trinkets wait for the real press). Quiet: no joke line.
    { "PA Recklessness", "#showtooltip Recklessness\n/startattack\n/run BattleBuddyBurst(1)\n"
          .. "/use [stance:3] 13\n/use [stance:3] 14\n/cast [nostance:3] Berserker Stance; Recklessness\n"
          .. "/run BattleBuddyBurst(nil,1)",
      "Recklessness (30 min) + both trinket slots. Goes Berserker first if needed (press again). Save it: boss under 20% or a fight you must win." },
    { "PA Reckless", "#showtooltip Reckless Swings\n/startattack\n/cast Reckless Swings",
      "Reckless Swings + auto-attack." },
    { "PA Retaliation", "#showtooltip Retaliation\n/startattack\n/cast [nostance:1] Battle Stance; Retaliation",
      "Battle Stance, then Retaliation. Press again after switching stance." },
    { "PA Wall", function()
          return "#showtooltip Shield Wall\n" .. DRU.boardLines() .. "/cast [nostance:2] Defensive Stance; Shield Wall"
      end, "Shield Wall. Puts your shield on and goes Defensive first if needed (press again)." },
    -- sword and board on / off (PvP and "oh no" moments)
    { "PA Board", function()
          local st = DRU.dpsStance()
          return "#showtooltip\n" .. DRU.toggleLines() .. "/cast [stance:2] " .. st .. "; Defensive Stance"
      end, "Sword and board on/off: shield + Defensive, press again for your weapon + Berserker." },
    { "PA Weapons", function()
          local st = DRU.dpsStance()
          return "#showtooltip " .. st .. "\n" .. DRU.weaponLines() .. "/cast [stance:2] " .. st
      end, "Back to your damage weapons (off-hand or two-hander) + damage stance." },
    -- PvP
    { "PA Disarm", "#showtooltip Disarm\n/startattack\n/cast [nostance:2] Defensive Stance; [@mouseover,harm,nodead][] Disarm",
      "Mouseover Disarm (goes Defensive first if needed)." },
    { "PA Hamstring", function()
          local st = DRU.dpsStance()
          return "#showtooltip Hamstring\n/startattack\n/cast [stance:2] " .. st .. "; [@mouseover,harm,nodead][] Hamstring"
      end, "Mouseover Hamstring (leaves Defensive first if needed)." },
    { "PA Fear Shout", "#showtooltip Intimidating Shout\n/cast Intimidating Shout",
      "Intimidating Shout (Fury talent): fear the enemies around you." },
    { "PA Stance", "#showtooltip\n/cast [stance:2] Battle Stance; Defensive Stance",
      "Swap stance: Defensive <-> Battle. Icon shows where it goes.", "PA Defensive" },
}

-- Paladin: no stances. Attacks start auto-attack; help spells work on the friend
-- under your mouse (or you). Different names so they never clash with warrior ones.
local PALADIN_MACROS = {
    { "PP Judge", "#showtooltip Judgement\n/startattack\n/cast Judgement",
      "Judgement + auto-attack (taunts with Seal of Fury)." },
    { "PP Taunt", "#showtooltip Judgement\n/startattack\n/cast [@mouseover,harm,nodead][] Judgement",
      "Mouseover Judgement taunt." },
    { "PP Snap", "#showtooltip Swift Judgement\n/startattack\n/cast [@mouseover,harm,nodead][] Swift Judgement\n/cast [@mouseover,harm,nodead][] Judgement",
      "Emergency taunt: Swift Judgement + Judgement." },
    { "PP Strike", "#showtooltip Holy Strike\n/startattack\n/cast Holy Strike",
      "Holy Strike + auto-attack." },
    { "PP Consecrate", "#showtooltip Consecration\n/startattack\n/cast Consecration",
      "Consecration + auto-attack." },
    { "PP Shield", "#showtooltip Holy Shield\n/startattack\n/cast Holy Shield",
      "Holy Shield + auto-attack." },
    { "PP Exorcism", "#showtooltip Exorcism\n/startattack\n/cast Exorcism",
      "Exorcism + auto-attack." },
    { "PP Stun", "#showtooltip Hammer of Justice\n/startattack\n/cast [@mouseover,harm,nodead][] Hammer of Justice",
      "Mouseover Hammer of Justice (stops casts)." },
    { "PP LoH", "#showtooltip Lay on Hands\n/cast [@mouseover,help,nodead][@player] Lay on Hands",
      "Lay on Hands on mouseover friend, or you." },
    { "PP Flash", "#showtooltip Flash of Light\n/cast [@mouseover,help,nodead][help,nodead][@player] Flash of Light",
      "Flash of Light on mouseover friend, target, or you.", known = "Flash of Light" },
    { "PP Holy Light", "#showtooltip Holy Light\n/cast [@mouseover,help,nodead][help,nodead][@player] Holy Light",
      "Holy Light on mouseover friend, target, or you.", known = "Holy Light" },
    { "PP Shock", "#showtooltip Holy Shock\n/cast [@mouseover,help,nodead][help,nodead][harm,nodead][@player] Holy Shock",
      "Holy Shock: heals a mouseover friend, or hits your enemy.", known = "Holy Shock" },
    { "PP BoP", "#showtooltip Blessing of Protection\n/cast [@mouseover,help,nodead][] Blessing of Protection",
      "Blessing of Protection on mouseover friend." },
    { "PP Freedom", "#showtooltip Blessing of Freedom\n/cast [@mouseover,help,nodead][@player] Blessing of Freedom",
      "Blessing of Freedom on mouseover friend, or you." },
    -- Wowhead (Prot): a mouseover dispel; Purify until you learn Cleanse
    { "PP Cleanse", function()
          local n = spell["Cleanse"] and "Cleanse" or "Purify"
          return "#showtooltip " .. n .. "\n/cast [@mouseover,help,nodead][help,nodead][@player] " .. n
      end, "Cleanse (or Purify) on mouseover friend, target, or you." },
    -- Icy Veins (Ret): Judgement is off the global cooldown, so it lands with Repentance without breaking it
    { "PP Repent", "#showtooltip Repentance\n/cast Repentance\n/cast Judgement", "Repentance + Judgement together." },
    -- Wowhead (Prot): cancel the bubble once it cleared the debuff
    { "PP Bubble Off", "/cancelaura Divine Shield", "Drop Divine Shield early." },
}
-- Druid: forms never cancel by accident (!), attacks start auto-attack, heals and buffs
-- work on the friend under your mouse (or you).
local CLASS_MACROS = { WARRIOR = WARRIOR_MACROS, PALADIN = PALADIN_MACROS, DRUID = {
    { "PD Bear", function()
          local f = spell["Dire Bear Form"] and "Dire Bear Form" or "Bear Form"
          return "#showtooltip " .. f .. "\n/cast !" .. f
      end, "Bear Form. Pressing it again never drops you out." },
    { "PD Cat", "#showtooltip Cat Form\n/cast !Cat Form", "Cat Form. Pressing it again never drops you out." },
    { "PD Maul", "#showtooltip Maul\n/startattack\n/cast Maul", "Maul + auto-attack." },
    { "PD Swipe", "#showtooltip Swipe\n/startattack\n/cast Swipe", "Swipe + auto-attack." },
    { "PD Growl", "#showtooltip Growl\n/startattack\n/cast [@mouseover,harm,nodead][] Growl", "Mouseover taunt." },
    { "PD Bash", "#showtooltip Bash\n/startattack\n/cast [@mouseover,harm,nodead][] Bash", "Mouseover Bash (stops casts)." },
    { "PD Claw", "#showtooltip Claw\n/startattack\n/cast Claw", "Claw + auto-attack." },
    { "PD Rake", "#showtooltip Rake\n/startattack\n/cast Rake", "Rake + auto-attack." },
    { "PD Rip", "#showtooltip Rip\n/startattack\n/cast Rip", "Rip + auto-attack." },
    { "PD Prowl", "#showtooltip Prowl\n/cast [nostealth] Prowl", "Prowl. Pressing it again never drops stealth." },
    { "PD Opener", function()
          if spell["Ravage"] then return "#showtooltip\n/startattack\n/cast [stealth] Ravage; Shred" end
          return "#showtooltip Shred\n/startattack\n/cast Shred"
      end, "From Prowl: Ravage (Shred before you have it)." },
    { "PD Rejuv", "#showtooltip Rejuvenation\n/cast [@mouseover,help,nodead][@player] Rejuvenation", "Rejuvenation on mouseover friend, or you." },
    { "PD Regrowth", "#showtooltip Regrowth\n/cast [@mouseover,help,nodead][@player] Regrowth", "Regrowth on mouseover friend, or you." },
    { "PD Swiftmend", "#showtooltip Swiftmend\n/cast [@mouseover,help,nodead][@player] Swiftmend", "Swiftmend on mouseover friend, or you." },
    { "PD Swift Heal", "#showtooltip Nature's Swiftness\n/cast Nature's Swiftness\n/cast [@mouseover,help,nodead][@player] Healing Touch",
      "Nature's Swiftness + Healing Touch on mouseover friend, or you.", known = "Nature's Swiftness" },
    { "PD Mark", "#showtooltip Mark of the Wild\n/cast [@mouseover,help,nodead][@player] Mark of the Wild", "Mark of the Wild on mouseover friend, or you." },
    { "PD Thorns", "#showtooltip Thorns\n/cast [@mouseover,help,nodead][@player] Thorns", "Thorns on mouseover friend (tank), or you." },
    { "PD Innervate", "#showtooltip Innervate\n/cast [@mouseover,help,nodead][@player] Innervate", "Innervate on mouseover healer, or you." },
},
-- Warlock: main nukes send your pet in too; DoTs, curses and Fear work on the mob
-- under your mouse (spread DoTs without changing target). Hold Shift = your focus
-- (Wowhead's Affliction tip: DoT / Fear the focus mob without switching targets).
-- Curses are their own macros: Icy Veins uses Elements on durable mobs, Weakness vs melee.
WARLOCK = {
    { "PK Bolt", "#showtooltip Shadow Bolt\n/petattack\n/cast [@mouseover,harm,nodead][] Shadow Bolt", "Shadow Bolt (mouseover or target); pet stays on your target." },
    { "PK Immolate", "#showtooltip Immolate\n/petattack\n/cast [mod:shift,@focus,harm,nodead][@mouseover,harm,nodead][] Immolate", "Immolate (mouseover or target; Shift = focus); pet stays on your target." },
    { "PK Searing", "#showtooltip Searing Pain\n/petattack\n/cast [@mouseover,harm,nodead][] Searing Pain", "Searing Pain (mouseover or target); pet stays on your target." },
    { "PK Conflag", "#showtooltip Conflagrate\n/petattack\n/cast [@mouseover,harm,nodead][] Conflagrate", "Conflagrate (mouseover or target); pet stays on your target." },
    { "PK Corruption", "#showtooltip Corruption\n/cast [mod:shift,@focus,harm,nodead][@mouseover,harm,nodead][] Corruption", "Mouseover Corruption. Shift: focus." },
    -- both names: Forever may call it Bane or Curse of Agony; only the one you know casts
    { "PK Agony", "#showtooltip\n/cast [mod:shift,@focus,harm,nodead][@mouseover,harm,nodead][] Bane of Agony\n/cast [mod:shift,@focus,harm,nodead][@mouseover,harm,nodead][] Curse of Agony",
      "Mouseover Agony. Shift: focus." },
    { "PK Siphon", "#showtooltip Siphon Life\n/cast [mod:shift,@focus,harm,nodead][@mouseover,harm,nodead][] Siphon Life", "Mouseover Siphon Life. Shift: focus." },
    -- the old "PK Curse" becomes Elements, so it keeps its action bar spot
    { "PK Elements", "#showtooltip Curse of the Elements\n/cast [mod:shift,@focus,harm,nodead][@mouseover,harm,nodead][] Curse of the Elements",
      "Curse of the Elements (level 20): bosses and tough mobs. Shift: focus.", "PK Curse" },
    { "PK Weakness", "#showtooltip Curse of Weakness\n/cast [mod:shift,@focus,harm,nodead][@mouseover,harm,nodead][] Curse of Weakness",
      "Curse of Weakness: big melee hitters. Shift: focus." },
    { "PK Fear", "#showtooltip Fear\n/cast [mod:shift,@focus,harm,nodead][@mouseover,harm,nodead][] Fear", "Mouseover Fear. Shift: focus." },
    { "PK Focus", "/focus [@mouseover,harm,nodead][]", "Make the mob under your mouse (or your target) your focus." },
    { "PK Drain Life", "#showtooltip Drain Life\n/cast [@mouseover,harm,nodead][] Drain Life", "Mouseover Drain Life." },
    { "PK Drain Soul", "#showtooltip Drain Soul\n/cast [@mouseover,harm,nodead][] Drain Soul", "Mouseover Drain Soul (shards)." },
    -- Icy Veins: AoE is for dungeon packs the tank holds, not solo questing
    { "PK Rain", "#showtooltip Rain of Fire\n/cast [@cursor] Rain of Fire", "Rain of Fire right where your mouse is (dungeon packs)." },
    { "PK Life Tap", "#showtooltip Life Tap\n/cast Life Tap", "Life Tap." },
    { "PK Healthstone", "#showtooltip\n/use Major Healthstone\n/use Greater Healthstone\n/use Healthstone\n"
          .. "/use Lesser Healthstone\n/use Minor Healthstone", "Eat your Healthstone (any size)." },
    { "PK Make Stone", "#showtooltip Create Healthstone\n/cast Create Healthstone", "Make a Healthstone." },
    { "PK Funnel", "#showtooltip Health Funnel\n/cast [@pet,exists,nodead] Health Funnel", "Heal your pet." },
    { "PK Wand", "#showtooltip Shoot\n/cast !Shoot", "Wand. Pressing it again never stops it." },
    { "PK Pet", "#showtooltip\n/petattack [@mouseover,harm,nodead][]", "Pet attacks mouseover mob, or your target." },
    { "PK Pet Back", "/petfollow", "Pet comes back to you." },
} }

CLASS_MACROS.PRIEST = {
    { "Priest Heal", "#showtooltip Flash Heal\n/cast [@mouseover,help,nodead][help,nodead][@player] Flash Heal", "Fast heal on your mouseover, target, or self." },
    { "Priest Shield", "#showtooltip Power Word: Shield\n/cast [@mouseover,help,nodead][help,nodead][@player] Power Word: Shield", "Shield your mouseover, target, or self." },
    { "Priest Renew", "#showtooltip Renew\n/cast [@mouseover,help,nodead][help,nodead][@player] Renew", "Renew your mouseover, target, or self." },
    { "Priest Penance", "#showtooltip Penance\n/cast [@mouseover,help,nodead][help,nodead][harm,nodead][@player] Penance", "Heal an ally or hit your enemy." },
    { "Priest Mending", "#showtooltip Prayer of Mending\n/cast [@mouseover,help,nodead][help,nodead][@player] Prayer of Mending", "Send a bouncing heal." },
    { "Priest Wand", "#showtooltip Shoot\n/cast !Shoot", "Start your wand." },
    { "Priest Dispel", "#showtooltip Dispel Magic\n/cast [@mouseover,help,nodead][@mouseover,harm,nodead][help,nodead][harm,nodead][@player] Dispel Magic",
      "Dispel Magic: mouseover friend or enemy, target, or you." },
}

-- Hunter: Icy Veins' pet macros (Beast Mastery / Marksmanship / Survival leveling pages)
CLASS_MACROS.HUNTER = {
    { "PH Mark", "#showtooltip Hunter's Mark\n/petattack\n/cast Hunter's Mark", "Hunter's Mark + send your pet in. Start fights with it." },
    { "PH Shot", "#showtooltip Auto Shot\n/petfollow [@target,noexists]\n/petattack [@pettarget,noexists]\n/cast !Auto Shot",
      "Auto Shot; pet attacks your target. Never stops Auto Shot." },
    { "PH Pet Back", "/petstopattack\n/petpassive\n/petfollow", "Pet stops, goes passive and comes back." },
}

-- Rogue: Wowhead says Pick Pocket fits in your opener (free gold); Icy Veins (Sub) puts
-- Premeditation in front of Ambush. Weapon-swap macros need your own weapon names: not made.
CLASS_MACROS.ROGUE = {
    { "PR Ambush", function()
          return "#showtooltip Ambush\n/cast [stealth] Pick Pocket\n" .. (spell["Premeditation"] and "/cast Premeditation\n" or "") .. "/cast Ambush"
      end, "From stealth: Pick Pocket, then Ambush." },
    { "PR Garrote", "#showtooltip Garrote\n/cast [stealth] Pick Pocket\n/cast Garrote", "From stealth: Pick Pocket, then Garrote." },
    { "PR Cheap Shot", "#showtooltip Cheap Shot\n/cast [stealth] Pick Pocket\n/cast Cheap Shot", "From stealth: Pick Pocket, then Cheap Shot." },
    { "PR Strike", "#showtooltip Sinister Strike\n/startattack\n/cast Sinister Strike", "Sinister Strike + auto-attack." },
    { "PR Kick", "#showtooltip Kick\n/cast [@mouseover,harm,nodead][] Kick", "Mouseover Kick." },
}

-- Mage: the guides have no macros; just the mouseover interrupt they all use
CLASS_MACROS.MAGE = {
    { "PM Counter", "#showtooltip Counterspell\n/cast [@mouseover,harm,nodead][] Counterspell", "Mouseover Counterspell." },
    { "PM Poly", "#showtooltip Polymorph\n/cast [mod:shift,@focus,harm,nodead][@mouseover,harm,nodead][] Polymorph", "Mouseover Polymorph. Shift: focus." },
    { "PM Wand", "#showtooltip Shoot\n/cast !Shoot", "Wand. Pressing it again never stops it." },
}
-- Shaman: melee hits start auto-attack, Shocks and Bolts work on the mob under your mouse,
-- heals on the friend under your mouse (or you). Shield and weapon pick the best one you
-- know (Icy Veins / Wowhead Forever: Water Shield once learned, Windfury Weapon from 30).
CLASS_MACROS.SHAMAN = {
    { "PS Shock", "#showtooltip Earth Shock\n/cast [@mouseover,harm,nodead][] Earth Shock", "Mouseover Earth Shock (stops casts)." },
    { "PS Purge", "#showtooltip Purge\n/cast [@mouseover,harm,nodead][] Purge", "Mouseover Purge." },
    { "PS Storm", "#showtooltip Stormstrike\n/startattack\n/cast Stormstrike", "Stormstrike + auto-attack." },
    { "PS Flame", "#showtooltip Flame Shock\n/cast [mod:shift,@focus,harm,nodead][@mouseover,harm,nodead][] Flame Shock",
      "Mouseover Flame Shock. Shift: focus." },
    { "PS Bolt", "#showtooltip Lightning Bolt\n/cast [@mouseover,harm,nodead][] Lightning Bolt", "Mouseover Lightning Bolt." },
    { "PS Chain", "#showtooltip Chain Lightning\n/cast [@mouseover,harm,nodead][] Chain Lightning", "Mouseover Chain Lightning." },
    { "PS Heal", function()
          local h = spell["Lesser Healing Wave"] and "Lesser Healing Wave" or "Healing Wave"
          return "#showtooltip " .. h .. "\n/cast [@mouseover,help,nodead][@player] " .. h
      end, "Heal your mouseover friend, or you." },
    { "PS Wave", "#showtooltip Healing Wave\n/cast [@mouseover,help,nodead][@player] Healing Wave",
      "Healing Wave on mouseover friend, or you.", known = "Riptide" },
    { "PS Riptide", "#showtooltip Riptide\n/cast [@mouseover,help,nodead][@player] Riptide",
      "Riptide on mouseover friend, or you.", known = "Riptide" },
    { "PS Chain Heal", "#showtooltip Chain Heal\n/cast [@mouseover,help,nodead][@player] Chain Heal",
      "Chain Heal on mouseover friend, or you.", known = "Riptide" },
    { "PS Swift Heal", "#showtooltip Nature's Swiftness\n/cast Nature's Swiftness\n/cast [@mouseover,help,nodead][@player] Healing Wave",
      "Nature's Swiftness + Healing Wave on mouseover friend, or you.", known = "Nature's Swiftness" },
    { "PS Shield", function()
          local h = spell["Water Shield"] and "Water Shield" or "Lightning Shield"
          return "#showtooltip " .. h .. "\n/cast " .. h
      end, "Your shield: Water Shield once you know it." },
    { "PS Weapon", function()
          local h = spell["Windfury Weapon"] and "Windfury Weapon" or "Rockbiter Weapon"
          return "#showtooltip " .. h .. "\n/cast " .. h
      end, "Weapon buff: Windfury once you know it, else Rockbiter." },
    { "PS Wolf", "#showtooltip Ghost Wolf\n/cast !Ghost Wolf", "Ghost Wolf. Pressing it again never drops you out." },
}

-- Battle Buddy names: every macro is "BB <name>". Old names (PA, PP, PD, PK, PH, PR, PM,
-- PS, Priest, plus any older rename in m[4]) are found and renamed in place, so each macro
-- keeps its action bar spot.
for _, list in pairs(CLASS_MACROS) do
    for _, m in ipairs(list) do
        local short = m[1]:match("^P[A-Z] (.+)$") or m[1]:match("^Priest (.+)$")
        if short then
            m.old = { m[1] }
            if m[4] then m.old[2] = m[4] end
            m[1] = "BB " .. short
        end
    end
end
DRU.CLASS_MACROS = CLASS_MACROS   -- read by tests
local function findMacro(m)
    local idx = GetMacroIndexByName(m[1])
    if idx and idx > 0 then return idx end
    for _, o in ipairs(m.old or {}) do
        idx = GetMacroIndexByName(o)
        if idx and idx > 0 then return idx end
    end
end

makeMacros = function()
    local list = CLASS_MACROS[CLASS]
    if not list then say("no macros for this class.") return end
    if InCombatLockdown() then say("can't create macros in combat.") return end
    if not (CreateMacro and EditMacro and GetMacroIndexByName) then say("macros unavailable.") return end
    local made, updated, failed = 0, 0, 0
    local mine = {}         -- healing macros wait until you know the spell
    for _, m in ipairs(list) do if not m.known or spell[m.known] then mine[#mine + 1] = m end end
    list = mine
    for _, m in ipairs(list) do
        local name, body = m[1], m[2]
        if type(body) == "function" then body = body() end   -- some macros depend on talents
        local idx = findMacro(m)   -- an old name is rewritten in place: it stays on your action bar
        local ok
        if idx and idx > 0 then
            ok = pcall(EditMacro, idx, name, Q, body)
            if ok then updated = updated + 1 end
        else
            local okC, newIdx = pcall(CreateMacro, name, Q, body, true)   -- true = this character only
            ok = okC and newIdx and newIdx > 0
            if not ok then   -- character slots full: use the shared (all characters) tab instead
                okC, newIdx = pcall(CreateMacro, name, Q, body, false)
                ok = okC and newIdx and newIdx > 0
            end
            if ok then made = made + 1 end
        end
        if not ok then failed = failed + 1 end
    end
    say("macros: %d new, %d updated%s.", made, updated, failed > 0 and (", " .. failed .. " failed (slots full?)") or "")
    say("Open /macro, character tab.")
    for _, m in ipairs(list) do say("  |cffffd100%s|r - %s", m[1], m[3]) end
end

-- Macros you already have stay up to date: after you learn a spell or level up (out of
-- combat), any of our macros whose text changed gets rewritten. Never makes new ones.
function DRU.refreshMacros()
    local list = CLASS_MACROS[CLASS]
    if not list or InCombatLockdown() or not (EditMacro and GetMacroIndexByName and GetMacroBody) then return end
    for _, m in ipairs(list) do
        local body = m[2]
        if type(body) == "function" then local ok, b = pcall(body); body = ok and b or nil end
        local idx = findMacro(m)
        if type(body) == "string" and idx and idx > 0 then
            local okB, old = pcall(GetMacroBody, idx)
            local okN, oldName = pcall(GetMacroInfo, idx)
            local renamed = okN and type(oldName) == "string" and oldName ~= m[1]
            if renamed or (okB and type(old) == "string" and old:gsub("%s+$", "") ~= body) then
                pcall(EditMacro, idx, m[1], Q, body)
            end
        end
    end
end
DRU.macroFrame = CreateFrame("Frame")
for _, ev in ipairs({ "PLAYER_LEVEL_UP", "LEARNED_SPELL_IN_TAB", "SPELLS_CHANGED", "PLAYER_REGEN_ENABLED",
                     "PLAYER_EQUIPMENT_CHANGED", "BAG_UPDATE_DELAYED" }) do   -- gear: the shield macros
    pcall(DRU.macroFrame.RegisterEvent, DRU.macroFrame, ev)
end
DRU.macroFrame:SetScript("OnEvent", function(_, ev)
    if ev == "PLAYER_REGEN_ENABLED" and not DRU.macroDirty then return end
    if InCombatLockdown() then DRU.macroDirty = true return end
    DRU.macroDirty = false
    if C_Timer and C_Timer.After then C_Timer.After(1, function() pcall(DRU.refreshMacros) end) end
end)

local settings
local function C(r, g, b) return r, g, b end

local function makeCheck(parent, label, tip, get, set)
    local b = CreateFrame("CheckButton", nil, parent)
    b:SetSize(22, 22)
    b:SetNormalTexture("Interface\\Buttons\\UI-CheckBox-Up")
    b:SetPushedTexture("Interface\\Buttons\\UI-CheckBox-Down")
    b:SetHighlightTexture("Interface\\Buttons\\UI-CheckBox-Highlight", "ADD")
    b:SetCheckedTexture("Interface\\Buttons\\UI-CheckBox-Check")
    b.text = b:CreateFontString(nil, "OVERLAY")
    styleText(b.text, 13, C(0.95, 0.95, 0.95))
    b.text:SetPoint("LEFT", b, "RIGHT", 2, 0)
    b.text:SetText(label)
    b:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
    if tip then
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(label, 1, 0.82, 0.2)
            GameTooltip:AddLine(tip, 1, 1, 1, true)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    b.refresh = function() b:SetChecked(get() and true or false) end
    return b
end

local function makeSlider(parent, label, minV, maxV, step, fmt, get, set)
    local s = CreateFrame("Slider", nil, parent)
    s:SetOrientation("HORIZONTAL")
    s:SetSize(190, 16)
    s:SetMinMaxValues(minV, maxV)
    s:SetValueStep(step)
    if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
    s:EnableMouseWheel(true)
    local track = s:CreateTexture(nil, "BACKGROUND")
    track:SetColorTexture(0.2, 0.2, 0.24, 1)
    track:SetPoint("LEFT"); track:SetPoint("RIGHT"); track:SetHeight(4)
    s:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    s.title = s:CreateFontString(nil, "OVERLAY")
    styleText(s.title, 13, C(1, 0.82, 0.2))
    s.title:SetPoint("BOTTOMLEFT", s, "TOPLEFT", 0, 2)
    s.title:SetText(label)
    s.val = s:CreateFontString(nil, "OVERLAY")
    styleText(s.val, 14, C(1, 1, 1))
    s.val:SetPoint("LEFT", s, "RIGHT", 10, 0)
    s:SetScript("OnValueChanged", function(self, v)
        v = math.floor(v / step + 0.5) * step
        if self.busy then return end
        set(v)
        self.val:SetText(string.format(fmt, v))
    end)
    s:SetScript("OnMouseWheel", function(self, d) self:SetValue(self:GetValue() + d * step) end)
    s.refresh = function()
        s.busy = true; s:SetValue(get()); s.busy = false
        s.val:SetText(string.format(fmt, get()))
    end
    return s
end

local function makeButton(parent, label, width, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 28); b:SetText(label); b:SetScript("OnClick", onClick)
    return b
end

local function heading(parent, text, y)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    styleText(fs, 15, C(1, 0.82, 0.2))
    fs:SetPoint("TOPLEFT", 16, y)
    fs:SetText(text)
    local line = parent:CreateTexture(nil, "ARTWORK")
    line:SetColorTexture(1, 0.82, 0.2, 0.25)
    line:SetPoint("TOPLEFT", fs, "BOTTOMLEFT", 0, -3); line:SetSize(328, 1)
    return fs
end

-- A missing upkeep buff (shout, mark, armor, shield, weapon) stays soft until an enemy is targeted
-- or a fight starts. Plain flags only (ctx.combat / ctx.hostile are never hidden values).
DRU.SOFT_CUES = { shout = true, motw = true, thorns = true, armor = true, sShield = true, sImbue = true }
function DRU.softCue(key)
    if not DB or DB.softBuffs == false or (key and not DRU.SOFT_CUES[key]) then return false end
    return not (ctx.combat == true or ctx.hostile == true)
end

-- The "BB Death Wish" macro calls this from its own key press (display and chat only: it casts nothing).
--   BattleBuddyBurst(1)  first line: the "not ready yet" voice off while the macro's lines run
--   BattleBuddyBurst()   last line: voice back as it was, red error lines wiped, and the funny line in
--                        /say - once per Death Wish (3 minute cooldown), never on every press.
-- Death Wish adds damage taken, so you are about to get beat up (the user asked for the joke).
DRU.burst = { said = -999, cast = -999, lines = {
    "DEATH WISH! Big hits incoming... mostly into my face!",
    "Cooldowns popped! Somebody heal me, I'm about to get beat up!",
    "Death Wish: 20% more damage, 100% more getting beat up!",
    "Warrior cooldowns GO! See you at the spirit healer!",
} }
function BattleBuddyBurst(start, quiet)
    local B = DRU.burst
    if start then
        local okG, was = pcall(GetCVar, "Sound_EnableErrorSpeech")
        if okG and (was == "0" or was == "1") and B.voice == nil then B.voice = was end
        pcall(SetCVar, "Sound_EnableErrorSpeech", "0")
        return
    end
    if B.voice ~= nil then pcall(SetCVar, "Sound_EnableErrorSpeech", B.voice); B.voice = nil end
    if UIErrorsFrame and UIErrorsFrame.Clear then pcall(UIErrorsFrame.Clear, UIErrorsFrame) end
    if quiet then return end   -- BB Recklessness: errors wiped, no Death Wish joke
    -- the line: Death Wish is known, its 3 minutes since our last real cast are over, and not said just now
    local now = GetTime()
    local cast = DRU.classCastAt and DRU.classCastAt["Death Wish"]
    if type(cast) == "number" and cast > B.cast then B.cast = cast end
    if not spell["Death Wish"] or now - B.cast < 175 or now - B.said < 60 then return end
    -- the game blocks addon chat lines in some fights (dungeon bosses): skip the joke instead of an error
    local lock = C_ChatInfo and C_ChatInfo.InChatMessagingLockdown
    local okL, locked = pcall(lock or function() return false end)
    if not okL or secret(locked) or locked then return end
    B.said = now
    local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
    if send then pcall(send, B.lines[math.random(#B.lines)], "SAY") end
end

-- Starter setup only changes presentation/features, never spell history or macros.
function DBagsAlertsState.starterSetup(restore)
    if not DB or InCombatLockdown() then say("Change the setup after combat.");return false end
    local keys={"scale","customSizes","locked","lux","off","stack","names","advice","target","casts","hideBlizz","cursor","buffNag","stanceNag","stanceGhost","stanceGhostAlpha","foodNag","stoneNag","stoneNeed","range","sound","dotBig","dotBigSound","attackNag","totemBar","totemFar"}
    local modules={healerMana={"enabled","range"},partyDefensives={"enabled","groupRange","placeholders"},petPanel={"enabled"},followBuddy={"enabled"}}
    if restore then
        local old=DB.starterBackup;if not old then say("No previous setup saved.");return false end
        for key,value in pairs(old.fields) do DB[key]=value.value end
        for name,fields in pairs(old.modules) do
            DB[name]=DB[name] or {};for key,value in pairs(fields) do DB[name][key]=value.value end
        end
        DB.starterBackup=nil
    else
        local old={fields={},modules={}}
        for _,key in ipairs(keys) do old.fields[key]={value=DB[key]};DB[key]=type(DEFAULTS[key])=="table" and CopyTable(DEFAULTS[key]) or DEFAULTS[key] end
        for name,fields in pairs(modules) do
            DB[name]=DB[name] or {};old.modules[name]={}
            for _,key in ipairs(fields) do old.modules[name][key]={value=DB[name][key]};DB[name][key]=false end
        end
        -- Retain the first pre-review setup if Starter is pressed twice.
        DB.starterBackup=DB.starterBackup or old
    end
    layout();DRU.applyHelperSize()
    say("Setup changed. /reload to finish applying it.")
    return true
end
local function buildSettings()
    local outer = CreateFrame("Frame", "DBagsAlertsSettings", UIParent, "BackdropTemplate")
    outer:SetSize(760, 580); outer:SetPoint("CENTER"); outer:SetFrameStrata("DIALOG")
    DBagsAlertsState.prepareSettingsWindow(outer, "main"); outer.opened = false
    -- The addon family shares one look: every window is a big WoW tooltip.
    outer:SetBackdrop({bgFile="Interface\\Buttons\\WHITE8X8",edgeFile="Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize=16,insets={left=4,right=4,top=4,bottom=4}})
    outer:SetBackdropColor(0.030,0.040,0.090,0.94);outer:SetBackdropBorderColor(0.730,0.740,0.780,1)
    local title=outer:CreateFontString(nil,"OVERLAY");styleText(title,20,1,0.82,0)
    title:SetPoint("TOPLEFT",24,-18);title:SetText("Battle Buddy")
    local close=CreateFrame("Button",nil,outer,"UIPanelCloseButton");close:SetPoint("TOPRIGHT",-12,-12)
    close:SetScript("OnClick",function() outer:Hide() end)
    outer.dbaTitle=title;outer.dbaClose=close
    local items,pages,tabs,independent={},{},{},{}
    outer.controls={};outer.pages=pages;outer.tabs=tabs
    local function refresh()
        for _,item in ipairs(items) do item.refresh() end
        for _,item in ipairs(independent) do
            item:EnableMouse(DB.customSizes);item:EnableMouseWheel(DB.customSizes);item:SetAlpha(DB.customSizes and 1 or 0.4)
        end
    end
    local function selectPage(key)
        if not pages[key] then key="display" end
        for name,page in pairs(pages) do
            page.scroll:SetShown(name==key)
            if DragbagEmporiumTheme then DragbagEmporiumTheme.Select(tabs[name],name==key)   -- gold underline on the open page
            else tabs[name]:SetAlpha(name==key and 1 or 0.65) end
        end
        DB.settingsPage=key;outer.selectedPage=key;refresh()
    end
    outer.selectPage=selectPage
    local function tr(text)
        local other = DBagsAlertsLocale
        return other and other.T(text) or text
    end
    local function page(key,label)
        label=tr(label)
        local index=#outer.tabs+1
        outer.tabs[index]=key
        local tab=makeButton(outer,label,140,function() selectPage(key) end)
        tab:SetPoint("TOPLEFT",20,-65-(index-1)*40);tabs[key]=tab
        local scroll=CreateFrame("ScrollFrame",nil,outer,"UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT",184,-62);scroll:SetPoint("BOTTOMRIGHT",-38,24)
        local body=CreateFrame("Frame",nil,scroll);body:SetWidth(510);scroll:SetScrollChild(body)
        local heading=body:CreateFontString(nil,"OVERLAY");styleText(heading,17,1,0.82,0.2)
        heading:SetPoint("TOPLEFT",8,0);heading:SetText(label)
        local result={body=body,scroll=scroll,y=-40};pages[key]=result
        return result
    end
    local function relayout() layout();tDirty.all=true;if DRU.applyHelperSize then DRU.applyHelperSize() end end
    local function check(page,key,label,tip,get,set)
        local widget=makeCheck(page.body,tr(label),tr(tip),get or function() return DB[key] end,set or function(v) DB[key]=v;relayout() end)
        widget:SetPoint("TOPLEFT",4,page.y);page.y=page.y-32
        widget.text:SetWidth(455);styleText(widget.text,14,0.94,0.94,0.9)
        items[#items+1]=widget;outer.controls[key]=widget;return widget
    end
    local function slider(page,key,label,lo,hi,step,fmt,get,set,custom)
        local widget=makeSlider(page.body,tr(label),lo,hi,step,fmt,get,set)
        widget:SetWidth(340);widget:SetPoint("TOPLEFT",12,page.y-22);page.y=page.y-66
        items[#items+1]=widget;outer.controls[key]=widget
        if custom then independent[#independent+1]=widget end
        return widget
    end
    local function button(page,key,label,callback)
        local widget=makeButton(page.body,tr(label),300,callback)
        widget:SetPoint("TOPLEFT",8,page.y);page.y=page.y-42;outer.controls[key]=widget;return widget
    end
    local display=page("display","Display")
    check(display,"locked","Lock HUD position","Uncheck to drag the HUD.")
    check(display,"stack","Large spell cue","Show one clear next-spell cue.")
    check(display,"names","Spell names","Show the spell name below the cue.")
    -- only when another add-on uses BattleBuddyHUD: its button in the middle, Battle Buddy's pieces around it
    if type(DBagsAlertsState.partner)=="table" then
        button(display,"suiteMode",DRU.suiteLabel(),DRU.suiteCycle)
        slider(display,"suiteAlpha","Suite layout opacity",20,100,5,"%d%%",function() return math.floor((DB.suiteAlpha or 1)*100+0.5) end,function(v) DB.suiteAlpha=v/100 end)
        button(display,"suiteTest","Show every piece",function() if DRU.suiteTest then DRU.suiteTest() end end)
    end
    check(display,"classic","Classic borders","Use WoW borders and glossy bars.",function() return DB.style~="clean" end,function(v) DB.style=v and "classic" or "clean";relayout() end)
    check(display,"sound","Alert sound","Play a sound for danger alerts.")
    check(display,"voice","Alert voice","Say danger alerts out loud.")
    check(display,"dotBig","Big DoT refresh","Big icon in the middle when a DoT needs recasting.",nil,function(v) DB.dotBig=v;if not v and DRU.dotBigShow then DRU.dotBigShow(nil,GetTime()) end end)
    check(display,"dotBigSound","DoT refresh sound","Play a sound when the big DoT icon shows.")
    button(display,"dotBigPlace","Big DoT size and place",function() selectPage("sizes");outer.selectPart("dotBig") end)
    button(display,"preview","Preview HUD",function() testUntil=GetTime()+8 end)
    button(display,"starter","Use starter setup",function() DBagsAlertsState.starterSetup();refresh() end)
    button(display,"restoreStarter","Restore my previous setup",function() DBagsAlertsState.starterSetup(true);refresh() end)
    local frames=page("frames","Frames")
    check(frames,"target","Target frame","Show the selected player's or enemy's health.")
    check(frames,"targetOfTarget","Target of Target","Show who your target is targeting, with a small health bar. Off by default.",nil,function(v) DB.targetOfTarget=v;if v then DB.target=true end;relayout();refresh() end)
    check(frames,"casts","Cast bars","Show your casts and target casts.")
    check(frames,"range","Aggro dots","Green: on you. Yellow: threat at risk. Red: on someone else.")
    check(frames,"swing","Swing timer","Show melee or ranged attack timing.",function() return not DB.off.swing end,function(v) DB.off.swing=not v or nil;relayout() end)
    do  -- the gold arrow over your target's nameplate (TargetArrow.lua)
        local function arrowNow() local a=DBagsAlertsState.targetArrow;if a and a.update then a.update() end end
        check(frames,"targetArrow","Target arrow","Big gold arrow over your target's nameplate.",nil,function(v) DB.targetArrow=v;arrowNow() end)
        slider(frames,"targetArrowSize","Target arrow size",0.5,2,0.05,"%.2fx",function() return DB.targetArrowSize or 1 end,function(v) DB.targetArrowSize=v;arrowNow() end)
        check(frames,"cdmInvisible","Hide Blizzard's Cooldown Manager","Makes it invisible but keeps it on, so Battle Buddy can still read your buffs in a fight. Set its bars to Always Visible in Edit Mode.",nil,function(v) DB.cdmInvisible=v;local i=DBagsAlertsState.cdmInvisible;if i and i.Update then i.Update() end end)
        if CLASS=="WARRIOR" or CLASS=="SHAMAN" then
            check(frames,"flurry","Flurry tracker","Flurry charges next to the next-spell cue. Needs the talent, and Flurry in the game's Cooldown Manager (Tracked Buffs). /bb flurry checks it.",nil,function(v) DB.flurry=v;local f=DBagsAlertsState.flurry;if f and f.update then f.update() end end)
        end
    end
    check(frames,"hideBlizz","Hide Blizzard frames","Turning this off needs /reload to restore the default frames.",nil,function(v) DB.hideBlizz=v;if v then hideBlizzard() else say("/reload restores Blizzard frames.") end end)
    local sizes=page("sizes","Sizes")
    slider(sizes,"scale","Whole HUD",0.6,2,0.05,"%.2fx",function() return DB.scale end,function(v) DB.scale=v;relayout() end)
    check(sizes,"customSizes","Separate sizes","Off by default. Turn on to resize each part.",nil,function(v) DB.customSizes=v;relayout();refresh() end)
    -- One selected component at a time, rather than a wall of sliders.
    local parts={
        {"target","Target frame",280,9},{"health","Health bar",280,14},{"power","Power bar",280,18},
        {"playerCast","Your cast bar",253,26},{"targetCast","Target cast bar",257,20},
        {"threat","Threat bar",280,3},{"swing","Swing timer",280,3},{"pet","Pet frame",356,19},
        {"alerts","Spell cues"},{"dots","Debuff timers"},{"cooldowns","Cooldown row"},
        {"buff","Buff reminder"},{"stance","Stance reminder"},{"food","Food reminder"},{"stone","Weapon stone"},
        {"player","All player bars",false},{"casts","Both cast bars",false},{"helpers","All reminders",false},
        {"dotBig","Big DoT alert",false,0,"dot"},   -- its own sliders: it is not part of the HUD block
        {"attackBig","Attack alert",false,0,"attack"},
    }
    if CLASS=="SHAMAN" and DRU.totems then parts[#parts+1]={"totemBar","Totem bar",false,0,"totem"} end
    if DRU.trinkets then parts[#parts+1]={"trinketBar","Trinkets",false,0,"trinket"} end
    -- The big DoT alert: size, place and opacity work without "Separate sizes". Any change shows
    -- the alert so you see it; it can also be dragged while it is shown this way.
    DRU.dotBigMoved=refresh
    if outer.HookScript then outer:HookScript("OnHide",function() if DRU.dotBigPlace then DRU.dotBigPlace(false) end end) end
    local function dotBigGroup(group)
        local function show() if DRU.dotBigPlace then DRU.dotBigPlace(true) end end
        slider(group,"dotBigSize","Size",0.5,3,0.05,"%.2fx",function() return DB.dotBigSize or 1 end,function(v) DB.dotBigSize=v;show() end)
        slider(group,"dotBigX","Left / right",-1000,1000,5,"%d px",function() return DB.dotBigX or 0 end,function(v) DB.dotBigX=v;show() end)
        slider(group,"dotBigY","Up / down",-600,600,5,"%d px",function() return DB.dotBigY or 160 end,function(v) DB.dotBigY=v;show() end)
        slider(group,"dotBigAlpha","Opacity",20,100,5,"%d%%",function() return math.floor((DB.dotBigAlpha or 1)*100+0.5) end,function(v) DB.dotBigAlpha=v/100;show() end)
        button(group,"dotBigMove","Show it (drag to move)",function() if DRU.dotBigPlace then DRU.dotBigPlace(not DRU.dotBigPlacing()) end end)
        button(group,"dotBigReset","Put it back",function() DB.dotBigSize,DB.dotBigX,DB.dotBigY,DB.dotBigAlpha=1,0,160,1;show();refresh() end)
    end
    -- The ATTACK! alert: the same four sliders, show and reset.
    if DRU.attack then DRU.attack.moved=refresh end
    if outer.HookScript then outer:HookScript("OnHide",function() if DRU.attack then DRU.attack.place(false) end end) end
    local function attackBigGroup(group)
        local A=DRU.attack
        local function show() if A then A.place(true) end end
        slider(group,"attackBigSize","Size",0.5,3,0.05,"%.2fx",function() return DB.attackBigSize or 1 end,function(v) DB.attackBigSize=v;show() end)
        slider(group,"attackBigX","Left / right",-1000,1000,5,"%d px",function() if DRU.suiteOn and DRU.suiteOn() then return DB.suiteAttackX or 0 end return DB.attackBigX or 0 end,function(v) if DRU.suiteOn and DRU.suiteOn() then DB.suiteAttackX=v else DB.attackBigX=v end;show() end)
        slider(group,"attackBigY","Up / down",-600,600,5,"%d px",function() if DRU.suiteOn and DRU.suiteOn() then return DB.suiteAttackY or 0 end return DB.attackBigY or 250 end,function(v) if DRU.suiteOn and DRU.suiteOn() then DB.suiteAttackY=v else DB.attackBigY=v end;show() end)
        slider(group,"attackBigAlpha","Opacity",20,100,5,"%d%%",function() return math.floor((DB.attackBigAlpha or 1)*100+0.5) end,function(v) DB.attackBigAlpha=v/100;show() end)
        button(group,"attackBigMove","Show it (drag to move)",function() if A then A.place(not A.isPlacing()) end end)
        button(group,"attackBigReset","Put it back",function() DB.attackBigSize,DB.attackBigAlpha=1,1;if DRU.suiteOn and DRU.suiteOn() then DB.suiteAttackX,DB.suiteAttackY=nil,nil else DB.attackBigX,DB.attackBigY=0,250 end;show();refresh() end)
    end
    -- The Shaman totem bar: the same four sliders, show and reset.
    if DRU.totems then DRU.totems.moved=refresh end
    if outer.HookScript then outer:HookScript("OnHide",function() if DRU.totems then DRU.totems.place(false) end end) end
    local function totemBarGroup(group)
        local T=DRU.totems
        local function show() if T then T.place(true) end end
        slider(group,"totemBarSize","Size",0.5,3,0.05,"%.2fx",function() return DB.totemBarSize or 1 end,function(v) DB.totemBarSize=v;show() end)
        slider(group,"totemBarX","Left / right",-1000,1000,5,"%d px",function() return DB[DRU.pk("totemBarX")] or 0 end,function(v) DB[DRU.pk("totemBarX")]=v;show() end)
        slider(group,"totemBarY","Up / down",-600,600,5,"%d px",function() return DB[DRU.pk("totemBarY")] or 0 end,function(v) DB[DRU.pk("totemBarY")]=v;show() end)
        slider(group,"totemBarAlpha","Opacity",20,100,5,"%d%%",function() return math.floor((DB.totemBarAlpha or 1)*100+0.5) end,function(v) DB.totemBarAlpha=v/100;show() end)
        button(group,"totemBarMove","Show it (drag to move)",function() if T then T.place(not T.isPlacing()) end end)
        button(group,"totemBarReset","Put it back",function() DB.totemBarSize,DB[DRU.pk("totemBarX")],DB[DRU.pk("totemBarY")],DB.totemBarAlpha=1,0,0,1;show();refresh() end)
    end
    -- The trinket icons: the same four sliders, show and reset.
    if DRU.trinkets then DRU.trinkets.moved=refresh end
    if outer.HookScript then outer:HookScript("OnHide",function() if DRU.trinkets then DRU.trinkets.place(false) end end) end
    local function trinketGroup(group)
        local K=DRU.trinkets
        local function show() if K then K.place(true) end end
        slider(group,"trinketSize","Size",0.5,3,0.05,"%.2fx",function() return DB.trinketSize or 1 end,function(v) DB.trinketSize=v;show() end)
        slider(group,"trinketX","Left / right",-1000,1000,5,"%d px",function() return DB[DRU.pk("trinketX")] or 0 end,function(v) DB[DRU.pk("trinketX")]=v;show() end)
        slider(group,"trinketY","Up / down",-600,600,5,"%d px",function() return DB[DRU.pk("trinketY")] or 0 end,function(v) DB[DRU.pk("trinketY")]=v;show() end)
        slider(group,"trinketAlpha","Opacity",20,100,5,"%d%%",function() return math.floor((DB.trinketAlpha or 1)*100+0.5) end,function(v) DB.trinketAlpha=v/100;show() end)
        button(group,"trinketMove","Show it (drag to move)",function() if K then K.place(not K.isPlacing()) end end)
        button(group,"trinketReset","Put it back",function() DB.trinketSize,DB[DRU.pk("trinketX")],DB[DRU.pk("trinketY")],DB.trinketAlpha=1,0,0,1;show();refresh() end)
    end
    local partLabel=sizes.body:CreateFontString(nil,"OVERLAY");styleText(partLabel,16,1,0.82,0.2)
    partLabel:SetPoint("TOP",sizes.body,"TOP",0,sizes.y-6)
    local partGroups={};outer.partGroups=partGroups;local selected=1
    local function selectPart(key)
        for i,entry in ipairs(parts) do if entry[1]==key then selected=i end end
        for i,group in ipairs(partGroups) do group.body:SetShown(i==selected) end
        partLabel:SetText(parts[selected][2]);DB.layoutPart=parts[selected][1]
    end
    outer.selectPart=selectPart
    local previous=makeButton(sizes.body,"<",38,function() selectPart(parts[(selected-2)%#parts+1][1]) end)
    previous:SetPoint("TOPLEFT",8,sizes.y)
    local nextPart=makeButton(sizes.body,">",38,function() selectPart(parts[selected%#parts+1][1]) end)
    nextPart:SetPoint("TOPRIGHT",-8,sizes.y)
    sizes.y=sizes.y-50
    for i,entry in ipairs(parts) do
        local key,label,w,h,own=unpack(entry)
        local frame=CreateFrame("Frame",nil,sizes.body);frame:SetSize(490,350);frame:SetPoint("TOPLEFT",0,sizes.y)
        local group={body=frame,y=0};partGroups[i]=group
        if own=="attack" then attackBigGroup(group) elseif own=="totem" then totemBarGroup(group) elseif own=="trinket" then trinketGroup(group) elseif own then dotBigGroup(group) else
        slider(group,"size_"..key,"Size",0.6,2,0.05,"%.2fx",function() return DB.partSizes[key] or 1 end,
            function(v) if DB.customSizes then DB.partSizes[key]=v;relayout() end end,true)
        end
        if w then
            for _,field in ipairs({{"width","Width",120,600,5,w},{"height",key=="pet" and "Pet health height" or "Health bar height",3,80,1,h}}) do
                local fieldKey,fieldLabel,lo,hi,step,default=unpack(field)
                if fieldKey=="height" and key~="target" and key~="pet" then fieldLabel="Height" end
                local dbKey=key=="target" and (fieldKey=="width" and "targetWidth" or "targetHeight")
                slider(group,dbKey or ("geometry_"..key.."_"..fieldKey),fieldLabel,lo,hi,step,"%d px",function()
                    local G=DB[DRU.pk("geometry")]
                    return dbKey and DB[DRU.pk(dbKey)] or (G and G[key] and G[key][fieldKey]) or default
                end,function(v)
                    if not DB.customSizes then return end
                    local gk=DRU.pk("geometry")
                    if dbKey then DB[DRU.pk(dbKey)]=v else DB[gk]=DB[gk] or {};DB[gk][key]=DB[gk][key] or {};DB[gk][key][fieldKey]=v end
                    relayout()
                end,true)
            end
        end
        if w~=false then
            for _,axis in ipairs({{"x","Left / right",-800,800},{"y","Up / down",-600,600}}) do
                local field,label,lo,hi=unpack(axis)
                local dbKey=key=="target" and (field=="x" and "targetX" or "targetY")
                slider(group,dbKey or ("geometry_"..key.."_"..field),label,lo,hi,5,"%d px",function()
                    local G=DB[DRU.pk("geometry")]
                    return dbKey and DB[DRU.pk(dbKey)] or (G and G[key] and G[key][field]) or 0
                end,function(v)
                    if not DB.customSizes then return end
                    local gk=DRU.pk("geometry")
                    if dbKey then DB[DRU.pk(dbKey)]=v else DB[gk]=DB[gk] or {};DB[gk][key]=DB[gk][key] or {};DB[gk][key][field]=v end
                    relayout()
                end,true)
            end
        end
    end
    selectPart(DB.layoutPart or "target")
    sizes.y=sizes.y-350
    slider(sizes,"partySize","Party cooldown icons",20,44,2,"%d px",function() return DB.partyDefensives and DB.partyDefensives.size or 28 end,
        function(v) DB.partyDefensives=DB.partyDefensives or {};DB.partyDefensives.size=v;if DBagsAlertsState.partyDefensives then DBagsAlertsState.partyDefensives.update() end end)
    slider(sizes,"characterRingSize","Character marker size",24,200,2,"%d px",function() return DB.characterRingSize end,
        function(v) DB.characterRingSize=v; DBagsAlertsState.cursorRefresh() end)
    slider(sizes,"characterRingHeight","Character marker height",-240,120,5,"%d px",function() return DB.characterRingHeight end,
        function(v) DB.characterRingHeight=v; DBagsAlertsState.cursorRefresh() end)
    slider(sizes,"cursorSize","Cursor ring",24,120,4,"%d px",function() return DB.cursorSize or 48 end,
        function(v) DB.cursorSize=v;if DBagsAlertsState.cursorRefresh then DBagsAlertsState.cursorRefresh() end end)
    button(sizes,"petSize","Pet size and position",function() if DBagsAlertsState.openPetSettings then DBagsAlertsState.openPetSettings() end end)
    button(sizes,"resetSizes","Reset separate sizes",function() for key in pairs(DB.partSizes) do DB.partSizes[key]=1 end;DB[DRU.pk("targetWidth")]=280;DB[DRU.pk("targetHeight")]=9;DB[DRU.pk("targetX")]=0;DB[DRU.pk("targetY")]=0;DB[DRU.pk("geometry")]={};relayout();refresh() end)
    local reminders=page("reminders","Reminders")
    check(reminders,"attackNag","Attack reminder","Big ATTACK! when you fight without auto-attacking. Right-click the enemy, the Interact key or any BB macro starts it.",nil,function(v) DB.attackNag=v;if DRU.attack then DRU.attack.update() end end)
    button(reminders,"attackBigPlace","Attack reminder size and place",function() selectPage("sizes");outer.selectPart("attackBig") end)
    if CLASS=="SHAMAN" and DRU.totems then
        check(reminders,"totemBar","Totem bar","Your totems with time left. Red FAR = you walked out of its range.",nil,function(v) DB.totemBar=v;DRU.totems.update() end)
        check(reminders,"totemFar","Totems far warning","Big TOTEMS FAR in a fight when you leave your buff totems behind.",nil,function(v) DB.totemFar=v;DRU.totems.update() end)
        button(reminders,"totemBarPlace","Totem bar size and place",function() selectPage("sizes");outer.selectPart("totemBar") end)
    end
    if DRU.trinkets then
        check(reminders,"trinkets","Trinket icons","Trinkets with a Use. Gold = ready. Dark with seconds = cooling down.",nil,function(v) DB.trinkets=v;DRU.trinkets.update() end)
        check(reminders,"trinketSound","Trinket ready sound","A soft sound when a trinket comes back in a fight.")
        button(reminders,"trinketPlace","Trinket size and place",function() selectPage("sizes");outer.selectPart("trinketBar") end)
    end
    for _,entry in ipairs({{"buffNag","Missing buff","Remind me about Battle Shout and other upkeep buffs."},
        {"stanceNag","Stance","Warn when in the wrong stance: Defensive to tank, Berserker for Fury."},
        {"stanceGhost","Stance ghost","Warrior: the wrong stance you sit in fills the screen, very faint."},{"foodNag","Food buff","Show food I can eat for the XP buff."},
        {"stoneNag","Weapon stone","Remind me to sharpen or weight my weapon."},{"stoneNeed","Missing weapon stone","Show when I have no stone in my bags."},
        {"advice","Rage tips","Show short rage-spending advice."},{"cursor","Cursor ring","Keep the cursor easy to find."},
        {"cursorCombat","Cursor ring in combat only","Hide the ring outside combat."},
        {"characterRing","Character marker","Show a class-colored plus during combat."}}) do
        if entry[1] == "characterRing" or entry[1] == "characterRingZoom" then
            check(reminders,entry[1],entry[2],entry[3],function() return DB[entry[1]] end,
                function(v) DB[entry[1]] = v; DBagsAlertsState.cursorRefresh() end)
        else
            check(reminders,entry[1],entry[2],entry[3])
        end
    end
    local alerts=page("alerts","Alerts")
    for _,alert in ipairs(ALERTS) do
        -- No plain name written for this alert: use its own on-screen word in normal case
        -- ("WAR STOMP" -> "War Stomp"), never the code key ("stomp").
        local key=alert.key
        local text=PLAIN[key] or {type(alert.label)=="string" and alert.label~="" and (alert.label:lower():gsub("(%a)([%w']*)",function(a,b)
            local word=a..b
            if word=="and" or word=="of" or word=="the" or word=="with" then return word end
            return a:upper()..b end):gsub("^%l",string.upper)) or alert.icon or key,""}
        check(alerts,"alert_"..key,text[1],text[2],function() return not DB.off[key] end,function(v) DB.off[key]=not v or nil;relayout() end)
    end
    check(alerts,"cooldowns","Cooldown row","Show learned cooldowns below your bars.",function() return not DB.off.cooldowns end,function(v) DB.off.cooldowns=not v or nil;relayout() end)
    local thresholds=page("thresholds","Class settings")
    slider(thresholds,"lowHp","Low health",10,80,5,"%d%%",function() return DB.lowHp end,function(v) DB.lowHp=v end)
    if CLASS=="WARRIOR" then
        slider(thresholds,"dumpAt","Spend rage",30,100,5,"%d",function() return DB.dumpAt end,function(v) DB.dumpAt=v;relayout() end)
        slider(thresholds,"dumpTank","Spend rage while taking heavy hits",50,100,5,"%d",function() return DB.dumpTank or 90 end,function(v) DB.dumpTank=v end)
        slider(thresholds,"shoutMinimum","Loose enemies for Challenging Shout",2,8,1,"%d",
            function() return DB.shoutMinimum or 3 end,function(v) DB.shoutMinimum=v end)
        slider(thresholds,"sunderGoal","Sunder stacks on normal mobs",0,5,1,"%d",function() return DB.sunderGoal end,function(v) DB.sunderGoal=v end)
    else
        slider(thresholds,"lowMana","Low mana",5,60,5,"%d%%",function() return DB.lowMana end,function(v) DB.lowMana=v end)
        if CLASS=="WARLOCK" then slider(thresholds,"shardGoal","Keep Soul Shards",1,20,1,"%d",function() return DB.shardGoal or 5 end,function(v) DB.shardGoal=v end)
            check(thresholds,"drainFill","Drain Life as filler","Affliction from level 30. Off: wand or Shadow Bolt.") end
        if CLASS=="PALADIN" then check(thresholds,"tank","Tank mode","Use tank buff reminders.") end
    end
    local group=page("group","Group")
    if DBagsAlertsState.healFrames and DBagsAlertsState.healFrames.chart then
        local heals=DBagsAlertsState.healFrames
        local function get(k) return function() return heals.config()[k] end end
        local function set(k) return function(v) heals.config()[k]=v;heals.update() end end
        check(group,"healFrames","Healing icons on group frames","Healers: each friend's frame shows a heal that fits their health. You cast it yourself. Friends don't need Battle Buddy.",get("enabled"),set("enabled"))
        check(group,"healLeft","Healing icons on the left side","Uncheck for the right side.",get("left"),set("left"))
        slider(group,"healSize","Healing icon size",14,48,2,"%d px",get("size"),set("size"))
        slider(group,"healDanger","Red icon: health under",15,60,5,"%d%%",get("danger"),set("danger"))
        slider(group,"healHurt","Gold icon: health under",40,90,5,"%d%%",get("hurt"),set("hurt"))
        slider(group,"healLight","Green icon: health under",50,100,5,"%d%%",get("light"),set("light"))
        button(group,"healSample","Show sample healing icons",function() if not heals.sample() then say("Join a group first.") end end)
    end
    button(group,"healer","Healer checks",function() if DBagsAlertsState.openHealerSettings then DBagsAlertsState.openHealerSettings() end end)
    button(group,"party","Party cooldowns",function() if DBagsAlertsState.openPartyDefensives then DBagsAlertsState.openPartyDefensives() end end)
    button(group,"groupRange","Group distance warning",function() if DBagsAlertsState.openGroupRange then DBagsAlertsState.openGroupRange() end end)
    button(group,"follow","Follow buddy",function() if DBagsAlertsState.openFollowBuddy then DBagsAlertsState.openFollowBuddy() end end)
    local tools=page("tools","Tools")
    button(tools,"pets","Pet controls",function() if DBagsAlertsState.openPetSettings then DBagsAlertsState.openPetSettings() end end)
    if CLASS == "PRIEST" then
        button(thresholds, "priestMode", "Change Priest mode", function()
            local nextMode = { Auto = "Shadow", Shadow = "Holy", Holy = "Discipline", Discipline = "Auto" }
            DB.priestMode = nextMode[DB.priestMode or "Auto"] or "Auto"
            say("Priest mode: " .. DB.priestMode)
        end)
    end
    if CLASS_MACROS[CLASS] then button(tools,"macros","Create or update macros",makeMacros) end
    button(tools,"debug","Debug and Lua errors",function() if DBagsAlertsDebug then DBagsAlertsDebug.open() end end)
    for _,page in pairs(pages) do
        local height=math.max(460,-page.y+24);page.body:SetHeight(height)
        local scrollbar=rawget(page.scroll,"ScrollBar")
        if scrollbar then scrollbar:SetShown(height>494) end
    end
    outer.refresh=refresh;selectPage(DB.settingsPage or "display")
    if UISpecialFrames then table.insert(UISpecialFrames,"DBagsAlertsSettings") end
    DBagsAlertsState.settingsFrame=outer
    return outer
end

toggleSettings = function()
    if not settings then settings = buildSettings() end
    if settings:IsShown() and settings.opened then settings:Hide() return end
    settings.opened = true
    settings.refresh()
    DBagsAlertsState.showSettingsWindow(settings, "main")
end

end   -- settings + macro block

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
local function desc(v)
    if secret(v) then return "|cffff5555SECRET|r" end
    if sectable(v) then return "|cffff5555SECRET TABLE|r" end
    return tostring(v)
end

SLASH_DBAGSALERTS1 = "/bb"
SLASH_DBAGSALERTS2 = "/bbuddy"
SLASH_DBAGSALERTS3 = "/battlebuddy"
SLASH_DBAGSALERTS4 = "/pa"    -- old name, still works
SLASH_DBAGSALERTS5 = "/dba"
SlashCmdList.DBAGSALERTS = function(msg)
    if not DB then
        local option = (msg or ""):lower():match("^%s*(%S*)")
        if (option=="" or option=="settings" or option=="options") and DBagsAlertsState.openPetSettings then
            DBagsAlertsState.openPetSettings()
        else say("Use /dbapet for pet controls on this class.") end
        return
    end
    local cmd, rest = (msg or ""):lower():match("^(%S*)%s*(.-)$")
    if cmd == "" or cmd == "settings" or cmd == "options" then
        toggleSettings()
    elseif cmd == "starter" or cmd == "restore" then
        DBagsAlertsState.starterSetup(cmd=="restore")
    elseif cmd == "unlock" or cmd == "lock" then
        DB.locked = cmd == "lock"; layout(); if DRU.totems then DRU.totems.update() end
        if DRU.trinkets then DRU.trinkets.update() end
        say(DB.locked and "locked." or "unlocked. Drag to move, scroll to resize.")
    elseif cmd == "macros" or cmd == "macro" then
        makeMacros()
    elseif cmd == "oldlook" or cmd == "newlook" then
        DB.lux = cmd == "newlook"
        layout()
        say(DB.lux and "floating layout on. /bb oldlook to go back." or "previous layout on. /bb newlook for the floating one.")
    elseif (cmd == "suite" or cmd == "next") and DRU.suiteSlash(rest, cmd) then
        -- handled (only when another add-on uses BattleBuddyHUD; without it this falls to the help list)
    elseif cmd == "test" then
        testUntil = GetTime() + 8; say("preview on.")
    elseif cmd == "scale" and tonumber(rest) then
        DB.scale = math.max(0.5, math.min(2, tonumber(rest))); layout()
    elseif cmd == "toggle" and rest ~= "" then
        local found = rest == "cooldowns" or rest == "swing"
        for _, a in ipairs(ALERTS) do if a.key == rest then found = a end end
        if not found then say("no alert named %s. /bb list", rest) return end
        DB.off[rest] = not DB.off[rest] or nil; layout()
        say("%s is now %s.", rest, DB.off[rest] and "OFF" or "ON")
    elseif cmd == "list" then
        for _, a in ipairs(ALERTS) do say("  %s (%s) - %s", a.key, a.label, DB.off[a.key] and "OFF" or "on") end
        say("  cooldowns (cooldown row) - %s", DB.off.cooldowns and "OFF" or "on")
        say("  swing (swing timer bar) - %s", DB.off.swing and "OFF" or "on")
    elseif cmd == "sunder" and tonumber(rest) then
        DB.sunderGoal = math.max(0, math.min(5, tonumber(rest))); say("Sunder goal on normal mobs: %d", DB.sunderGoal)
    elseif cmd == "tank" then
        DB.tank = not DB.tank
        say("tank mode %s.", DB.tank and "on" or "off")
    elseif cmd == "mana" and tonumber(rest) then
        DB.lowMana = math.max(5, math.min(90, tonumber(rest))); say("LOW MANA alert below %d%%.", DB.lowMana)
    elseif cmd == "dump" and tonumber(rest) then
        DB.dumpAt = math.max(20, math.min(100, tonumber(rest))); say("Rage dump alert at %d%%.", DB.dumpAt)
    elseif cmd == "hp" and tonumber(rest) then
        DB.lowHp = math.max(5, math.min(90, tonumber(rest))); say("LOW HP alert below %d%%.", DB.lowHp)
    elseif cmd == "voice" then
        DB.voice = not DB.voice; say("danger voice %s.", DB.voice and "ON" or "OFF")
        if DB.voice and not DRU.speak("voice on") then say("this game version has no text-to-speech.") end
    elseif cmd == "sound" then
        DB.sound = not DB.sound; say("danger sound %s.", DB.sound and "ON" or "OFF")
    elseif cmd == "soft" then
        DB.softBuffs = (rest == "on") or (rest ~= "off" and DB.softBuffs == false)
        say("soft buff reminders %s.", DB.softBuffs and "ON (bright once you target an enemy)" or "OFF (always bright)")
    elseif cmd == "attack" then
        DB.attackNag = not DB.attackNag; say("attack reminder %s.", DB.attackNag and "ON" or "OFF")
        if DRU.attack then DRU.attack.update() end
    elseif cmd == "totems" or cmd == "totem" then
        if CLASS ~= "SHAMAN" or not DRU.totems then say("Totem bar: shamans only.")
        elseif rest == "check" then DRU.totems.report()
        else
            DB.totemBar = not DB.totemBar; say("totem bar %s.", DB.totemBar and "ON" or "OFF")
            DRU.totems.update()
        end
    elseif cmd == "trinkets" or cmd == "trinket" then
        if not DRU.trinkets then say("Trinket icons: not loaded.")
        elseif rest == "check" then DRU.trinkets.report()
        else
            DB.trinkets = not DB.trinkets; say("trinket icons %s.", DB.trinkets and "ON" or "OFF")
            DRU.trinkets.update()
        end
    elseif cmd == "reset" then
        DBagsAlertsDB = nil; ReloadUI()
    elseif cmd == "flurry" then
        local fl = DBagsAlertsState.flurry
        if fl and fl.report then fl.choose(); fl.report() else say("Flurry tracker: warriors and shamans only.") end
    elseif cmd == "cdm" and (rest == "hide" or rest == "show") then
        DB.cdmInvisible = (rest == "hide")
        local inv = DBagsAlertsState.cdmInvisible
        if inv and inv.Update then inv.Update() end
        say(DB.cdmInvisible and "Blizzard's Cooldown Manager: invisible (Battle Buddy still reads it)." or "Blizzard's Cooldown Manager: shown.")
    elseif cmd == "cdm" then
        local reader = DBagsAlertsState.cdm
        if reader and reader.Report then
            if not InCombatLockdown() then DRU.cdmSetup() end
            reader.Report(function(t) say("%s", t) end)
            local auras = DBagsAlertsState.auras
            if auras and auras.Report then auras.Report(function(t) say("%s", t) end) end
        end
    elseif cmd == "food" then
        if DBagsAlertsState.foodUpdate then pcall(DBagsAlertsState.foodUpdate) end
        local d = DB.foodDebug
        if d then say("eat button: %s %s", tostring(d.why), tostring(d.extra or ""))
        else say("eat button: not checked yet (try out of combat).") end
    elseif cmd == "why" then
        if DRU.restWhy then DRU.restWhy(say) end
    elseif cmd == "ghost" then
        -- the stance ghost: on, off, or a number = how visible it is (5 to 40 percent)
        local pct = tonumber(rest)
        if pct then
            if pct < 5 then pct = 5 elseif pct > 40 then pct = 40 end
            DB.stanceGhostAlpha = pct / 100; DB.stanceGhost = true
        else
            DB.stanceGhost = (rest == "on") or (rest ~= "off" and DB.stanceGhost == false)
        end
        say("stance ghost %s (%d%% visible).", DB.stanceGhost and "ON" or "OFF", math.floor((DB.stanceGhostAlpha or 0.12) * 100 + 0.5))
        local window = DBagsAlertsState.settingsFrame
        local box = window and window.controls and window.controls.stanceGhost
        if box and box.SetChecked then box:SetChecked(DB.stanceGhost) end
    elseif cmd == "dots" or cmd == "aggro" then
        -- the green / yellow / red aggro dot over enemy nameplates (Settings: Aggro dots)
        DB.range = (rest == "on") or (rest ~= "off" and DB.range ~= true)
        say("aggro dots on nameplates %s.", DB.range and "ON" or "OFF")
        updateRange()
        local window = DBagsAlertsState.settingsFrame
        local box = window and window.controls and window.controls.range
        if box and box.SetChecked then box:SetChecked(DB.range) end
    elseif cmd == "range" then
        local d = DB.rangeDebug
        if d then say("range %s: bar=%s book=%s 10yd=%s", tostring(d.spell), d.bar, d.book, d.close)
        else say("range: target an enemy first.") end
    elseif cmd == "debug" and DBagsAlertsDebug then
        SlashCmdList.DBAGSDEBUG(rest)
    elseif cmd == "debug" or cmd == "diagnostics" then
        -- Run this once out of combat and once IN combat; it shows what Forever lets addons read.
        say("combat=%s  enemies=%s  loose=%s", tostring(InCombatLockdown()), tostring(ctx.enemies), tostring(ctx.loose))
        say("%s UnitPower=%s max=%s", POWER == MANA and "mana" or "rage", desc(UnitPower("player", POWER)), desc(UnitPowerMax("player", POWER)))
        say("health=%s  target health=%s", desc(UnitHealth("player")), desc(UnitHealth("target")))
        local id = spell["Revenge"] or spell["Heroic Strike"]
        if id then
            local c = C_Spell.GetSpellCooldown(id)
            if type(c) == "table" and not sectable(c) then
                say("cooldown isActive=%s isOnGCD=%s duration=%s", desc(c.isActive), desc(c.isOnGCD), desc(c.duration))
            end
            local u = C_Spell.IsSpellUsable(id)
            say("IsSpellUsable=%s", desc(u))
        end
        local t = UnitDetailedThreatSituation("player", "target")
        say("threat isTanking=%s  target casting=%s", desc(t), desc(UnitCastingInfo("target")))
        say("curve helpers: power=%s health=%s bool=%s", tostring(UnitPowerPercent ~= nil),
            tostring(UnitHealthPercent ~= nil), tostring(C_CurveUtil and C_CurveUtil.EvaluateColorValueFromBoolean ~= nil))
        local okS, mh = pcall(UnitAttackSpeed, "player")
        say("swing: PLAYER_SWING event=%s  weapon speed=%s  last swing=%.1fs", tostring(swing.hasEvent),
            okS and desc(mh) or "error", swing.dur)
        local n = 0 for _ in pairs(spell) do n = n + 1 end
        say("%d spells known. Shield Block lasts %ss, Battle Shout %ss.", n, durationOf("Shield Block"), durationOf("Battle Shout"))
    else
        say("commands:")
        say("  /bb unlock | lock  - move it")
        say("  /bb test           - show all alerts for 8s")
        say("  /bb scale 1.2      - size")
        say("  /bb list | toggle <name> - turn alerts on/off")
        say("  /bb sunder 2 | dump 70 | hp 35 - tune thresholds (warrior)")
        say("  /bb tank | mana 20 - paladin: tank or damage setup, low mana %%")
        say("  /bb sound          - sound on danger alerts")
        say("  /bb attack         - ATTACK! reminder when you are not auto-attacking")
        say("  /bb dots on | off  - aggro dots over enemy nameplates (green: on you, red: not on you)")
        if CLASS == "WARRIOR" then say("  /bb ghost on | off | 5-40 - wrong stance fills the screen, very faint (number = how visible)") end
        say("  /bb totems         - shaman totem bar (red FAR = out of range)")
        say("  /bb trinkets       - trinket icons (gold = ready); /bb trinkets check")
        say("  /bb voice          - say danger alerts out loud")
        say("  /bb debug          - what the game lets addons read (try in combat)")
        say("  /bb cdm            - what the game's Cooldown Manager tracks")
        say("  /bb soft on | off - missing buffs dim until you target an enemy")
    if type(DBagsAlertsState.partner) == "table" then say("  /bb suite on | off | test - Suite layout: every piece around the next button") end
    end
end
