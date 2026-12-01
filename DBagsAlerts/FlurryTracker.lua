-- Flurry tracker (Warrior / Shaman talent): a small icon left of the next-spell cue with the charges left.
-- It shows only what the game itself shows. In a fight the game hides buffs from add-ons, but its Cooldown
-- Manager still shows the buffs you put in it, and CooldownManagerReader.lua reads those. So Flurry has to be in
-- the Cooldown Manager (Tracked Buffs or Tracked Bars). Out of a fight the buff itself can be read too.
-- No guessing anywhere: unknown = no number, or no icon.
local _, class = UnitClass("player")
if class ~= "WARRIOR" and class ~= "SHAMAN" then return end
local cdm = DBagsAlertsState.cdm

-- buff ids (highest rank first), then the talent ids: the Cooldown Manager entry may name either.
-- The reader also matches by the spell's name, in case this game uses other ids.
local BUFFS = { 12970, 12969, 12968, 12967, 12966, 16280, 16279, 16278, 16277, 16257 }
local TALENT = { 12974, 12973, 12972, 12971, 12319, 16284, 16283, 16282, 16281, 16256 }
local IDS = {}
for _, id in ipairs(BUFFS) do IDS[#IDS + 1] = id end
for _, id in ipairs(TALENT) do IDS[#IDS + 1] = id end
local SIZE = 44
local MAX = 5              -- Flurry has 3 charges; a little room in case this game gives more
local TIP_WAIT = 5         -- seconds a "not there" answer must last before we say so (the game fills it in after login)

local st = { up = nil, stacks = nil, told = false }
DBagsAlertsState.flurry = st

local function hidden(v) return issecretvalue and issecretvalue(v) end
local function plain(v) if hidden(v) then return nil end return v end
local function db() return DBagsAlertsDB or {} end
local function say(t) print("|cffff7d0aBattle Buddy:|r " .. t) end

local function knows()
    if not IsPlayerSpell then return false end
    for _, id in ipairs(TALENT) do
        local ok, yes = pcall(IsPlayerSpell, id)
        if ok and plain(yes) == true then return true end
    end
    return false
end

-- The buff's name in the player's language, for the name match.
local NAMES = { "Flurry" }
do
    local ok, name = pcall(C_Spell.GetSpellName, BUFFS[1])
    name = ok and plain(name)
    if type(name) == "string" and name ~= "" and name ~= "Flurry" then NAMES[2] = name end
end

-- Second source: the real buff, only while the game lets add-ons read buffs (out of a fight).
-- Returns true and the charges when Flurry is seen; nothing when it is not seen or not readable.
local function direct()
    if not (C_UnitAuras and C_Secrets and C_Secrets.ShouldAurasBeSecret) then return end
    local okS, locked = pcall(C_Secrets.ShouldAurasBeSecret)
    if not okS or hidden(locked) or locked then return end
    local aura
    if C_UnitAuras.GetPlayerAuraBySpellID then
        for _, id in ipairs(BUFFS) do
            local ok, a = pcall(C_UnitAuras.GetPlayerAuraBySpellID, id)
            if ok and not hidden(a) and type(a) == "table" then aura = a break end
        end
    end
    if not aura and C_UnitAuras.GetAuraDataBySpellName then
        for _, name in ipairs(NAMES) do
            local ok, a = pcall(C_UnitAuras.GetAuraDataBySpellName, "player", name, "HELPFUL")
            if ok and not hidden(a) and type(a) == "table" then aura = a break end
        end
    end
    if not aura then return end
    local n = aura.applications
    if hidden(n) or type(n) ~= "number" then return true, nil end
    return true, math.max(1, n)
end

-- ---------------------------------------------------------------- the icon
local f = CreateFrame("Frame", nil, UIParent)
f:SetSize(SIZE, SIZE)
f:SetFrameStrata("MEDIUM")
f:Hide()
st.frame = f
local edge = f:CreateTexture(nil, "BACKGROUND")
edge:SetAllPoints(); edge:SetColorTexture(1, 0.82, 0.2, 1)          -- gold edge while it is up
local icon = f:CreateTexture(nil, "ARTWORK")
icon:SetPoint("TOPLEFT", 2, -2); icon:SetPoint("BOTTOMRIGHT", -2, 2)
icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
local okT, tex = pcall(C_Spell.GetSpellTexture, 12970)
icon:SetTexture(okT and plain(tex) or 132152)
local FONT = (DragbagEmporiumTheme and DragbagEmporiumTheme.bold) or "Fonts\\FRIZQT__.TTF"
local count = f:CreateFontString(nil, "OVERLAY")
count:SetFont(FONT, 22, "THICKOUTLINE")
count:SetPoint("CENTER", 0, 0)
st.count = count
local word = f:CreateFontString(nil, "OVERLAY")
word:SetFont(FONT, 11, "OUTLINE")
word:SetPoint("TOP", f, "BOTTOM", 0, -2)
word:SetText("FLURRY")
word:SetTextColor(1, 0.82, 0.2)

local placedOn
local function place()
    local hud = BattleBuddyHUD
    local own = hud and hud.GetSpot and hud.GetSpot("flurry")      -- the Suite layout has a spot just for this
    local spot = own or (hud and hud.GetSpot and hud.GetSpot("next"))
    local anchor = spot or DBagsAlertsState.main
    if not anchor or anchor == placedOn then return end
    placedOn = anchor
    f:SetParent(anchor:GetParent() or UIParent)
    f:SetFrameStrata("MEDIUM")
    f:ClearAllPoints()
    if own then f:SetPoint("CENTER", own, "CENTER", 0, 0)
    elseif spot then f:SetPoint("RIGHT", spot, "LEFT", -8, 0)
    else f:SetPoint("TOPRIGHT", anchor, "TOPLEFT", -8, -8) end
end

local function draw()
    if db().flurry == false or not knows() then f:Hide() return end
    -- what the Cooldown Manager shows; the real buff wins when the game lets us read it and it is there
    local up, n = st.up, st.stacks
    local seen, real = direct()
    if seen then up, n = true, real end
    st.shownUp, st.shownStacks = up, up == true and n or nil
    local combat = InCombatLockdown() or plain(UnitAffectingCombat("player")) == true
    if up == true then
        place()
        icon:SetDesaturated(false); f:SetAlpha(1); edge:Show()
        count:SetText(n and tostring(n) or "")                        -- charges not known: no number
        if n == 1 then count:SetTextColor(1, 0.6, 0.2) else count:SetTextColor(1, 1, 1) end   -- last one: orange
        f:Show()
    elseif up == false and combat then
        place()
        icon:SetDesaturated(true); f:SetAlpha(0.45); edge:Hide()      -- in a fight, no Flurry: dim
        count:SetText("")
        f:Show()
    else
        f:Hide()                                                      -- not in a fight, or the game shows nothing
    end
end
st.update = draw

-- ---------------------------------------------------------------- the watches
local wUp, wStacks
local ev = CreateFrame("Frame")
local TIP = {
    ["not-tracked"] = "To see Flurry charges in a fight, open the game's Cooldown Manager settings and put Flurry in Tracked Buffs.",
    ["no-entry"] = "The game's Cooldown Manager has no Flurry, so charges only show out of a fight.",
    ["off"] = "To see Flurry charges in a fight, turn on the Cooldown Manager in the game's Options and put Flurry in Tracked Buffs.",
    ["no-api"] = "This game version has no Cooldown Manager, so charges only show out of a fight.",
    ["error"] = "Flurry: reading the Cooldown Manager stopped after an error. /reload to try again.",
}

-- One plain tip, once, and only when the answer has stayed the same for a few seconds.
local tipWhy, tipAt
local function tipCheck()
    local why = wUp and wUp.state == "unavailable" and wUp.reason or nil
    if st.told or not TIP[why] then
        tipWhy, tipAt = nil, nil
        ev:SetScript("OnUpdate", nil)
        return
    end
    if why ~= tipWhy then
        tipWhy, tipAt = why, GetTime() + TIP_WAIT
        ev:SetScript("OnUpdate", tipCheck)
    elseif GetTime() >= tipAt then
        st.told = true
        ev:SetScript("OnUpdate", nil)
        say(TIP[why])
    end
end

local function onUp(value, w)
    st.up, st.why = value, w.state == "unavailable" and w.reason or nil
    tipCheck()
    draw()
end
local function onStacks(value)
    st.stacks = (value and value >= 1) and value or nil
    draw()
end

local function release()
    if wUp then wUp:Release() end
    if wStacks then wStacks:Release() end
    wUp, wStacks, st.up, st.stacks, st.why = nil, nil, nil, nil, nil
    tipCheck()
end

-- Start (or stop) watching the Cooldown Manager entry that shows Flurry. The reader finds it and follows it.
local function choose()
    if not cdm then st.why = "no-reader" draw() return end
    if db().flurry == false or not knows() then release(); draw() return end
    if not wUp then
        wUp = cdm.Watch(IDS, "up", onUp, { names = NAMES })
        wStacks = cdm.Watch(IDS, "stacks", onStacks, { names = NAMES, max = MAX })
    else
        cdm.Refresh()
    end
    st.why = wUp.state == "unavailable" and wUp.reason or nil
    tipCheck()
    draw()
end
st.choose = choose
st.release = release
st.watching = function() return wUp ~= nil end

-- /bb flurry: what the tracker sees
function st.report()
    if not cdm then say("Flurry: the Cooldown Manager reader did not load.") return end
    if not knows() then say("Flurry: you do not have the Flurry talent.") return end
    if db().flurry == false then say("Flurry: the tracker is turned off (/bb, Frames).") return end
    local yesNo = function(v) if v == nil then return "not known" end return v and "yes" or "no" end
    if wUp and wUp.state == "ready" then
        say(string.format("Flurry: found in the Cooldown Manager (%s, entry %s). Up: %s. Charges: %s.",
            tostring(wUp.viewerName), tostring(wUp.cooldownID), yesNo(st.up),
            st.up == true and tostring(st.stacks or "not known") or "-"))
        if wStacks and wStacks.state ~= "ready" then
            say("Flurry: this spot shows no charges. Put Flurry in Tracked Buffs to see them.")
        end
    elseif wUp and wUp.state == "pending" then
        say("Flurry: the Cooldown Manager is not read yet. Try again in a moment, or after the fight.")
    else
        say("Flurry: not found in the Cooldown Manager. " .. (TIP[st.why] or ""))
        for _, e in ipairs(cdm.Find(IDS, { names = NAMES })) do
            say(string.format("  The game can track it: entry %d, spell %s.", e.cooldownID, tostring(e.spells[1])))
        end
    end
    local seen, n = direct()
    if seen then say("Flurry: the buff is on you now. Charges: " .. tostring(n or "not known") .. ".") end
end

for _, e in ipairs({ "PLAYER_LOGIN", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "SPELLS_CHANGED" }) do
    pcall(ev.RegisterEvent, ev, e)
end
if ev.RegisterUnitEvent then pcall(ev.RegisterUnitEvent, ev, "UNIT_AURA", "player") end
ev:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_REGEN_DISABLED" or event == "UNIT_AURA" then draw() return end
    choose()
end)
