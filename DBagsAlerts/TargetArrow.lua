-- Target arrow: a big gold arrow over your target's nameplate, so you always see who you are hitting.
-- It only needs the nameplate frame. It never reads health or other hidden numbers.
local ART = "Interface\\AddOns\\DBagsAlerts\\Media\\TargetArrow.tga"
local BASE, LIFT = 56, 34          -- size in px, and how far above the plate it sits
local LIFT_ROW = 54                -- ...while the row over the nameplate is in use (the aggro dots, 24 to 48)
local state = { plate = nil, hinted = false }
DBagsAlertsState.targetArrow = state

local arrow = CreateFrame("Frame", nil, UIParent)
arrow:SetFrameStrata("HIGH")
arrow:SetSize(BASE, BASE)
arrow:Hide()
state.frame = arrow
local tex = arrow:CreateTexture(nil, "OVERLAY")
tex:SetAllPoints()
tex:SetTexture(ART)

-- a slow up-and-down bob so the eye finds it
local bob = arrow:CreateAnimationGroup()
bob:SetLooping("BOUNCE")
local move = bob:CreateAnimation("Translation")
move:SetOffset(0, 10)
move:SetDuration(0.45)
move:SetSmoothing("IN_OUT")

local function hidden(v) return issecretvalue and issecretvalue(v) end
local function plain(v) if hidden(v) then return nil end return v end
local function db() return DBagsAlertsDB or {} end

local function hide()
    if bob:IsPlaying() then bob:Stop() end
    arrow:Hide()
    state.plate = nil
end

local function targetPlate()
    if not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then return nil end
    local ok, p = pcall(C_NamePlate.GetNamePlateForUnit, "target")
    if not ok or not p or hidden(p) then return nil end
    if p.IsForbidden and p:IsForbidden() then return nil end
    if p.IsVisible and not p:IsVisible() then return nil end
    return p
end

-- Once per session: an enemy target with no nameplate usually means enemy nameplates are off.
local function hint()
    if state.hinted or not GetCVarBool then return end
    if plain(UnitExists("target")) ~= true or plain(UnitCanAttack("player", "target")) ~= true then return end
    local ok, on = pcall(GetCVarBool, "nameplateShowEnemies")
    if ok and on == false then
        state.hinted = true
        print("|cffff7d0aBattle Buddy:|r the target arrow sits on nameplates. Press V to show enemy nameplates.")
    end
end

local function update()
    local d = db()
    if d.targetArrow == false then hide() return end
    local plate = targetPlate()
    if plate and plain(UnitIsDead("target")) == true then plate = nil end
    if not plate then hide(); hint(); return end
    local size = BASE * (tonumber(d.targetArrowSize) or 1)
    arrow:SetSize(size, size)
    -- one thing per row, bottom to top: the game's debuff icons, the aggro dots, then the arrow
    local lift = (d.range ~= false or DBagsAlertsState.plateRow) and LIFT_ROW or LIFT
    if state.plate ~= plate or state.lift ~= lift then
        arrow:ClearAllPoints()
        if not pcall(arrow.SetPoint, arrow, "BOTTOM", plate, "TOP", 0, lift) then hide() return end
        state.plate, state.lift = plate, lift
    end
    arrow:Show()
    if not bob:IsPlaying() then bob:Play() end
end
state.update = update

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "PLAYER_TARGET_CHANGED",
                     "NAME_PLATE_UNIT_ADDED", "NAME_PLATE_UNIT_REMOVED", "UNIT_HEALTH" }) do
    ev:RegisterEvent(e)
end
ev:SetScript("OnEvent", function(_, event, unit)
    if event == "UNIT_HEALTH" and plain(unit) ~= "target" then return end
    update()
end)
-- A nameplate can slide away without an event we get in time (out of view, culled): check 10x a second.
local wait = 0
ev:SetScript("OnUpdate", function(_, elapsed)
    wait = wait + elapsed
    if wait < 0.1 then return end
    wait = 0
    if state.plate or (db().targetArrow ~= false and plain(UnitExists("target")) == true) then update() end
end)
