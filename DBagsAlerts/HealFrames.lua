-- Healing icons on the party and raid frames. Display only: it never casts, targets or clicks.
-- Each frame follows a fixed chart (health step -> spell) for that one friend. The step comes from the
-- game's own health curve, so a hidden number is drawn and never read, compared or ranked.
-- Everything comes from your own game: friends do not need this add-on. Off in battlegrounds and arenas.
local secret = issecretvalue or function() return false end
local function plain(v, default) if secret(v) then return default end return v end
local state = { boxes = {}, status = "Off" }
DBagsAlertsState.healFrames = state
local kit = DBagsAlertsState.dru.healKit
local spell = kit.spell
local _, CLASS = UnitClass("player")

-- Your own heals over time, by friend and spell: when you cast them. The game hides buffs in a fight.
local cast, sent = {}, {}
local function who(unit)
    local name = plain((UnitName(unit)))        -- the name only: the game also returns the realm
    return type(name) == "string" and name or nil
end
local function hot(unit, name)          -- true = your heal over time is on this friend
    local mine = who(unit)
    local at = mine and cast[mine] and cast[mine][name]
    local age = at and GetTime() - at
    if age and age < 1 then return true end                     -- it is still landing
    local seen = kit.aura(unit, name, "HELPFUL|PLAYER")         -- readable outside fights
    if seen == false and at then cast[mine][name] = nil end     -- gone early (dispelled): forget the timer
    if seen ~= nil then return seen end
    return age ~= nil and age < kit.durationOf(name)
end
local function missing(name) return function(unit) return not hot(unit, name) end end

-- The charts, most urgent first (Icy Veins and Wowhead healer guides, checked Dec 24 2026).
--   at = the health step: "dying" (20%), "danger", "hurt" or "light" (the three sliders)
local function druidHot(unit) return hot(unit, "Rejuvenation") or hot(unit, "Regrowth") end
local CHART = {
    DRUID = {
        { at = "danger", "Swiftmend", when = druidHot },                    -- needs a heal over time on them
        { at = "dying", "Nature's Swiftness" },                             -- then an instant Healing Touch
        { at = "hurt", "Regrowth", when = missing("Regrowth") },
        { at = "hurt", "Rejuvenation", when = missing("Rejuvenation") },
        { at = "hurt", "Regrowth", "Healing Touch" },
        { at = "light", "Rejuvenation", when = missing("Rejuvenation") },
    },
    SHAMAN = {
        { at = "dying", "Nature's Swiftness" },                             -- then an instant Healing Wave
        { at = "light", "Riptide" },
        { at = "hurt", "Healing Wave" },
    },
    PALADIN = {
        { at = "dying", "Lay on Hands" },                                   -- costs all your mana
        { at = "danger", "Holy Shock" },
        { at = "hurt", "Holy Light", when = function() return kit.proc("Infusion of Light", "Holy Light") end },
        { at = "light", "Flash of Light", "Holy Light" },
    },
    PRIEST = {
        { at = "danger", "Power Word: Shield", when = function(unit)        -- Discipline; Weakened Soul: 15 seconds
            local mine = who(unit)
            local at = mine and cast[mine] and cast[mine]["Power Word: Shield"]
            return spell["Penance"] ~= nil and not (at and GetTime() - at < 15) end },
        { at = "hurt", "Penance" },
        { at = "danger", "Flash Heal", "Lesser Heal" },
        { at = "hurt", "Prayer of Mending" },
        { at = "hurt", "Greater Heal", "Heal", "Lesser Heal" },
        { at = "light", "Renew", when = missing("Renew") },
    },
}
local chart = CHART[CLASS]
state.chart = chart
if not chart then return end                 -- not a healing class: nothing below is needed

local TRACK = { ["Rejuvenation"] = true, ["Regrowth"] = true, ["Renew"] = true, ["Power Word: Shield"] = true }
local HEALER = { DRUID = { "Swiftmend", "Wild Growth" }, SHAMAN = { "Riptide" }, PALADIN = { "Holy Shock" },
    PRIEST = { "Penance", "Prayer of Mending" } }

local START = { enabled = true, left = false, size = 24, danger = 35, hurt = 70, light = 90 }
local function config()
    DBagsAlertsDB = DBagsAlertsDB or {}
    local c = DBagsAlertsDB.healFrames
    if type(c) ~= "table" then c = {}; DBagsAlertsDB.healFrames = c end
    for key, value in pairs(START) do if type(c[key]) ~= type(value) then c[key] = value end end
    return c
end
state.config = config
-- Healer by group role, or by a spell only a healing build has. Never as a tank or a Shadow Priest.
local function healing()
    local role = UnitGroupRolesAssigned and plain(UnitGroupRolesAssigned("player"))
    if role == "TANK" then return false end
    if CLASS == "PRIEST" then
        local mode = DBagsAlertsDB.priestMode
        if mode == "Holy" or mode == "Discipline" then return true end
        if mode == "Shadow" or spell["Shadowform"] then return false end
    end
    if role == "HEALER" then return true end
    for _, name in ipairs(HEALER[CLASS]) do if spell[name] then return true end end
    return false
end
local function allowed()
    if not config().enabled or not IsInGroup() then return false end
    local _, kind = IsInInstance()
    kind = plain(kind, "none")
    return kind ~= "pvp" and kind ~= "arena" and healing()
end

-- 1 from just above zero up to the step, else 0. Zero stays 0: no icon on the dead.
local curves = {}
local function curve(pct)
    if curves[pct] == nil then
        local ok, c = pcall(function()
            local cv = C_CurveUtil.CreateCurve()
            cv:SetType(Enum.LuaCurveType.Step)
            cv:AddPoint(0, 0); cv:AddPoint(0.001, 1); cv:AddPoint(pct / 100, 0)
            return cv
        end)
        curves[pct] = ok and c or false
    end
    return curves[pct]
end
local function needHealth(st, unit, pct)
    if not st.ok then return end
    local h, m = UnitHealth(unit), UnitHealthMax(unit)
    if not secret(h) and not secret(m) then
        st.ok = type(h) == "number" and type(m) == "number" and m > 0 and h > 0 and h / m < pct / 100
        return
    end
    local cv = UnitHealthPercent and curve(pct)
    if not cv then st.ok = false return end
    local ok, a = pcall(UnitHealthPercent, unit, false, cv)
    if ok and (secret(a) or type(a) == "number") then kit.needAlpha(st, a) else st.ok = false end
end
local function needRange(st, id, unit)
    if not st.ok or unit == "player" or plain(UnitIsUnit(unit, "player")) == true then return end
    local ok, near = pcall(C_Spell.IsSpellInRange, id, unit)
    if ok and (secret(near) or near ~= nil) then kit.need(st, near) return end
    if UnitInRange then kit.need(st, (UnitInRange(unit))) end
end

-- One box per frame, never clickable, so your mouseover and clicks reach the frame under it.
local icons = {}
local function texture(name)
    if icons[name] then return icons[name] end
    local tex = spell[name] and C_Spell.GetSpellTexture(spell[name])
    if not secret(tex) and tex ~= nil then icons[name] = tex end
    return tex
end
local boxes = 0
local function newBox(frame)
    local box = CreateFrame("Frame", nil, UIParent)
    box:EnableMouse(false); box:Hide()
    box.layers = {}
    boxes = boxes + 1; box.id = boxes
    state.boxes[frame] = box
    return box
end
local function levels(box, i)               -- the most urgent one is on top
    for g, gate in ipairs(box.layers[i].gates) do gate:SetFrameLevel(box.level + 20 + (#chart - i) * 5 + g) end
end
local function newLayer(box, i)             -- made the first time a spell needs it
    local layer = { gates = {}, st = {} }
    local parent = box
    for g = 1, 4 do                         -- one see-through step per condition: all four must be lit
        local gate = CreateFrame("Frame", nil, parent)
        gate:SetAllPoints(box); gate:EnableMouse(false)
        layer.gates[g] = gate; parent = gate
    end
    layer.edge = parent:CreateTexture(nil, "BACKGROUND")
    layer.edge:SetPoint("TOPLEFT", box, "TOPLEFT", -2, 2); layer.edge:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", 2, -2)
    layer.icon = parent:CreateTexture(nil, "ARTWORK")
    layer.icon:SetAllPoints(box); layer.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    box.layers[i] = layer
    levels(box, i)
    return layer
end
local EDGE = { dying = { 1, 0.1, 0.1 }, danger = { 1, 0.1, 0.1 }, hurt = { 1, 0.82, 0.25 }, light = { 0.3, 0.9, 0.35 } }
local function place(box, frame)
    local size, left = config().size, config().left
    local strata, level = plain(frame:GetFrameStrata(), "MEDIUM"), plain(frame:GetFrameLevel(), 1)
    if box.size == size and box.left == left and box.strata == strata and box.level == level then return end
    box.size, box.left, box.strata, box.level = size, left, strata, level
    box:SetSize(size, size); box:ClearAllPoints()
    if left then box:SetPoint("LEFT", frame, "LEFT", 4, 0) else box:SetPoint("RIGHT", frame, "RIGHT", -4, 0) end
    box:SetFrameStrata(strata)
    for i in pairs(box.layers) do levels(box, i) end
end

-- the frames the game can show: raid-style party, raid, raid by group, the old party frames, you
local NAMES = {}
for i = 1, 5 do NAMES[#NAMES + 1] = "CompactPartyFrameMember" .. i end
for i = 1, 40 do NAMES[#NAMES + 1] = "CompactRaidFrame" .. i end
for g = 1, 8 do for i = 1, 5 do NAMES[#NAMES + 1] = "CompactRaidGroup" .. g .. "Member" .. i end end
for i = 1, 4 do NAMES[#NAMES + 1] = "PartyMemberFrame" .. i end
local MEMBER, PARTY = {}, {}
for i = 1, 4 do MEMBER[i], PARTY[i] = "MemberFrame" .. i, "party" .. i end
local function friendOf(frame, fallback)
    local unit = plain(frame.unit)
    if type(unit) ~= "string" and frame.GetAttribute then unit = plain(frame:GetAttribute("unit")) end
    if type(unit) ~= "string" then unit = fallback end
    if type(unit) == "string" and (unit == "player" or unit:match("^party%d$") or unit:match("^raid%d+$")) then return unit end
end
local function shown(frame) return plain(frame:IsVisible()) == true end
local found, seenPlayer = {}, false
local function collect()
    for frame in pairs(found) do found[frame] = nil end
    seenPlayer = false
    local function add(frame, fallback)
        if type(frame) ~= "table" or not frame.IsVisible or not shown(frame) then return end
        local unit = friendOf(frame, fallback)
        if not unit then return end
        found[frame] = unit
        if plain(UnitIsUnit(unit, "player")) == true then seenPlayer = true end
    end
    for _, name in ipairs(NAMES) do add(_G[name]) end
    local party = _G.PartyFrame
    for i = 1, 4 do if type(party) == "table" then add(party[MEMBER[i]], PARTY[i]) end end
    if not seenPlayer then add(_G.PlayerFrame, "player") end
end

local function step(at)
    local c = config()
    if at == "dying" then return math.min(20, c.danger) end
    return c[at]
end
local function pick(entry)
    for _, name in ipairs(entry) do if spell[name] then return name end end
end
local function paint(layer, entry, name)
    if layer.name ~= name then
        layer.name = name
        layer.icon:SetTexture(texture(name))
        local c = EDGE[entry.at]
        layer.edge:SetColorTexture(c[1], c[2], c[3], 1)
    end
end
local function off(layer) if layer.on ~= false then layer.on = false; layer.gates[1]:SetAlpha(0) end end
local sampleUntil = 0
local function draw(box, unit)
    local sample = GetTime() < sampleUntil
    local alive = plain(UnitIsDeadOrGhost(unit), false) ~= true and plain(UnitIsConnected(unit), true) ~= false
    if not alive then local mine = who(unit); if mine then cast[mine] = nil end end
    local known = 0
    for _, entry in ipairs(chart) do if pick(entry) then known = known + 1 end end
    local turn = known > 0 and (box.id - 1) % known + 1 or 0
    local nth = 0
    for i, entry in ipairs(chart) do
        local name = pick(entry)
        local layer = box.layers[i] or (name and newLayer(box, i))
        local st = layer and layer.st or {}
        if name then nth = nth + 1 end
        st.ok, st.n = name ~= nil and (sample or alive), 0
        st[1], st[2], st[3], st[4] = nil, nil, nil, nil
        if sample then st.ok = st.ok and nth == turn
        elseif st.ok then
            if entry.when and not entry.when(unit) then st.ok = false end
            needHealth(st, unit, step(entry.at))
            if st.ok then kit.need(st, kit.ready(name)) end
            if st.ok then kit.need(st, kit.usable(name)) end
            needRange(st, spell[name], unit)
        end
        if st.ok then
            paint(layer, entry, name)
            layer.on = true
            for g = 1, 4 do
                if g > st.n then layer.gates[g]:SetAlpha(1)
                elseif not pcall(layer.gates[g].SetAlpha, layer.gates[g], st[g]) then layer.gates[g]:SetAlpha(0) end
            end
        elseif layer then off(layer) end
    end
end
local count = 0
local function hideAll() for _, box in pairs(state.boxes) do box:Hide() end end
local function update()
    if not (allowed() or (GetTime() < sampleUntil and IsInGroup())) then hideAll(); state.status = "Off"; return end
    collect()
    local n = 0
    for frame, unit in pairs(found) do
        n = n + 1
        local box = state.boxes[frame] or newBox(frame)
        place(box, frame); draw(box, unit); box:Show()
    end
    for frame, box in pairs(state.boxes) do if not found[frame] then box:Hide() end end
    count = n
    state.status = n .. " frames"
end
function state.update()
    local ok, err = pcall(update)
    if ok then return end
    hideAll(); state.status = tostring(err)
    if state.lastError ~= state.status then
        state.lastError = state.status
        if geterrorhandler then geterrorhandler()("Battle Buddy healing icons: " .. state.status) end
    end
end
-- Settings: one icon on every frame for 10 seconds
function state.sample()
    if not IsInGroup() then return false end
    sampleUntil = GetTime() + 10
    state.update()
    return true
end

local driver, elapsed = CreateFrame("Frame"), 0
pcall(driver.RegisterUnitEvent, driver, "UNIT_SPELLCAST_SENT", "player")
pcall(driver.RegisterUnitEvent, driver, "UNIT_SPELLCAST_SUCCEEDED", "player")
driver:RegisterEvent("GROUP_ROSTER_UPDATE"); driver:RegisterEvent("PLAYER_ENTERING_WORLD")
local function nameOf(id)
    if id == nil or secret(id) then return end
    local ok, name = pcall(C_Spell.GetSpellName, id)
    if ok and not secret(name) and type(name) == "string" then return name end
end
driver:SetScript("OnEvent", function(_, event, a1, a2, a3, a4)
    if event == "UNIT_SPELLCAST_SENT" then          -- unit, friend's name, cast id, spell
        local name = nameOf(a4)
        if not name or not TRACK[name] then return end
        for key, one in pairs(sent) do if GetTime() - one.at > 10 then sent[key] = nil end end
        -- by cast id: a second heal can be sent before the first one lands
        if not secret(a2) and type(a2) == "string" and a2 ~= "" then
            sent[plain(a3) or name] = { spell = name, who = a2:match("^[^%-]+"), at = GetTime() }
        end
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local name = nameOf(a3)
        local key = plain(a2) or name
        local one = name and key and sent[key]
        if one and one.spell == name and GetTime() - one.at < 5 then
            cast[one.who] = cast[one.who] or {}
            cast[one.who][name] = GetTime()
            sent[key] = nil
        end
    else elapsed = 1 end
end)
driver:SetScript("OnUpdate", function(_, dt)
    elapsed = elapsed + dt
    if elapsed < (count > 10 and 0.3 or 0.2) then return end     -- a little slower in a raid
    elapsed = 0
    state.update()
end)
