-- Trainer reminder: in WoW: Forever your class trainer has new spell ranks every two levels.
-- When you reach an even level this reminds you to visit the trainer, again each time you
-- walk into a town or inn, until you open any trainer window. Display only.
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
for _, e in ipairs({ "PLAYER_LEVEL_UP", "TRAINER_SHOW", "PLAYER_UPDATE_RESTING", "PLAYER_ENTERING_WORLD" }) do
    pcall(f.RegisterEvent, f, e)
end
f:SetScript("OnEvent", function(_, event, level)
    -- the old shared value (one for every character) is dropped
    if db().trainDue ~= nil then db().trainDue = nil end
    if event == "PLAYER_LEVEL_UP" then
        if type(level) == "number" and not hidden(level) and level % 2 == 0 and level <= 60 then
            setDue(level)
            S.remind()
        end
    elseif event == "TRAINER_SHOW" then
        setDue(nil)
    elseif S.due() then
        -- walked into a town or inn, or just logged in: one reminder
        local resting = IsResting and IsResting()
        if event == "PLAYER_ENTERING_WORLD" or (not hidden(resting) and resting == true) then S.remind() end
    end
end)

SLASH_DBAGSTRAIN1 = "/bbtrain"
SlashCmdList.DBAGSTRAIN = function()
    db().trainNag = not on()
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage(TAG .. "trainer reminder " .. (on() and "ON." or "OFF."))
    end
end
