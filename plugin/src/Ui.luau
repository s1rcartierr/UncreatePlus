--!nonstrict
-- One dock, four pages. No game instances or HTTP requests during construction.
local Tween = game:GetService("TweenService")
local Selection = game:GetService("Selection")
local Ui = {}
local at, size = UDim2.fromOffset, UDim2.new
local function hex(s) return Color3.fromHex(s) end
local bg, card, edge, ink, muted = hex("121419"),hex("1D2027"),hex("434853"),hex("F6F6FC"),hex("AFB5C4")
local purple, violet, green, red = hex("7950EE"),hex("B990FF"),hex("62E494"),hex("FF8F90")
local colors = {hex("6351DD"),hex("3E70DE"),hex("A64BC3"),hex("208D79")}
local function node(kind,parent,props)
    local o=Instance.new(kind)
    for k,v in props do o[k]=v end
    o.Parent=parent
    return o
end
local function box(parent,name,pos,sz,fill,radius,stroke)
    local o=node("Frame",parent,{Name=name,Position=pos,Size=sz,BorderSizePixel=0,
        BackgroundColor3=fill or bg,BackgroundTransparency=fill and 0 or 1})
    if radius then node("UICorner",o,{CornerRadius=UDim.new(0,radius)}) end
    if stroke then node("UIStroke",o,{Color=edge}) end
    return o
end
local function label(parent,text,pos,sz,n,bold,color)
    return node("TextLabel",parent,{Name="Label",Text=text,Position=pos,Size=sz,TextSize=n or 14,
        TextColor3=color or ink,Font=bold and Enum.Font.BuilderSansBold or Enum.Font.BuilderSans,
        BackgroundTransparency=1,TextXAlignment=Enum.TextXAlignment.Left,TextTruncate=Enum.TextTruncate.AtEnd})
end
local function button(parent,text,pos,sz,fn,primary)
    local b=node("TextButton",parent,{Name=text,Text=text,Position=pos,Size=sz,TextSize=14,
        TextColor3=ink,Font=Enum.Font.BuilderSansBold,BorderSizePixel=0,BackgroundColor3=primary and purple or card})
    node("UICorner",b,{CornerRadius=UDim.new(0,7)})
    if primary then
        node("UIGradient",b,{Rotation=80,Color=ColorSequence.new(Color3.new(1,1,1),hex("DAC4FF"))})
        b.BackgroundColor3=hex("916BFF")
    else
        node("UIStroke",b,{Color=edge,ApplyStrokeMode=Enum.ApplyStrokeMode.Border})
    end
    b.Activated:Connect(fn)
    return b
end
local function stack(parent,name)
    local f=box(parent,name,at(0,0),size(1,0,0,0))
    f.AutomaticSize=Enum.AutomaticSize.Y
    node("UIListLayout",f,{Padding=UDim.new(0,10),SortOrder=Enum.SortOrder.LayoutOrder})
    return f
end
local function row(p,h,name)
    return box(p,name or "Row",at(0,0),size(1,0,0,h))
end
local function title(p,text)
    return label(row(p,27),text,at(0,0),size(1,0,1,0),20,true)
end
local function note(p,text)
    local t=label(p,text,at(0,0),size(1,0,0,18),14,false,muted)
    t.TextWrapped=true
    t.TextTruncate=Enum.TextTruncate.None
    t.AutomaticSize=Enum.AutomaticSize.Y
    return t
end
local function pair(p,a,b,fn,gn)
    local r=row(p,38)
    return button(r,a,at(0,0),size(.5,-5,1,0),fn,true),button(r,b,size(.5,5,0,0),size(.5,-5,1,0),gn)
end
local function field(p,text,placeholder,value)
    local r=row(p,33,text)
    label(r,text,at(0,0),at(96,33),14)
    local f=box(r,"Field",at(98,0),size(1,-98,1,0),card,6,true)
    return node("TextBox",f,{Name="Input",Text=value or "",PlaceholderText=placeholder,PlaceholderColor3=muted,
        Position=at(9,0),Size=size(1,-18,1,0),BackgroundTransparency=1,TextColor3=ink,TextSize=14,
        Font=Enum.Font.BuilderSans,TextXAlignment=Enum.TextXAlignment.Left,ClearTextOnFocus=false,ClipsDescendants=true})
end
local function clear(p)
    for _,v in p:GetChildren() do if v:IsA("GuiObject") then v:Destroy() end end
end
local function badge(p,name,c,round)
    local b=box(p,"Avatar",at(10,10),at(38,38),c,round and 19 or 8)
    local letter=utf8.offset(name,2) or (#name+1)
    label(b,name:sub(1,letter-1):upper(),at(0,0),size(1,0,1,0),20,true).TextXAlignment=Enum.TextXAlignment.Center
end
function Ui.new(widget,config)
    local self={}
    local full=size(1,0,1,0)
    local root=box(widget,"UncreatePlusPanel",at(0,0),full,bg)
    -- Three faces of the mark, rasterized only once.
    local logo=box(root,"Cube",at(16,12),at(32,32))
    for ix=0,29 do
        local d=math.abs(ix-14.5)*.51
        box(logo,"Top",at(ix,math.floor(d)),at(1,math.max(1,math.floor(15-2*d))),hex("D4B2FF"))
        if math.abs(ix-14.5)>1 then
            box(logo,"Side",at(ix,math.floor(17-d)),at(1,14),ix<15 and violet or hex("945FFC"))
        end
    end
    local brand=label(root,'Uncreate<font color="#B990FF">+</font>',at(58,0),size(1,-80,0,55),26,true)
    brand.RichText=true
    local tabs=box(root,"Tabs",at(7,53),size(1,-14,0,36))
    box(root,"Divider",at(0,89),size(1,0,0,1),edge)
    local bar=box(tabs,"Active",at(4,33),size(.25,-8,0,3),violet,2)
    local pages,links={},{}
    local function switch(name)
        for k,f in pages do
            f.Visible=k==name
            links[k].TextColor3=k==name and ink or muted
        end
        self.page=name
        Tween:Create(bar,TweenInfo.new(.15),{Position=links[name].Position+at(4,33)}):Play()
        if self.onPage then self.onPage(name) end
    end
    self.show=switch
    local function scroller(parent,name,pos,sz)
        local f=node("ScrollingFrame",parent,{Name=name,Position=pos,Size=sz,BackgroundTransparency=1,
            BorderSizePixel=0,CanvasSize=at(0,0),AutomaticCanvasSize=Enum.AutomaticSize.Y,
            ScrollingDirection=Enum.ScrollingDirection.Y,ScrollBarThickness=4,ScrollBarImageColor3=edge})
        node("UIPadding",f,{PaddingTop=UDim.new(0,15),PaddingLeft=UDim.new(0,16),
            PaddingRight=UDim.new(0,16),PaddingBottom=UDim.new(0,22)})
        node("UIListLayout",f,{Padding=UDim.new(0,11),SortOrder=Enum.SortOrder.LayoutOrder})
        return f
    end
    for i,name in {"Servers","Live","History","Settings"} do
        local b=button(tabs,name,size((i-1)/4,0,0,0),size(.25,0,0,32),function() switch(name) end)
        b.BackgroundTransparency=1
        b.UIStroke:Destroy()
        links[name]=b
        pages[name]=scroller(root,name,at(0,90),size(1,0,1,-90))
    end
    local servers,live,history,settings=pages.Servers,pages.Live,pages.History,pages.Settings
    title(servers,"Saved servers")
    local saved=stack(servers,"Profiles")
    box(servers,"Line",at(0,0),size(1,0,0,1),edge)
    local heading=title(servers,"New connection")
    local fields={
        label=field(servers,"Server name","My project"),
        url=field(servers,"Address","host:port","127.0.0.1:7888"),
        name=field(servers,"Display name","Your name",config.name),
        key=field(servers,"Access key","Paste your role key"),
    }
    -- Keep the secret invisible even while pasting it.
    local key=fields.key
    local dots=label(key.Parent,"",at(10,0),size(1,-20,1,0),15)
    key.TextTransparency=1
    key:GetPropertyChangedSignal("Text"):Connect(function()
        dots.Text=key.Text=="" and "" or string.rep("•",math.min(16,#key.Text))
        if key.Text=="" then dots.Text="Paste your role key" dots.TextColor3=muted else dots.TextColor3=ink end
    end)
    dots.Text="Paste your role key"
    dots.TextColor3=muted
    local loadedAddress=fields.url.Text
    fields.url:GetPropertyChangedSignal("Text"):Connect(function()
        if fields.url.Text~=loadedAddress then key.Text="" end
        loadedAddress=fields.url.Text
    end)
    local remember=false
    local check
    local function setRemember(v)
        remember=v
        check.Text=v and "✓" or ""
        check.BackgroundColor3=v and purple or card
    end
    local opt=row(servers,26)
    check=button(opt,"",at(1,2),at(22,22),function() setRemember(not remember) end)
    check.Name="Remember"
    label(opt,"Remember key on this computer",at(33,0),size(1,-33,1,0),14)
    function self.clearKey() key.Text="" setRemember(false) end
    local function read()
        local v={remember=remember}
        for k,f in fields do v[k]=f.Text:match("^%s*(.-)%s*$") end
        if v.label=="" then v.label=v.url end
        return v
    end
    local connect=button(servers,"Connect",at(0,0),size(1,0,0,41),function() self.connect(read()) end,true)
    local feedback=note(servers,"Profiles are saved after connection. Remembered keys are stored in plain text.")
    function self.message(text,bad)
        feedback.Text=text
        feedback.TextColor3=bad and red or muted
    end
    function self.profiles(list)
        clear(saved)
        if #list==0 then
            local empty=box(saved,"Empty",at(0,0),size(1,0,0,66),card,8,true)
            badge(empty,"+",colors[1])
            label(empty,"Your first server",at(60,8),size(1,-70,0,20),16,true)
            label(empty,"Connect below to save it here.",at(60,30),size(1,-68,0,22),14,false,muted)
        end
        for i,v in list do
            local r=box(saved,"Profile",at(0,0),size(1,0,0,65),card,8,true)
            badge(r,v.label,colors[(i-1)%4+1])
            label(r,v.label,at(57,9),size(1,-174,0,23),16,true)
            label(r,v.url,at(57,31),size(1,-174,0,22),13,false,muted)
            local function fill()
                loadedAddress=v.url
                fields.url.Text=v.url
                fields.name.Text=v.name
                fields.label.Text=v.label
                fields.key.Text=v.key or ""
                setRemember(v.key~=nil)
                self.settings(v)
                heading.Text="Connection details"
                servers.CanvasPosition=Vector2.new(0,servers.AbsoluteCanvasSize.Y)
            end
            button(r,"Connect",size(1,-110,0,8),at(100,27),function()
                fill()
                if not v.key then key:CaptureFocus() else self.connect(read()) end
            end,true)
            button(r,"Edit",size(1,-110,0,39),at(45,19),fill).TextSize=12
            button(r,"Forget",size(1,-60,0,39),at(50,19),function() self.forget(i) end).TextSize=12
        end
    end
    local state=row(live,25)
    local dot=box(state,"Status",at(0,6),at(13,13),muted,8)
    local status=label(state,"Disconnected",at(23,0),size(1,-23,1,0),17,true)
    local project=title(live,"No project")
    local info=note(live,"Choose a saved server or add a new connection.")
    local tools=stack(live,"Actions")
    local snapshot,terrain=pair(tools,"Save Snapshot","Update Terrain",function() self.snapshot() end,function() self.terrain() end)
    local peopleTitle=title(tools,"Collaborators")
    local people=stack(tools,"Peers")
    local locksTitle=title(tools,"Object locks")
    local selected=note(tools,"")
    local locks=stack(tools,"Locks")
    local lock,unlock=pair(tools,"Lock","Unlock",function() self.lock(true) end,function() self.lock(false) end)
    local function selection()
        local item=Selection:Get()[1]
        selected.Text=item and item:GetFullName() or "Select an object in Explorer to lock it."
    end
    self.selection=Selection.SelectionChanged:Connect(selection)
    selection()
    local disconnect=button(live,"Disconnect",at(0,0),size(1,0,0,36),function() self.stop() end)
    disconnect.TextColor3=red
    local log=note(live,"")
    local lines={}
    function self.log(msg)
        table.insert(lines,1,os.date("%H:%M").."  "..tostring(msg))
        lines[9]=nil
        log.Text=table.concat(lines,"\n")
    end
    function self.busy(busy) terrain.Text=busy and "Scanning…" or "Update Terrain" end
    function self.status(s,text,current)
        tools.Visible=current~=nil and s=="Live"
        disconnect.Visible=current~=nil and s~="Loading"
        connect.Text=current and "View session" or "Connect"
        status.Text=({Live="Connected",Idle="Disconnected",Error="Sync interrupted"})[s] or s
        dot.BackgroundColor3=s=="Live" and green or s=="Error" and red or muted
        project.Text=current and current._project~="" and current._project or "Uncreate+"
        info.Text=text
        info.TextColor3=s=="Error" and red or muted
        if current then
            snapshot.Visible=current._role=="Owner"
            terrain.Visible=current._role=="Owner" or current._role=="Developer"
            snapshot.Parent.Visible=terrain.Visible
            lock.Parent.Visible=current._role~="Viewer"
        end
    end
    local last=""
    function self.peers(peers,id)
        local sig={}
        for _,p in peers do table.insert(sig,tostring(p.id)..p.name..tostring(p.role)) end
        local k=table.concat(sig,"|")
        if last==k then return end
        last=k
        clear(people)
        peopleTitle.Text="Collaborators ("..#peers..")"
        for i,p in peers do
            local r=row(people,56)
            badge(r,p.name,colors[(i-1)%4+1],true)
            label(r,p.name..(p.id==id and " (you)" or ""),at(59,7),size(1,-145,0,22),16,true)
            label(r,"Online",at(59,28),at(70,20),13,false,green)
            label(r,p.role or "",size(1,-82,0,0),at(82,56),14,true,muted).TextXAlignment=Enum.TextXAlignment.Right
        end
    end
    local histInfo=note(history,"Connect to a project to see its history.")
    local changes=stack(history,"Timeline")
    local function stamp(t) return os.date("%b %d   %H:%M",t) end
    function self.lockList(data)
        clear(locks)
        locksTitle.Text="Object locks ("..#data..")"
        for _,v in data do note(locks,v.name.."  /  "..v.path) end
    end
    function self.history(data,owner,before)
        clear(changes)
        histInfo.Text=data and ("Revision "..data.rev) or "Connect to a project to see its history."
        if not data then return end
        local top=row(changes,29)
        label(top,"Recent changes",at(0,0),size(1,-88,1,0),20,true)
        button(top,"Refresh",size(1,-80,0,0),at(80,28),function() self.refresh() end)
        if #data.events==0 then note(changes,"No changes yet.") end
        for i,v in data.events do
            local r=row(changes,49)
            local c=({Created=green,Deleted=red,Moved=hex("F6BC62")})[v.action] or violet
            box(r,"Mark",at(0,6),at(4,36),c,3)
            label(r,v.actor.."   /   "..v.action,at(14,0),size(1,-122,0,23),15,true)
            label(r,stamp(v.at),size(1,-101,0,0),at(101,23),13,false,muted).TextXAlignment=Enum.TextXAlignment.Right
            label(r,v.path,at(14,22),size(1,-14,0,23),14,false,muted)
        end
        if #data.events==50 then
            button(changes,"Older changes",at(0,0),size(1,0,0,32),function() self.refresh(data.events[50].num) end)
        end
        local bk=row(changes,33)
        label(bk,"Backups",at(0,0),size(1,-130,1,0),20,true)
        if owner then button(bk,"Back up now",size(1,-111,0,0),at(111,31),self.backup,true) end
        if #data.backups==0 then note(changes,"No saved backups.") end
        for _,v in data.backups do
            local r=box(changes,"Backup",at(0,0),size(1,0,0,58),card,8,true)
            label(r,stamp(v.at),at(11,7),size(1,-112,0,22),15,true)
            label(r,("%.2f MB"):format(v.size/1048576),at(11,29),at(150,19),13,false,muted)
            if owner then button(r,"Restore",size(1,-91,0,13),at(80,32),function() self.restore(v.file,data.rev) end).TextColor3=violet end
        end
        history.CanvasPosition=Vector2.zero
    end
    title(settings,"Sync settings")
    note(settings,"Exclusions apply to the next connection. Use a comma-separated list of Root/TopLevelName paths. All collaborators must match the host.")
    local rules=field(settings,"Exclusions","Workspace/Local",config.rules)
    button(settings,"Add Rojo example",at(0,0),size(1,0,0,34),function()
        rules.Text..=(rules.Text=="" and "" or ",").."ReplicatedStorage/Shared,ServerScriptService/Server,StarterPlayerScripts/Client"
    end)
    note(settings,"Match the example to your own Rojo project before hosting.")
    title(settings,"Terrain")
    note(settings,"Host bounds in studs. Enter minX, minY, minZ, maxX, maxY, maxZ.")
    local bounds=field(settings,"Bounds","Terrain limits",config.bounds)
    function self.readSettings() return rules.Text,bounds.Text end
    function self.settings(v) rules.Text=v.rules or "" bounds.Text=v.bounds or config.bounds end
    title(settings,"Local storage")
    note(settings,"Saved server profiles include their sync settings. Forget removes the local profile and its saved key. Share only the appropriate role key with a trusted collaborator.")
    note(settings,"Uncreate+ 0.1.2   /   Protocol 3")
    local modal=box(root,"Review",at(0,0),full,bg)
    modal.Visible=false
    modal.ZIndex=10
    modal.Active=true
    local body=scroller(modal,"Details",at(0,0),size(1,0,1,-70))
    title(body,"Review before continuing")
    local message=note(body,"")
    message.TextSize=16
    message.TextColor3=ink
    local answer=Instance.new("BindableEvent")
    local function close(value)
        if modal.Visible then modal.Visible=false answer:Fire(value) end
    end
    button(modal,"Cancel",size(0,16,1,-55),size(.5,-21,0,40),function() close(false) end)
    button(modal,"Continue",size(.5,5,1,-55),size(.5,-21,0,40),function() close(true) end,true)
    function self.confirm(text)
        if modal.Visible then return false end
        message.Text=text
        body.CanvasPosition=Vector2.zero
        modal.Visible=true
        return answer.Event:Wait()
    end
    function self.cancel() close(false) end
    function self.cleanup() self.cancel() self.selection:Disconnect() answer:Destroy() end
    self.status("Idle","Choose a server to begin.",nil)
    switch("Servers")
    return self
end
return Ui
