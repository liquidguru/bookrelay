local UI = require("ui/uimanager")
local dir = require("datastorage"):getSettingsDir()
local util = require("util")
local fs, proc = require("libs/libkoreader-lfs"), require("ffi/util")
local http, socketutil = require("socket.http"), require("socketutil")
local core = require("bookrelay_core")
local sync = require("bookrelay_sync")
local BookRelay = require("ui/widget/container/widgetcontainer"):extend{ name="bookrelay", is_doc_only=false }
local ledgerPath, resultPath = dir.."/bookrelay.json", dir.."/bookrelay-result.json"
local active, lastCheck
local function exists(path) return fs.attributes(path, "mode") ~= nil end

-- Reserve names with Linux O_WRONLY | O_CREAT | O_EXCL, including on FAT.
-- Use private aliases to avoid conflicting with KOReader's libc declarations.
local ffi = require("ffi")
ffi.cdef[[
    int bd_open(const char *, int, ...) __asm__("open");
    int bd_close(int) __asm__("close");
    int bd_rename(int, const char *, int, const char *, unsigned int) __asm__("renameat2");
]]
local function reserve(path)
    local fd = ffi.C.bd_open(path, 193, ffi.cast("int", 420))
    if fd < 0 then return false end
    ffi.C.bd_close(fd)
    return true
end

local function save(path, data)
    local file = assert(io.open(path..".tmp", "wb"))
    local encoded = assert(require("rapidjson").encode(data))
    assert(file:write(encoded))
    assert(file:flush())
    proc.fsyncOpenedFile(file)
    assert(file:close())
    assert(os.rename(path..".tmp", path))
    proc.fsyncDirectory(path)
end

local function read(path)
    local raw = assert(util.readFromFile(path))
    return assert(require("rapidjson").decode(raw))
end

local function request(job, name, sink)
    local req = { url=job.url, user=job.server.username, password=job.server.password, sink=sink, redirect=false }
    if name then
        req.method, req.url = "GET", job.url..util.urlEncode(name)
    else
        local body = '<propfind xmlns="DAV:"><prop><resourcetype/><getcontentlength/></prop></propfind>'
        req.method, req.source = "PROPFIND", require("ltn12").source.string(body)
        req.headers = { Depth="1", ["Content-Type"]="application/xml", ["Content-Length"]=#body }
    end
    socketutil:set_timeout(15, 60)
    local ok, code, headers = http.request(req)
    socketutil:reset_timeout()
    if ok and headers and type(code) == "number" then return code end
end

local function list(job)
    local chunks = {}
    local code = request(job, nil, require("ltn12").sink.table(chunks))
    if code ~= 207 then return {error="Listing failed: "..(code or "offline or timeout")} end
    local files = core.parse(table.concat(chunks), job.url:match("^https?://[^/]+(/.*)$"))
    if not files then return {error="Incomplete WebDAV listing"} end
    local all = exists(ledgerPath) and read(ledgerPath) or {}
    all[job.url] = all[job.url] or {}
    local queue = core.reconcile(all[job.url], files, exists)
    save(ledgerPath, all)
    return {queue=queue}
end

local function download(job, book)
    assert(util.makePath(job.folder))
    -- Only one worker runs at a time, so a leftover part is from an interrupted download.
    os.remove(job.folder.."/"..book.name..".part")
    local path = core.destination(job.folder, book.name, exists)
    local part = path..".part"
    assert(reserve(part))
    local file = assert(io.open(part, "wb"))
    local ok, code = pcall(request, job, book.name, function(chunk)
        if chunk then return file:write(chunk) and 1 end
        return 1
    end)
    local flushed = file:flush()
    if ok and code == 200 and flushed then proc.fsyncOpenedFile(file) end
    local closed = file:close()
    if not ok or code ~= 200 or not flushed or not closed or fs.attributes(part, "size") ~= book.size then
        os.remove(part)
        return {error="Download failed: "..(ok and code ~= 200 and code or "network, size or write error")}
    end
    local all = read(ledgerPath)
    all[job.url][book.name] = part
    save(ledgerPath, all)
    if exists(path) then path = core.destination(job.folder, book.name, exists) end
    -- RENAME_NOREPLACE where available. Older libc/FAT needs a reservation.
    local supported, rename = pcall(function() return ffi.C.bd_rename end)
    if not supported or not rename or rename(-100, part, -100, path, 1) ~= 0 then
        assert(reserve(path))
        assert(os.rename(part, path))
    end
    proc.fsyncDirectory(path)
    all[job.url][book.name] = true
    save(ledgerPath, all)
    return {title=(book.name:gsub("%.[^.]+$", ""):gsub(" %[%x%x%x%x%x%x%x%x%]$", ""))}
end

local function notify(text)
    UI:show(require("ui/widget/infomessage"):new{text="BookRelay\n"..text, timeout=6})
end

local function finish(job, err)
    active = nil
    if job.retry then return job.retry() end
    local text = table.concat(job.arrivals, "\n")
    if #job.arrivals > 0 then
        -- Show new books at once if the file browser is open.
        pcall(function() require("apps/filemanager/filemanager").instance:onRefresh() end)
    end
    if err then
        require("logger").warn("BookRelay:", err)
        if job.manual then text = text.."\n"..err end
    end
    if text ~= "" or job.manual then notify(text ~= "" and text or "Nothing new") end
end

local function release(job)
    if job.lock then job.lock = nil; UI:allowStandby() end
end

-- Fork separately for each transfer. Only the parent touches the standby counter.
local function run(job, book)
    os.remove(resultPath)
    if exists(resultPath) then return finish(job, "Cannot clear worker result") end
    local started, pid = pcall(proc.runInSubProcess, function()
        local ok, result = pcall(book and download or list, job, book)
        save(resultPath, ok and result or {error="Worker failed. Check folders and free space."})
    end)
    if not started or not pid then return finish(job, "Cannot start worker") end
    job.pid = pid
    job.current = book and book.name
    if book then UI:preventStandby(); job.lock = true end
    local deadline = os.time() + (book and 600 or 90)
    local function poll()
        if not proc.isSubProcessDone(pid) then
            if not job.cancel and os.time() >= deadline then
                job.cancel = "Timed out"
                release(job)
                proc.terminateSubProcess(pid)
                if book then os.remove(job.folder.."/"..book.name..".part") end
            end
            return UI:scheduleIn(0.25, poll)
        end
        release(job)
        if job.cancel then return finish(job, job.cancel) end
        local ok, result = pcall(read, resultPath)
        os.remove(resultPath)
        if not ok then return finish(job, "Worker exited without a result") end
        if result.error and not book then return finish(job, result.error) end
        if result.error then
            require("logger").warn("BookRelay:", result.error)
            if job.manual then table.insert(job.arrivals, book.name.." - "..result.error) end
        elseif book then table.insert(job.arrivals, result.title)
        else job.queue = result.queue end
        local nextBook = table.remove(job.queue)
        if nextBook then run(job, nextBook) else finish(job) end
    end
    UI:scheduleIn(0.25, poll)
end

local function servers()
    local choices, cloud = {}, require("luasettings"):open(dir.."/cloudstorage.lua")
    for _, s in ipairs(cloud:readSetting("cs_servers", {})) do
        if s.type == "webdav" then table.insert(choices, s) end
    end
    return choices
end

local function localFolder()
    return G_reader_settings:readSetting("bookrelay_local") or
        require("apps/filemanager/filemanagerutil").getHomeFolder()
end
local function remoteFolder() return G_reader_settings:readSetting("bookrelay_remote") or "inbox" end

function BookRelay:check(manual)
    require("logger").info("BookRelay: check, manual", manual, "connected", require("ui/network/manager"):isConnected(), "busy", active ~= nil)
    if active then
        if active.cancel then active.retry = function() self:check(manual) end; return end
        if manual then active.manual = true; notify("Check in progress") end
        return
    end
    if not require("ui/network/manager"):isConnected() then
        if manual then notify("Offline") end
        return
    end
    if not manual and lastCheck and os.time() - lastCheck < 4 then return end
    local choices, selected = servers(), G_reader_settings:readSetting("bookrelay_server")
    local server = #choices == 1 and choices[1]
    for i, s in ipairs(choices) do
        if (s.name or s.text or tostring(i)) == selected then server = s end
    end
    if not server then
        if manual then notify("Configure Cloud storage and select a WebDAV server") end
        return
    end
    local remote = remoteFolder():gsub("^/+", ""):gsub("/+$", "")
    local url = server.address:gsub("/+$", "").."/"
    if not url:match("^https?://[^/@?#]+/") or url:find("[?#]") then
        if manual then notify("Use a WebDAV address without embedded credentials or parameters") end
        return
    end
    if remote ~= "" then url = url..util.urlEncode(remote, "/").."/" end
    lastCheck = os.time()
    active = {manual=manual, arrivals={}, server=server, url=url, folder=localFolder()}
    run(active)
end

function BookRelay:onReaderReady() sync.ready(self) end
function BookRelay:onCloseDocument() sync.close(self) end
function BookRelay:onNetworkConnected()
    self:check(false)
    sync.pull(self)
end
function BookRelay:onResume()
    self:check(false)
    sync.pull(self)
end
function BookRelay:onBookRelayCheck() self:check(true) end
function BookRelay:onSuspend()
    if active and active.cancel then
        active.retry = nil
    elseif active then
        active.cancel, active.manual = "Suspended", false
        release(active)
        proc.terminateSubProcess(active.pid)
        if active.current then os.remove(active.folder.."/"..active.current..".part") end
        lastCheck = nil
    end
    sync.suspend(self)
end

function BookRelay:onDispatcherRegisterActions()
    require("dispatcher"):registerAction("bookrelay_check", {category="none", event="BookRelayCheck",
        title="BookRelay: Check now", general=true})
end

function BookRelay:init()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    -- The launch-time NetworkConnected event fires before plugins exist when KOReader reopens a book.
    require("logger").info("BookRelay: loaded")
    UI:scheduleIn(3, function() self:check(false) end)
end

local function edit(label, key, value)
    local dialog
    dialog = require("ui/widget/inputdialog"):new{title=label, input=value, buttons={{
        {text="Cancel", callback=function() UI:close(dialog) end},
        {text="Save", callback=function()
            local path = dialog:getInputText()
            if path ~= "" then G_reader_settings:saveSetting(key, path) end
            UI:close(dialog)
        end},
    }}}
    UI:show(dialog)
    dialog:onShowKeyboard()
end

function BookRelay:addToMainMenu(items)
    items.bookrelay = {text="BookRelay", sorting_hint="tools", sub_item_table_func=function()
        local menu = {{text="Check now", callback=function() self:check(true) end}}
        local choices = servers()
        for i, s in ipairs(choices) do
            local label = s.name or s.text or tostring(i)
            table.insert(menu, {text="WebDAV: "..label,
                checked_func=function() return #choices == 1 or G_reader_settings:readSetting("bookrelay_server") == label end,
                callback=function() G_reader_settings:saveSetting("bookrelay_server", label) end})
        end
        table.insert(menu, {text="Remote folder", callback=function() edit("Remote folder", "bookrelay_remote", remoteFolder()) end})
        table.insert(menu, {text="Local folder", callback=function() edit("Local folder", "bookrelay_local", localFolder()) end})
        table.insert(menu, {text="Sync reading position", checked_func=sync.enabled,
            callback=function() sync.toggle(self) end})
        return menu
    end}
end

return BookRelay
