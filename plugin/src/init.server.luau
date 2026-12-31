--!nonstrict
if not game:GetService("RunService"):IsEdit() then return end
local Http=game:GetService("HttpService")
local Selection=game:GetService("Selection")
local Session=require(script.Session)
local Ui=require(script.Ui)
local toolbar=plugin:CreateToolbar("Uncreate+")
local toggle=toolbar:CreateButton("UncreatePlusToggle","Open Uncreate+", "", "Uncreate+")
toggle.ClickableWhenViewportHidden=true
local widget=plugin:CreateDockWidgetPluginGuiAsync("UncreatePlusDock",DockWidgetPluginGuiInfo.new(
    Enum.InitialDockState.Right,false,false,390,690,315,330))
widget.Name="UncreatePlus"
widget.Title="Uncreate+"
widget.ZIndexBehavior=Enum.ZIndexBehavior.Sibling
toggle.Click:Connect(function() widget.Enabled=not widget.Enabled end)
widget:GetPropertyChangedSignal("Enabled"):Connect(function() toggle:SetActive(widget.Enabled) end)
toggle:SetActive(widget.Enabled)

local storage="UncreatePlusProfilesV1"
local profiles={}
-- One string avoids Studio dictionary restrictions on punctuation in addresses.
local function loadProfiles()
    local raw=plugin:GetSetting(storage)
    if type(raw)~="string" then return end
    for _,v in Http:JSONDecode(raw) do
        if type(v)=="table" and type(v.url)=="string" and type(v.name)=="string" and type(v.label)=="string"
            and (not v.key or type(v.key)=="string") then table.insert(profiles,v) end
    end
end
local loaded=pcall(loadProfiles)
local ui=Ui.new(widget,{name=profiles[1] and profiles[1].name or "",rules="",bounds="-512,-128,-512,512,256,512"})
ui.profiles(profiles)
local function persist()
    ui.profiles(profiles)
    if not loaded or not pcall(function() plugin:SetSetting(storage,Http:JSONEncode(profiles)) end) then
        ui.message("Unable to save profiles in Studio.",true)
    end
end
ui.forget=function(i)
    local v=profiles[i]
    if v and ui.confirm("Remove "..v.label.." and its saved key from this computer?") and profiles[i]==v then
        table.remove(profiles,i)
        ui.clearKey()
        persist()
    end
end
-- A plugin can unload during a play test or a Studio crash before a warning
-- renders. Keep a per-place marker until an explicit disconnect.
local marker="UncreatePlusSession_"..tostring(game.PlaceId)
local function remember(value)
    pcall(function() plugin:SetSetting(marker,value) end)
end
local known,interrupted=pcall(function() return plugin:GetSetting(marker) end)
local offlineMessage="Previous session ended without Disconnect. Sync is OFF. Save a local copy before reconnecting."
if known and interrupted==true then
    widget.Enabled=true
    widget.Title="Uncreate+  /  NOT CONNECTED"
    ui.message(offlineMessage,true)
    warn("[Uncreate+] "..offlineMessage)
end
local session
local function reset()
    session=nil
    widget.Title="Uncreate+"
    ui.cancel()
    ui.peers({},0)
    ui.lockList({})
    ui.history(nil)
    ui.busy(false)
    ui.status("Idle","Choose a server to begin.",nil)
end
ui.stop=function()
    local s=session
    if not s then return end
    if s:_hasUnsentChanges() and not ui.confirm("There are unsent edits. Save your place locally. Disconnect and discard the outgoing queue?") then return end
    if session==s then remember(false) reset() s:Stop() end
end
local function command(action,data)
    local s=session
    if not s or s._status~="Live" then return end
    local ok,result=s:Control(action,data)
    if s~=session then return end
    if not ok then
        ui.log(result)
        ui.show("Live")
        return
    end
    return result
end
local refreshId=0
ui.refresh=function(before,onlyLocks)
    refreshId+=1
    local n=refreshId
    local s=session
    if not s or s._status~="Live" then return end
    local ok,data=s:Control("history",{before=before})
    if session~=s or n~=refreshId then return end
    if not ok then
        ui.log(data)
        if not onlyLocks then ui.history(nil) end
        return
    end
    ui.lockList(data.locks)
    if not onlyLocks then ui.history(data,s._role=="Owner",before) end
end
ui.onPage=function(page)
    if page=="History" or page=="Live" then task.spawn(ui.refresh,nil,page=="Live") end
end
ui.lock=function(value)
    local item=Selection:Get()[1]
    if not item then ui.log("Select a synced object first.") return end
    if command("lock",{object=item,lock=value}) then ui.refresh(nil,true) end
end
ui.snapshot=function() if session then session:UploadSnapshot() end end
ui.terrain=function() if session then session:UpdateTerrain(ui.busy) end end
ui.backup=function() if command("backup",{}) then ui.refresh() end end
ui.restore=function(file,rev)
    local s=session
    if not s or not ui.confirm("Replace the server project with "..file.."?\n\nOther collaborators must disconnect. Your current place will stay open. Reconnect to load the restored project.") then return end
    if session~=s then return end
    local ok,msg=s:Control("restore",{file=file,rev=rev})
    if ok then
        ui.message("Backup restored. Reconnect to download it.")
        ui.show("Servers")
    elseif session==s then ui.log(msg) ui.show("Live") end
end
ui.connect=function(v)
    if session then ui.show("Live") return end
    if v.name=="" or v.key=="" or v.url=="" then
        ui.message("Enter the address, display name and access key.",true)
        return
    end
    if v.url:find("[%s@?#]") or v.url:gsub("^https?://",""):gsub("/$",""):find("/") then
        ui.message("Use host:port or an HTTPS origin.",true)
        return
    end
    v.rules,v.bounds=ui.readSettings()
    local s
    local first=true
    local alerted=false
    s=Session.new(v.url,v.key,v.name,{
        OnStatus=function(status,text)
            if session~=s then return end
            if status=="Error" and (not alerted or s._blocked) then
                alerted=true
                widget.Title="Uncreate+  /  SYNC INTERRUPTED"
                if not first then remember(true) end
                widget.Enabled=true
                warn("[Uncreate+] "..tostring(text).." Save a local copy before reconnecting.")
                ui.show("Live")
                ui.log("SYNC INTERRUPTED  /  Save locally before reconnecting.")
            elseif status=="Live" or status=="Idle" then
                alerted=false
                widget.Title="Uncreate+"
            end
            if status=="Idle" or (status=="Error" and s:ClientId()==0) then
                reset()
                if status=="Error" then widget.Title="Uncreate+  /  NOT CONNECTED" end
                ui.message(text,status=="Error")
                ui.show("Servers")
                return
            end
            ui.status(status,text,s)
            if status=="Live" and first then
                first=false
                remember(true)
                for i=#profiles,1,-1 do
                    if profiles[i].url==v.url then table.remove(profiles,i) end
                end
                if not v.remember then v.key=nil end
                table.insert(profiles,1,v)
                ui.clearKey()
                persist()
                ui.message("Profile saved on this computer.")
                task.spawn(ui.refresh,nil,true)
            end
        end,
        OnLog=function(text) if session==s then ui.log(text) end end,
        OnPeers=function(peers) if session==s then ui.peers(peers,s:ClientId()) end end,
        Confirm=function(text)
            if session~=s then return false end
            widget.Enabled=true
            return ui.confirm(text)
        end,
    },v.bounds)
    local ok,err=pcall(s.Configure,s,v.rules)
    if not ok then ui.message(tostring(err),true) return end
    session=s
    ui.show("Live")
    s:Start()
end
local refreshThread=task.spawn(function()
    while true do
        task.wait(8)
        if session and widget.Enabled and ui.page=="Live" then ui.refresh(nil,true) end
    end
end)
plugin.Unloading:Connect(function()
    task.cancel(refreshThread)
    local s=session
    session=nil
    ui.cleanup()
    if s then s:Stop() end
end)
