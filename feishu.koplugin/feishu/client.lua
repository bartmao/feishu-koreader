local C = require("feishu/common")
local json = require("json")
local Client = {}
Client.__index = Client
Client.scope = "offline_access search:docs:read docx:document:readonly docs:document.media:download wiki:node:read"
function Client.new(config, save, transport, sleep)
    local brand = config.brand or "feishu"
    assert(brand == "feishu" or brand == "lark", "invalid_brand")
    return setmetatable({config=config, save=save or function() end,
        transport=transport or require("feishu/transport").request,
        sleep=sleep or require("socket").sleep,
        api=brand=="lark" and "https://open.larksuite.com" or "https://open.feishu.cn",
        accounts=brand=="lark" and "https://accounts.larksuite.com" or "https://accounts.feishu.cn"}, Client)
end
function Client:oauth(path, fields, basic)
    local headers={["content-type"]="application/x-www-form-urlencoded"}
    if basic then headers.authorization="Basic "..require("mime").b64(self.config.app_id..":"..self.config.app_secret) end
    local status, raw = self.transport(self.accounts..path, "POST", headers, C.form(fields))
    local ok, data=pcall(json.decode, raw)
    assert(ok and type(data)=="table", "oauth_invalid_response")
    return data, status
end
function Client:startLogin()
    assert(self.config.app_id and self.config.app_secret, "application_not_configured")
    local d, status=self:oauth("/oauth/v1/device_authorization", {client_id=self.config.app_id,scope=self.scope}, true)
    assert(status==200 and not d.error and d.device_code, "device_authorization_failed")
    local url=d.verification_uri_complete or d.verification_uri
    assert(type(url)=="string" and url:sub(1,#self.accounts+1)==self.accounts.."/", "invalid_verification_url")
    d.expires_at=os.time()+(tonumber(d.expires_in) or 240)
    d.interval=math.max(5,tonumber(d.interval) or 5)
    return d
end
function Client:startRegistration()
    local d,status=self:oauth('/oauth/v1/app/registration',{action='begin',archetype='PersonalAgent',auth_method='client_secret',request_user_info='open_id tenant_brand'})
    assert(status==200 and not d.error and d.device_code and d.user_code,'application_registration_failed')
    return {kind='registration',device_code=d.device_code,
        verification_uri_complete=self.api..'/page/cli?user_code='..C.encode(d.user_code),
        expires_at=os.time()+(tonumber(d.expire_in or d.expires_in) or 600),interval=math.max(5,tonumber(d.interval) or 5)}
end
function Client:pollRegistration(flow)
    assert(os.time()<flow.expires_at,'authorization_expired')
    local d,status=self:oauth('/oauth/v1/app/registration',{action='poll',device_code=flow.device_code})
    local brand=d.user_info and d.user_info.tenant_brand
    assert(not brand or brand=='feishu','registration_requires_feishu_account')
    if d.error=='authorization_pending' then return 'pending' end
    if d.error=='slow_down' then return 'slow_down' end
    assert(status==200 and not d.error,'application_registration_denied_or_expired')
    if not d.client_id or not d.client_secret then return 'pending' end
    self.config={app_id=C.id(d.client_id),app_secret=d.client_secret,brand='feishu'}
    self.save(self.config)
    return 'complete'
end
function Client:storeToken(d)
    assert(type(d.access_token)=="string" and tonumber(d.expires_in), "invalid_token_response")
    assert(not d.token_type or d.token_type:lower()=="bearer", "unsupported_token_type")
    self.config.access_token=d.access_token
    self.config.refresh_token=d.refresh_token or self.config.refresh_token
    self.config.expires_at=os.time()+tonumber(d.expires_in)
    self.save(self.config)
end
function Client:pollLogin(flow)
    assert(os.time()<flow.expires_at, "authorization_expired")
    local d,status=self:oauth("/oauth/v3/token", {client_id=self.config.app_id,client_secret=self.config.app_secret,
        grant_type="urn:ietf:params:oauth:grant-type:device_code",device_code=flow.device_code})
    if d.error=="authorization_pending" then return "pending" end
    if d.error=="slow_down" then return "slow_down" end
    assert(status==200 and not d.error and (not d.code or d.code==0), "authorization_denied_or_expired")
    self.config.account_id=nil
    self:storeToken(d)
    return "complete"
end
function Client:refresh()
    assert(self.config.refresh_token, "login_required")
    local d,status=self:oauth("/oauth/v3/token", {client_id=self.config.app_id,client_secret=self.config.app_secret,
        grant_type="refresh_token",refresh_token=self.config.refresh_token})
    assert(status==200 and not d.error and (not d.code or d.code==0), "login_required")
    self:storeToken(d)
end
function Client:request(method, path, body, binary)
    local stage=path:find('/medias/') and 'image' or path:find('/blocks') and 'body'
        or path:find('/wiki/') and 'wiki' or path:find('/search/') and 'list'
        or path:find('/user_info') and 'identity' or 'document'
    if not self.config.access_token or (self.config.expires_at or 0)<=os.time()+60 then self:refresh() end
    for attempt=1,3 do
        local status,raw,headers=self.transport(self.api..path,method,
            {authorization="Bearer "..self.config.access_token,["content-type"]="application/json"},body and json.encode(body))
        if status==401 and attempt==1 then self:refresh()
        elseif status==429 or status>=500 then
            if attempt==3 then error("rate_limited_or_service_unavailable",0) end
            self.sleep(math.min(30,math.max(1,tonumber(headers["retry-after"]) or 2^attempt)))
        else
            if status<200 or status>=300 then
                local ok,d=pcall(json.decode,raw)
                local code=ok and type(d)=='table' and tonumber(d.code) or 0
                error('feishu_api:'..stage..':'..status..':'..tostring(code or 0),0)
            end
            if binary then return raw,headers end
            local ok,d=pcall(json.decode,raw)
            assert(ok and type(d)=="table", "api_invalid_response")
            if d.code==99991663 or d.code==99991668 then
                if attempt~=1 then error("login_required",0) end
                self:refresh()
            else
                if d.code~=0 then error('feishu_api:'..stage..':'..status..':'..tostring(tonumber(d.code) or 0),0) end
                return d.data
            end
        end
    end
    error("request_failed",0)
end
function Client:identity()
    local d=self:request("GET","/open-apis/authen/v1/user_info")
    self.config.account_id=C.id(d.open_id)
    self.save(self.config)
    return d.open_id
end
function Client:recent(page_token)
    local filter={doc_types={"DOCX"},sort_type="OPEN_TIME",open_time={start=0}}
    local body={query="",page_size=20,doc_filter=filter,wiki_filter=filter}
    if page_token then body.page_token=page_token end
    local d=self:request("POST","/open-apis/search/v2/doc_wiki/search",body)
    local items={}
    for _,r in ipairs(d.res_units or {}) do
        local m=r.result_meta or {}
        if m.token and m.url and (tonumber(m.last_open_time) or 0)>0 then
            items[#items+1]={token=C.id(m.token),entity_type=r.entity_type,url=m.url,
                title=(r.title_highlighted or "飞书文档"):gsub("<[^>]+>",""),last_open_time=m.last_open_time,update_time=m.update_time}
        end
    end
    return {items=items,has_more=d.has_more,page_token=d.page_token}
end
function Client:resolve(item)
    if item.entity_type~="WIKI" then return C.id(item.token) end
    local d=self:request("GET","/open-apis/wiki/v2/spaces/get_node?token="..C.encode(C.id(item.token)))
    assert(d.node and d.node.obj_type=="docx", "unsupported_document_type")
    return C.id(d.node.obj_token)
end
function Client:document(id)
    return self:request("GET","/open-apis/docx/v1/documents/"..C.id(id)).document
end
function Client:blocks(id, revision, progress)
    local items,seen,cursor={},{}
    repeat
        -- Explicit numeric revisions can enter the history permission path even
        -- when metadata just reported that revision. Latest is readable with view
        -- permission; Store checks metadata before/after all pages for consistency.
        local path="/open-apis/docx/v1/documents/"..C.id(id).."/blocks?page_size=500&document_revision_id=-1"
        if cursor then path=path.."&page_token="..C.encode(cursor) end
        local d=self:request("GET",path)
        for _,b in ipairs(d.items or {}) do items[#items+1]=b end
        if progress then progress(#items) end
        assert(#items<=20000, "document_too_large")
        if not d.has_more then return items end
        cursor=d.page_token
        assert(type(cursor)=="string" and cursor~="" and not seen[cursor], "invalid_pagination")
        seen[cursor]=true
    until false
end
function Client:media(token)
    -- Reader image display uses the same authenticated preview endpoint as the
    -- official larksuite/cli docs +media-preview (source-file preview type 16).
    -- Export/download has separate permission semantics. Preview denial remains
    -- an error: never use an unauthenticated URL or weaken TLS as a fallback.
    return self:request("GET","/open-apis/drive/v1/medias/"..C.id(token).."/preview_download?preview_type=16",nil,true)
end
return Client
