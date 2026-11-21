local WidgetContainer=require('ui/widget/container/widgetcontainer')
local UIManager=require('ui/uimanager')
local InfoMessage=require('ui/widget/infomessage')
local Menu=require('ui/widget/menu')
local ButtonDialog=require('ui/widget/buttondialog')
local InputDialog=require('ui/widget/inputdialog')
local QRMessage=require('ui/widget/qrmessage')
local Trapper=require('ui/trapper')
local NetworkMgr=require('ui/network/manager')
local Store=require('feishu/store')
local Client=require('feishu/client')
local C=require('feishu/common')
local Plugin=WidgetContainer:extend{name='feishu',is_doc_only=false}

function Plugin:init()
    self.store=Store.new(require('datastorage'):getDataDir()..'/feishu')
    self.ui.menu:registerToMainMenu(self)
end
function Plugin:message(text) UIManager:show(InfoMessage:new{text=text}) end
function Plugin:client()
    return Client.new(self.store:config(),function(c) self.store:saveConfig(c) end)
end
function Plugin:job(label,task,done,failed,show_progress)
    if self.busy then return self:message('飞书任务正在执行，请稍后再试。') end
    NetworkMgr:runWhenOnline(function()
        if self.busy then return end
        self.busy=true
        Trapper:wrap(function()
            local progress_widget,poll_progress,last_text
            if show_progress then
                self.store:progress(label)
                progress_widget=InfoMessage:new{text=label,show_icon=false}
                UIManager:show(progress_widget)
                UIManager:forceRePaint()
                poll_progress=function()
                    local ok,text=pcall(self.store.readProgress,self.store)
                    if ok and text and text~=last_text then
                        last_text=text
                        progress_widget[1]:free()
                        progress_widget.text=text..'\n轻点可取消，旧版本保留。'
                        progress_widget:init()
                        UIManager:setDirty(nil,'ui')
                    end
                    UIManager:scheduleIn(1,poll_progress)
                end
                UIManager:scheduleIn(1,poll_progress)
            end
            local outer_ok,completed,result=pcall(function()
                return Trapper:dismissableRunInSubprocess(function()
                    local ok,value=pcall(task)
                    return {ok=ok,value=value}
                end,progress_widget or label)
            end)
            if poll_progress then
                UIManager:unschedule(poll_progress)
                progress_widget.dismiss_callback=nil
                if completed or not outer_ok then UIManager:close(progress_widget) end
            end
            self.busy=false
            if not outer_ok or not completed then
                if failed then failed() end
                return self:message('操作已取消，已下载版本保留。')
            end
            if not result or not result.ok then
                if failed then failed() end
                local text=require('feishu/errors').message(result and result.value)
                -- Only sanitized stage/status/code, never response bodies or credentials.
                require('logger').warn('[Feishu]',text)
                return self:message(text)
            end
            done(result.value)
        end)
    end)
end
function Plugin:input(title,password,callback)
    local dialog
    dialog=InputDialog:new{title=title,input='',text_type=password and 'password' or nil,
        buttons={{ {text='取消',callback=function() UIManager:close(dialog) end},
            {text='保存',is_enter_default=true,callback=function()
                local value=dialog:getInputText()
                if value=='' then return end
                UIManager:close(dialog); callback(value)
            end} }}}
    UIManager:show(dialog); dialog:onShowKeyboard()
end
function Plugin:configure()
    if self.busy or self.login_flow then return self:message('请先关闭登录二维码或等待当前任务结束。') end
    self:input('个人飞书应用 App ID',false,function(id)
        if not id:match('^cli_[%w]+$') then return self:message('App ID 格式无效。') end
        self:input('个人应用 App Secret（仅保存在本机）',true,function(secret)
            self.store:saveConfig({app_id=id,app_secret=secret,brand='feishu'})
            self:message('应用已保存。请使用“扫码登录”。')
        end)
    end)
end
function Plugin:login()
    if self.login_flow then return self:message('登录二维码已打开。关闭二维码可取消。') end
    self:job('正在获取飞书授权二维码…',function()
        local client=self:client()
        if not client.config.app_id then return client:startRegistration() end
        return client:startLogin()
    end,function(flow)
        self.login_flow=flow
        local qr
        qr=QRMessage:new{title=flow.kind=='registration' and '首次使用：扫码创建个人应用' or '用手机飞书扫码授权',text=flow.verification_uri_complete or flow.verification_uri,
            width=require('device').screen:getWidth()-40,height=require('device').screen:getWidth()-40,
            dismiss_callback=function() self.login_flow=nil; if self.poll then UIManager:unschedule(self.poll) end end}
        self.poll=function()
            if self.login_flow~=flow then return end
            if os.time()>=flow.expires_at then
                UIManager:close(qr); self.login_flow=nil
                return self:message('二维码已过期，请重新登录。')
            end
            self:job(false,function()
                local client=self:client()
                local state=flow.kind=='registration' and client:pollRegistration(flow) or client:pollLogin(flow)
                if state=='complete' and flow.kind~='registration' then client:identity() end
                return state
            end,function(state)
                if self.login_flow~=flow then return end
                if state=='complete' then
                    UIManager:close(qr); self.login_flow=nil
                    if flow.kind=='registration' then self:login() else self:recent() end
                else
                    if state=='slow_down' then flow.interval=flow.interval+5 end
                    UIManager:scheduleIn(flow.interval,self.poll)
                end
            end,function() UIManager:close(qr); self.login_flow=nil end)
        end
        UIManager:show(qr)
        UIManager:scheduleIn(flow.interval,self.poll)
    end)
end
function Plugin:openBook(book)
    local f=io.open(book.path,'rb')
    if not f then return self:message('本地 EPUB 不存在，请重新下载。') end
    f:close()
    if self.ui.document then self.ui:switchDocument(book.path)
    else require('apps/reader/readerui'):showReader(book.path) end
end
function Plugin:download(item)
    self:job('正在下载正文、图片并生成 EPUB…\n轻点可取消，旧版本保留。',function()
        return self.store:download(self:client(),item,function(text) self.store:progress(text) end)
    end,function(book)
        local dialog
        dialog=ButtonDialog:new{title=book.title..'\n下载完成'..(#book.warnings>0 and ('，'..#book.warnings..' 处内容需查看原文') or ''),
            buttons={{ {text='开始阅读',callback=function() UIManager:close(dialog); self:openBook(book) end},
                {text='关闭',callback=function() UIManager:close(dialog) end} }}}
        UIManager:show(dialog)
    end,nil,true)
end
function Plugin:choose(item,book)
    local dialog
    local buttons={}
    if book then buttons[#buttons+1]={{text='打开已下载版本',callback=function() UIManager:close(dialog); self:openBook(book) end}} end
    buttons[#buttons+1]={{text=book and '重新下载最新版本' or '下载为 EPUB',callback=function() UIManager:close(dialog); self:download(item) end}}
    buttons[#buttons+1]={{text='取消',callback=function() UIManager:close(dialog) end}}
    dialog=ButtonDialog:new{title=item.title or '飞书文档',buttons=buttons}
    UIManager:show(dialog)
end
function Plugin:recent(cursor)
    self:job('正在读取飞书最近访问…',function()
        local client=self:client()
        if not client.config.account_id then client:identity() end
        return client:recent(cursor)
    end,function(result)
        local books=self.store:books(self.store:config())
        local menu,items
        items={{text='刷新最近访问',callback=function() UIManager:close(menu); self:recent() end}}
        for _,item in ipairs(result.items) do
            local found
            for _,b in pairs(books) do if b.source.token==item.token then found=b; break end end
            local book=found
            items[#items+1]={text=(book and '[已下载] ' or '')..item.title,callback=function() UIManager:close(menu); self:choose(item,book) end}
        end
        if result.has_more and result.page_token then items[#items+1]={text='下一页',callback=function() UIManager:close(menu); self:recent(result.page_token) end} end
        menu=Menu:new{title='飞书最近访问',item_table=items}
        UIManager:show(menu)
    end)
end
function Plugin:library()
    local config=self.store:config()
    if not config.account_id then return self:message('尚无已下载文档，请先扫码登录。') end
    local books=self.store:books(config)
    local items,menu={},nil
    for _,b in pairs(books) do
        items[#items+1]={text=b.title..' · '..os.date('%m-%d %H:%M',b.downloaded_at),callback=function()
            UIManager:close(menu); self:choose(b.source,b)
        end}
    end
    table.sort(items,function(a,b) return a.text<b.text end)
    if #items==0 then return self:message('暂无已下载文档。') end
    menu=Menu:new{title='飞书已下载（可离线阅读）',item_table=items}
    UIManager:show(menu)
end
function Plugin:addToMainMenu(menu_items)
    local placement=require('feishu/menu')
    placement.place(require('ui/elements/filemanager_menu_order'))
    placement.place(require('ui/elements/reader_menu_order'))
    menu_items.feishu={text='飞书文档',sorting_hint='tools',sub_item_table={
        {text='最近访问',callback=function() self:recent() end},
        {text='已下载',callback=function() self:library() end},
        {text='添加文档链接',callback=function() self:input('飞书 docx / wiki 链接',false,function(url)
            local ok,item=pcall(C.source,url)
            if ok then self:choose(item) else self:message('请输入有效的飞书 docx / wiki HTTPS 链接。') end
        end) end},
        {text='扫码登录',callback=function() self:login() end},
        {text='配置个人应用',callback=function() self:configure() end},
        {text='退出登录（保留离线文档）',callback=function()
            if self.busy or self.login_flow then return self:message('请先关闭登录二维码或等待当前任务结束。') end
            local c=self.store:config(); c.access_token=nil; c.refresh_token=nil; c.expires_at=nil
            self.store:saveConfig(c); self:message('已退出，离线文档保留。')
        end},
    }}
end
return Plugin
