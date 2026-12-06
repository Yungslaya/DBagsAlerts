-- Trainer reminder: in WoW: Forever your class trainer has new spell ranks every two levels.
-- When you reach an even level this says once to visit the trainer. No repeats on login or in
-- town (user 2026-12-02: the same line four times in chat was spam). Display only.
-- Turn it off in chat with /bbtrain.
-- The level waiting for training is kept PER CHARACTER (seen in game: a level 50 warrior's reminder
-- showed up on a level 15 shaman when it was one shared value).
local S = { due = nil }
DBagsAlertsState.trainReminder = S
local hidden = issecretvalue or function() return false end
local TAG = "|cffff7d0aBattle|r |cffc79c6eBuddy|r: "

local function db()
    DBagsAlertsDB = DBagsAlertsDB or {}
    return DBagsAlertsDB
end

local function on() return db().trainNag ~= false end

-- "Name-Realm" of the character playing now, or nil when the game will not say.
local function me()
    if type(UnitName) ~= "function" then return nil end
    local ok, name = pcall(UnitName, "player")
    if not ok or type(name) ~= "string" or hidden(name) or name == "" then return nil end
    local realm = ""
    if type(GetRealmName) == "function" then
        local ok2, r = pcall(GetRealmName)
        if ok2 and type(r) == "string" and not hidden(r) then realm = r end
    end
    return name .. "-" .. realm
end

local function myLevel()
    if type(UnitLevel) ~= "function" then return nil end
    local ok, l = pcall(UnitLevel, "player")
    if ok and type(l) == "number" and not hidden(l) then return l end
end

-- The level this character still has to train for, or nil.
function S.due()
    local key, list = me(), db().trainDueBy
    local level = key and type(list) == "table" and list[key] or nil
    local now = myLevel()
    if level and now and level > now then return nil end     -- never a level above your own
    return level
end

local function setDue(level)
    local key = me()
    if not key then return end
    local d = db()
    if type(d.trainDueBy) ~= "table" then d.trainDueBy = {} end
    d.trainDueBy[key] = level
end

-- Say it on screen and in chat.
function S.remind()
    local level = S.due()
    if not (on() and level) then return false end
    local text = "Level " .. level .. ": new spell ranks. Visit your class trainer."
    if UIErrorsFrame and UIErrorsFrame.AddMessage then UIErrorsFrame:AddMessage(text, 1, 0.82, 0) end
    if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then DEFAULT_CHAT_FRAME:AddMessage(TAG .. text) end
    return true
end

local f = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LEVEL_UP", "TRAINER_SHOW" }) do
    pcall(f.RegisterEvent, f, e)
end
f:SetScript("OnEvent", function(_, event, level)
    if S.rankEvent and S.rankEvent(event) then return end     -- the old rank warning (below)
    -- the old shared value (one for every character) is dropped
    if db().trainDue ~= nil then db().trainDue = nil end
    if event == "PLAYER_LEVEL_UP" then
        if type(level) == "number" and not hidden(level) and level % 2 == 0 and level <= 60 then
            setDue(level)
            S.remind()
        end
    elseif event == "TRAINER_SHOW" then
        setDue(nil)
    end
end)

SLASH_DBAGSTRAIN1 = "/bbtrain"
SlashCmdList.DBAGSTRAIN = function()
    db().trainNag = not on()
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage(TAG .. "trainer reminder " .. (on() and "ON." or "OFF."))
    end
end

-- Old rank warning: after you learn a new rank (at the trainer), a spell on your action bars that is
-- still a LOWER rank of a spell you now know higher is named once, in chat and on screen.
-- Said once per spell per rank (kept per character), never in a fight. Display only: it never
-- changes your bars. Turn it off with /bbrank.
do
    local R = {}
    DBagsAlertsState.oldRanks = R
    local T = function(text)
        local O = DBagsAlertsLocale
        return (O and O.T) and O.T(text) or text
    end
    local function rankOn() return db().oldRankNag ~= false end

    local function plainText(v)
        if type(v) == "string" and not hidden(v) and v ~= "" then return v end
    end
    -- "Rank 3" -> 3, "Rang 3" -> 3; nothing or no number -> 0
    local function rankNum(sub)
        return sub and tonumber(sub:match("%d+")) or 0
    end
    local function subOf(id)
        if not (C_Spell and C_Spell.GetSpellSubtext) then return nil end
        local ok, sub = pcall(C_Spell.GetSpellSubtext, id)
        return ok and plainText(sub) or nil
    end

    -- This character's key: GUID when the game says it, else "Name-Realm".
    local function charKey()
        if type(UnitGUID) == "function" then
            local ok, g = pcall(UnitGUID, "player")
            if ok and plainText(g) then return g end
        end
        return me()
    end

    -- name -> { rank = n, sub = "Rank 4" } for the highest rank in your spellbook.
    local function bestRanks()
        local best = {}
        local B = C_SpellBook
        if not (B and B.GetNumSpellBookSkillLines and B.GetSpellBookSkillLineInfo and B.GetSpellBookItemInfo) then return best end
        local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or 0
        local SPELL = Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.Spell
        local okN, lines = pcall(B.GetNumSpellBookSkillLines)
        if not okN or type(lines) ~= "number" or hidden(lines) then return best end
        for line = 1, lines do
            local okL, info = pcall(B.GetSpellBookSkillLineInfo, line)
            if okL and type(info) == "table" and type(info.itemIndexOffset) == "number" and type(info.numSpellBookItems) == "number" then
                for i = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
                    local okI, item = pcall(B.GetSpellBookItemInfo, i, bank)
                    local name = okI and type(item) == "table" and plainText(item.name)
                    local id = name and item.spellID
                    if id and type(id) == "number" and not hidden(id) and not item.isPassive
                        and (SPELL == nil or item.itemType == SPELL) then
                        local sub = subOf(id)
                        local r = rankNum(sub)
                        if r > 0 and (not best[name] or r > best[name].rank) then best[name] = { rank = r, sub = sub } end
                    end
                end
            end
        end
        return best
    end

    -- Every spell on your bars that has a higher rank in your spellbook: { name, oldSub, best }.
    function R.find()
        local out, seen = {}, {}
        if type(GetActionInfo) ~= "function" then return out end
        local best = bestRanks()
        if not next(best) then return out end
        for slot = 1, 180 do
            local ok, kind, id = pcall(GetActionInfo, slot)
            if ok and kind == "spell" and type(id) == "number" and not hidden(id) then
                local okName, name = pcall(C_Spell.GetSpellName, id)
                name = okName and plainText(name) or nil
                local sub = name and subOf(id)
                local r = rankNum(sub)
                local b = name and best[name]
                if b and r > 0 and r < b.rank and not seen[name] then
                    seen[name] = true
                    out[#out + 1] = { name = name, oldSub = sub, best = b }
                end
            end
        end
        return out
    end

    -- Look at the bars and name each old rank once. Returns how many were said.
    function R.check()
        R.pending = false
        if not rankOn() then return 0 end
        if type(InCombatLockdown) == "function" and InCombatLockdown() then R.pending = true; return 0 end
        local key = charKey()
        if not key then return 0 end
        local d = db()
        if type(d.oldRankSaid) ~= "table" then d.oldRankSaid = {} end
        if type(d.oldRankSaid[key]) ~= "table" then d.oldRankSaid[key] = {} end
        local said = d.oldRankSaid[key]
        local new = {}
        for _, hit in ipairs(R.find()) do
            if (said[hit.name] or 0) < hit.best.rank then
                said[hit.name] = hit.best.rank
                new[#new + 1] = hit
            end
        end
        for _, hit in ipairs(new) do
            local text = T("Old rank on your bars: " .. hit.name .. " (" .. hit.oldSub .. "). Drag in "
                .. hit.best.sub .. " from your spellbook.")
            if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then DEFAULT_CHAT_FRAME:AddMessage(TAG .. text) end
            if #new == 1 and UIErrorsFrame and UIErrorsFrame.AddMessage then UIErrorsFrame:AddMessage(text, 1, 0.82, 0) end
        end
        if #new > 1 and UIErrorsFrame and UIErrorsFrame.AddMessage then
            UIErrorsFrame:AddMessage(T("Old ranks on your bars: " .. #new .. " spells. See chat."), 1, 0.82, 0)
        end
        return #new
    end

    -- Spell events come in bursts: look once, a second after the last one.
    local function soon()
        if R.waiting then return end
        if C_Timer and C_Timer.After then
            R.waiting = true
            C_Timer.After(1, function() R.waiting = false; pcall(R.check) end)
        else
            pcall(R.check)
        end
    end

    -- same event frame as the trainer reminder (one frame, no extra on screen)
    local MINE = { LEARNED_SPELL_IN_SKILL_LINE = true, LEARNED_SPELL_IN_TAB = true, SPELLS_CHANGED = true,
                   TRAINER_CLOSED = true, PLAYER_REGEN_ENABLED = true }
    for e in pairs(MINE) do pcall(f.RegisterEvent, f, e) end
    function S.rankEvent(event)
        if not MINE[event] then return false end
        if event ~= "PLAYER_REGEN_ENABLED" or R.pending then soon() end
        return true
    end

    SLASH_DBAGSRANK1 = "/bbrank"
    SlashCmdList.DBAGSRANK = function()
        db().oldRankNag = not rankOn()
        if DEFAULT_CHAT_FRAME then
            DEFAULT_CHAT_FRAME:AddMessage(TAG .. (rankOn() and T("Old rank warning ON.") or T("Old rank warning OFF.")))
        end
        if rankOn() then soon() end
    end
end
