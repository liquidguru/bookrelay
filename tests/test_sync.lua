-- Standalone KOReader stubs. No filesystem, Wi-Fi or server calls.
package.path = "bookrelay.koplugin/?.lua;" .. package.path
local P, tasks, log = package.loaded, {}, {}
local connected, enabled, checks = true, nil, 0
P["ui/uimanager"] = {nextTick=function(_, f) table.insert(tasks, f) end}
P["ui/network/manager"] = {isConnected=function() return connected end}
P.logger = {info=function(line) table.insert(log, line) end}
P["ui/widget/container/widgetcontainer"] = {extend=function(_, t) return t end}
P.datastorage = {getSettingsDir=function() return "." end}
P.luasettings = {open=function() return {readSetting=function() return {} end} end}
P.ffi = {cdef=function() end}
P.util, P["ffi/util"], P["libs/libkoreader-lfs"], P["socket.http"], P.socketutil = {}, {}, {}, {}, {}
G_reader_settings = {
    readSetting=function() return enabled end,
    saveSetting=function(_, _, value) enabled=value end,
}
local book = dofile("bookrelay.koplugin/main.lua")
function book:check(manual)
    assert(manual == false)
    checks = checks + 1
end
local function tick()
    while #tasks > 0 do table.remove(tasks, 1)() end
end

local settings = {username="reader", userkey="key", auto_sync=false}
local k = {settings=settings, push_timestamp=0, pull_timestamp=0}
local position, prompt, mode = 3
local pulls, pushes, unsafe = 0, 0, false
function k:getLastProgress() return position end
function k:syncToProgress(target) position=target end
local original = k.syncToProgress
function k:getProgress(network, interactive)
    if network ~= false or interactive ~= false then unsafe=true end
    pulls = pulls + 1
    if mode == "error" then error("pull failed") end
    if mode == "debounce" then return end
    self.pull_timestamp = self.pull_timestamp + 1
    if mode == "silent" then self:syncToProgress(20) end
    if mode == "prompt" then prompt=function() self:syncToProgress(40) end end
end
function k:updateProgress(network, interactive, suspend)
    if interactive then
        self.push_timestamp = self.push_timestamp + 1
        return
    end
    if network ~= false or interactive ~= false or suspend then unsafe=true end
    pushes = pushes + 1
    if mode == "error" then error("push failed") end
    self.push_timestamp = self.push_timestamp + 1
end

local originalUpdate = k.updateProgress
book.ui = {}
book:onReaderReady()
book:onResume()
book.ui.document = {}
book:onReaderReady()
tick()
assert(pulls == 0 and checks == 1)
book.ui.kosync = k
book:onReaderReady()
assert(pulls == 0)
tick()
assert(pulls == 1)
book:onSuspend()
assert(pushes == 0)

-- Decline after reading offline. Sleep must not publish the older position.
connected = false
position = 6
book:onSuspend()
book:onResume()
tick()
assert(pushes == 0 and pulls == 1)
connected, mode = true, "prompt"
book:onNetworkConnected()
assert(checks == 3 and pulls == 1)
tick()
assert(prompt and pulls == 2)
prompt = nil
book:onSuspend()
assert(pushes == 0)

-- Accept later, including a turn between request and confirmation.
book:onResume()
tick()
position = 7
prompt()
book:onSuspend()
assert(position == 40 and pushes == 0)
position = 41
book:onSuspend()
position = 42
k:updateProgress(true, true)
book:onCloseDocument()
assert(pushes == 1 and k.syncToProgress == original and k.updateProgress == originalUpdate)

mode = "silent"
book:onReaderReady()
tick()
book:onSuspend()
assert(position == 20 and pushes == 1)
position, mode = "/body/p[3]", "debounce"
book:onNetworkConnected()
tick()
book:onCloseDocument()
assert(pushes == 2)

local count = pulls
for _, field in ipairs({"username", "userkey", "auto_sync"}) do
    local old = settings[field]
    settings[field] = field == "auto_sync" or nil
    book:onReaderReady()
    tick()
    assert(k.syncToProgress == original and k.updateProgress == originalUpdate)
    position = position .. "x"
    book:onCloseDocument()
    settings[field] = old
end
assert(pulls == count and pushes == 2)
book:onReaderReady()
book:onCloseDocument()
tick()
assert(pulls == count)

connected = false
book:onReaderReady()
tick()
position = 49
connected = true
book:onNetworkConnected()
book:onSuspend()
tick()
book:onCloseDocument()
assert(pulls == count and pushes == 2)

local items = {}
book:addToMainMenu(items)
local menu = items.bookrelay.sub_item_table_func()
local toggle = menu[#menu]
assert(toggle.text == "Sync reading position" and toggle.checked_func())
book:onReaderReady()
toggle.callback()
tick()
position = 50
book:onSuspend()
assert(not toggle.checked_func() and pulls == count and pushes == 2)
mode = "error"
toggle.callback()
tick()
position = 51
book:onSuspend()
assert(toggle.checked_func() and pushes == 3 and pulls == count + 1)
local prior = checks
book:onResume()
tick()
assert(checks == prior + 1 and pulls == count + 2)
assert(not unsafe and #log == pulls + pushes)
print("BookRelay reading sync tests passed")
