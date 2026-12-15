-- Run as a standalone script. All filesystem and network operations are simulated.

local P=package.loaded
package.path='bookrelay.koplugin/?.lua;'..package.path
local files, config, notices, tasks={}, {}, {}, {}
local locks, starts, code, connected, body, fail = 0,0,200,true,'abc',false
local W={extend=function(_,obj) return obj end,new=function(_,o)return o end}
P['ui/widget/container/widgetcontainer']=W
P['ui/widget/infomessage']=W
P['ui/widget/inputdialog']=W
P['ui/uimanager']={
 show=function(_,obj) table.insert(notices,obj.text) end,
 preventStandby=function() locks=locks+1; assert(locks==1) end,
 allowStandby=function() locks=locks-1; assert(locks==0) end,
 scheduleIn=function(_,s,f) table.insert(tasks,f) end}
P['ui/network/manager']={isConnected=function() return connected end}
P.dispatcher={}
P.luasettings={open=function()return {readSetting=function() return {{type="webdav",name="Demo",address="https://example.invalid",password="sensitive"}} end}end}
P.datastorage={getSettingsDir=function() return "settings" end}
P.util={readFromFile=function(p)return files[p] end,makePath=function() return true end,urlEncode=function(s)return s end}
P['apps/filemanager/filemanagerutil']={getHomeFolder=function()return '/home' end}
P['libs/libkoreader-lfs']={attributes=function(p,a) if files[p] then return a=="size" and #files[p] or "file" end end}
P['ffi/util']={fsyncOpenedFile=function()end,fsyncDirectory=function()end,
 runInSubProcess=function(f) starts=starts+1; f(); return starts end,
 isSubProcessDone=function()return true end,terminateSubProcess=function()end}
P.rapidjson={encode=function(x)return x end,decode=function(x)return x end}
P.socketutil={set_timeout=function()end,reset_timeout=function()end}
P.ltn12={sink={table=function(t)return function(chunk)table.insert(t,chunk)end end},source={string=function(x)return x end}}
P.logger={info=function() end, warn=function(_,e) assert(not e:find("sensitive")) end}
G_reader_settings={readSetting=function(_,key)return config[key]end}
local function entry(name,props)
 return "<response><href>/inbox/"..name.."</href><propstat><prop>"..props.."</prop><status>HTTP/1.1 200 OK</status></propstat></response>"
end
local xml='<multistatus xmlns="DAV:">'..entry('',"<resourcetype><collection/></resourcetype>")..entry('A.epub',"<resourcetype/><getcontentlength>3</getcontentlength>")..'</multistatus>'
P["socket.http"]={request=function(req)
 assert(req.password=="sensitive")
 if req.method=="PROPFIND" then assert(locks==0); req.sink(xml); return 1,207,{} end
 assert(req.url=="https://example.invalid/inbox/A.epub")
 if fail then error('sensitive') end
 req.sink(body); return 1,code,{}
end}
P.ffi={cdef=function()end,cast=function(_,n)return n end,C={bd_open=function(path) if files[path] then return -1 end; files[path]=""; return 1 end,bd_close=function()end}}
io.open=function(path) return {write=function(_,x)files[path]=x;return true end,flush=function()return true end,close=function()return true end} end
os.rename=function(a,b) files[b]=files[a];files[a]=nil;return true end
os.remove=function(p)files[p]=nil end
local app=dofile("bookrelay.koplugin/main.lua")
local function step() table.remove(tasks,1)() end
local function drain() while #tasks>0 do step() end;assert(locks==0) end
connected=false;app:onResume();assert(starts==0 and #notices==0)
app:onBookRelayCheck();assert(notices[1]:find("Offline"))
connected=true
local path="/home/A.epub"
files[path]="keep"
app:onNetworkConnected();app:onResume();assert(starts==1 and locks==0)
step();assert(locks==1)
drain();assert(files[path]=="keep" and files["/home/A (2).epub"]=="abc")
files["/home/A (2).epub"]=nil
app:onBookRelayCheck();drain();assert(starts==3 and notices[#notices]:find("Nothing new"))
for _,scenario in ipairs({"status","short","exception","suspend"}) do
 files["settings/bookrelay.json"]=nil
 code=scenario=="status" and 404 or 200;body=scenario=="short" and "ab" or "abc";fail=scenario=="exception"
 app:onBookRelayCheck(); step(); assert(locks==1)
 if scenario=="suspend" then app:onSuspend();assert(locks==0);app:onResume() end
 drain()
 if scenario~="suspend" then assert(not files["/home/A (2).epub"] and notices[#notices]:find("failed")) end
end
print("Simulated worker checks passed")
