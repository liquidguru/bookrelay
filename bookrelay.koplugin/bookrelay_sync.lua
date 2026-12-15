local UI = require("ui/uimanager")
local logger = require("logger")
local Sync = {}
local key = "bookrelay_sync"

function Sync.enabled()
    return G_reader_settings:readSetting(key) ~= false
end

local function current(book, state)
    return state and book.reading == state and book.ui.document == state.document
        and book.ui.kosync == state.kosync
end

local function configured(book, state)
    if not current(book, state) or not Sync.enabled() then return false end
    local settings = state.kosync.settings
    return settings and not settings.auto_sync
        and settings.username and settings.username ~= ""
        and settings.userkey and settings.userkey ~= ""
end

-- A prompt can be accepted long after getProgress returns. Both silent and
-- confirmed jumps call syncToProgress, which dispatches the goto synchronously.
-- Observe just this document's instance, including manual KOSync pulls.
local function track(state)
    local k = state.kosync
    local jump = assert(k.syncToProgress)
    local update = assert(k.updateProgress)
    state.position = k:getLastProgress()
    state.originalJump = rawget(k, "syncToProgress")
    state.originalUpdate = rawget(k, "updateProgress")
    state.jump = function(self, progress)
        state.position = nil
        local ok = pcall(jump, self, progress)
        if ok then
            pcall(function() state.position = self:getLastProgress() end)
        end
    end
    -- Manual pushes count too. KOSync changes push_timestamp only when
    -- it actually submits an update (including retries queued by KOSync).
    state.update = function(self, ...)
        local timestamp = self.push_timestamp
        update(self, ...)
        if not timestamp or self.push_timestamp ~= timestamp then
            state.position = nil
            pcall(function() state.position = self:getLastProgress() end)
        end
    end
    k.syncToProgress = state.jump
    k.updateProgress = state.update
end

local function stop(book)
    local state = book.reading
    book.reading = nil
    if not state or not state.jump then return end
    local k = state.kosync
    if k.syncToProgress == state.jump then k.syncToProgress = state.originalJump end
    if k.updateProgress == state.update then k.updateProgress = state.originalUpdate end
end

local function pull(book, state)
    if not configured(book, state) or not require("ui/network/manager"):isConnected() then return end
    if not state.jump then track(state) end
    local k = state.kosync
    local before, timestamp = state.position, k.pull_timestamp
    -- Even declining a newer location must retire any pre-prompt movement.
    state.position = k:getLastProgress()
    logger.info("BookRelay: pull reading position")
    k:getProgress(false, false)
    -- A debounced call did no work. Preserve unsent page turns in that case.
    if timestamp and k.pull_timestamp == timestamp then state.position = before end
end

function Sync.pull(book)
    local state = book.reading
    if not state or state.pending then return end
    pcall(function()
        local function run()
            if state.pending ~= run then return end
            state.pending = nil
            pcall(pull, book, state)
        end
        state.pending = run
        UI:nextTick(run)
    end)
end

function Sync.ready(book)
    pcall(function()
        stop(book)
        local ui = book.ui
        if ui and ui.document and ui.kosync and Sync.enabled() then
            book.reading = {document=ui.document, kosync=ui.kosync}
            if configured(book, book.reading) then track(book.reading) end
            Sync.pull(book)
        end
    end)
end

local function push(book)
    local state = book.reading
    if not state then return end
    -- A reconnect may have scheduled a pull we haven't run yet. Don't
    -- publish an unchecked local position if sleep/close wins that race.
    if state.pending then
        state.pending = nil
        state.position = nil
        return
    end
    if not state.position or not configured(book, state)
        or not require("ui/network/manager"):isConnected() then return end
    local k = state.kosync
    local position = k:getLastProgress()
    if not position or position == state.position then return end
    logger.info("BookRelay: push reading position")
    -- Neither ensure_networking nor on_suspend: the latter disables Wi-Fi.
    k:updateProgress(false, false)
end

function Sync.suspend(book)
    pcall(push, book)
end

function Sync.close(book)
    Sync.suspend(book)
    pcall(stop, book)
end

function Sync.toggle(book)
    pcall(function()
        G_reader_settings:saveSetting(key, not Sync.enabled())
        Sync.ready(book)
    end)
end

return Sync
