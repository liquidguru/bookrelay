local core = dofile("bookrelay.koplugin/bookrelay_core.lua")
local function entry(path, size)
    local props = size and ("<D:resourcetype/><D:getcontentlength>"..size.."</D:getcontentlength>")
        or "<D:resourcetype><D:collection/></D:resourcetype>"
    return "<D:response><D:href>"..path.."</D:href><D:propstat><D:prop>"..props..
        "</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
end
local function listing(items)
    return '<?xml version="1.0"?><D:multistatus xmlns:D="DAV:">'..
        entry("/inbox/")..items.."</D:multistatus>"
end
local function parse(xml) return core.parse(xml, "/inbox/") end
local xml = listing(entry("https://example.invalid/inbox/A%20%26%20B+%C3%A9.EPUB", 123)..
    entry("/inbox/test.part", 1)..entry("/inbox/test.epub.tmp", 2)..
    entry("/inbox/sub/", nil)..entry("/inbox/sub/book.pdf", 1)..entry("/inbox/a.txt", 4))
local files = assert(parse(xml))
local title = "A & B+é.EPUB"
assert(files[title] == 123 and #core.reconcile({}, files, function() end) == 1)
for _, ext in ipairs({"azw3","mobi","pdf","cbz","epub"}) do
    local name = "test."..ext
    assert(parse(listing(entry("/inbox/"..name, 22)))[name] == 22)
end
assert(not parse(xml:sub(1, -5)))
assert(not parse("<multistatus></multistatus>"))
assert(not parse(xml:gsub("200 OK", "403 Forbidden")))
assert(not parse(xml:gsub("123", "bad")))
assert(not parse(xml:gsub("</D:prop>", "")))
assert(not parse(xml:gsub("200 OK", "507 Insufficient Storage")))
assert(parse(xml:gsub("<D:resourcetype/>", '<resourcetype xmlns="DAV:"></resourcetype>'))[title] == 123)
assert(not parse(listing(entry("/inbox/..%2Fsecret.pdf", 10))))
assert(not parse(listing(entry("/other/file.pdf", 10))))
assert(not parse(listing("<D:response>")))
local function exists(path) return path == "/x/a.pdf" or path == "/x/a (2).pdf.part" end
assert(core.destination("/x", "a.pdf", exists) == "/x/a (3).pdf")
local ledger = {old=true, [title]="/x/done.part"}
assert(not core.reconcile(ledger, nil, exists) and ledger.old)
assert(#core.reconcile(ledger, files, exists) == 0 and not ledger.old and ledger[title] == true)
assert(#core.reconcile(ledger, files, exists) == 0)
ledger[title] = "/x/a (2).pdf.part"
assert(core.reconcile(ledger, files, exists)[1].name == title)
ledger[title] = true
core.reconcile(ledger, parse(listing("")), exists)
assert(not next(ledger))
print("BookRelay core tests passed")
