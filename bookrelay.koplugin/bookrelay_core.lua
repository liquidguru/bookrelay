local M = {}
local formats = { epub=true, azw3=true, mobi=true, pdf=true, cbz=true }

local function decode(s)
    if s:gsub("%%%x%x", ""):find("%%") or s:find("%%2[fF]") then return nil end
    return (s:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

-- Strict subset of rclone's Depth: 1 multistatus. Reject uncertain listings
-- as a unit: even one missing href could otherwise erase a tombstone.
function M.parse(xml, path)
    local base = decode(path)
    if not base then return nil end
    xml = xml:gsub("^%s*<%?xml.-%?>", ""):gsub("(<%/?)[%w_.-]+:", "%1")
    xml = xml:gsub("<([%w_-]+)%s+[^>]-(/?)>", "<%1%2>")
    local stack = {}
    for closing, tag, empty in xml:gmatch("<(/?)([%w_-]+)(/?)>") do
        if closing == "/" then
            if table.remove(stack) ~= tag then return nil end
        elseif empty == "" then stack[#stack+1] = tag end
    end
    if #stack > 0 or xml:find("<status>HTTP/[%d.]+ 507") then return nil end
    local body = xml:match("^%s*<multistatus>(.*)</multistatus>%s*$")
    if not body then return nil end
    local files, root, pos = {}, false, 1
    while body:find("%S", pos) do
        local first, last, item = body:find("%s*<response>(.-)</response>", pos)
        if first ~= pos then return nil end
        pos = last + 1
        local href = item:match("^%s*<href>([^<]+)</href>")
        if not href or item:find("<response>") or item:find("</href>.-<href>") then return nil end
        href = href:gsub("^https?://[^/]+", ""):gsub("&#39;", "'"):gsub("&apos;", "'"):gsub("&amp;", "&")
        local full = decode(href)
        if not full or full:find("[%c\\]") then return nil end
        local props
        for block in item:gmatch("<propstat>(.-)</propstat>") do
            if block:find("<status>HTTP/[%d.]+ 200[^<]*</status>") then
                props = block:match("<prop>(.-)</prop>")
            end
        end
        if not props or not props:find("<resourcetype[/>]") then return nil end
        if props:find("<collection[/>]") then
            if full:gsub("/$", "") == base:gsub("/$", "") then root = true end
        elseif full:sub(1, #base) == base then
            local name = full:sub(#base + 1)
            local ext = name:lower():match("%.([^.]+)$")
            if not name:find("/") and formats[ext] then
                local size = tonumber(props:match("<getcontentlength>(%d+)</getcontentlength>"))
                if not size or files[name] then return nil end
                files[name] = size
            end
        else
            return nil
        end
    end
    return root and files or nil
end

function M.destination(dir, name, exists)
    local stem, ext = name:match("^(.*)(%.[^.]+)$")
    local path, n = dir.."/"..name, 1
    while exists(path) or exists(path..".part") do
        n = n + 1
        path = dir.."/"..stem.." ("..n..")"..ext
    end
    return path
end

-- Pending is written only after a verified, closed part. Its disappearance
-- signals a completed rename, even if the user has since deleted the book.
function M.reconcile(ledger, listing, exists)
    if not listing then return end
    for name, pending in pairs(ledger) do
        if listing[name] == nil then
            ledger[name] = nil
        elseif pending ~= true then
            ledger[name] = not exists(pending) or nil
        end
    end
    local queue = {}
    for name, size in pairs(listing) do
        if not ledger[name] then queue[#queue+1] = {name=name, size=size} end
    end
    return queue
end

return M
