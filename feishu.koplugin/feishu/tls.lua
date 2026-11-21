-- Secure LuaSocket connector for the LuaSec 1.3.2 shipped in KOReader 2026.07.1.
-- Only the transport module may construct endpoints; redirects are disabled.
local T={}
function T.match(host,pattern)
    if type(pattern)~='string' or pattern:find('%z') then return false end
    host,pattern=host:lower(),pattern:lower()
    if pattern:sub(1,2)=='*.' then
        local suffix=host:match('^[^.]+%.(.+)$')
        return suffix==pattern:sub(3) and pattern:sub(3):find('%.')~=nil
    end
    return host==pattern
end
function T.verify(cert,host)
    if not cert then return false end
    local san=(cert:extensions() or {})['2.5.29.17']
    if san then
        for _,name in ipairs(san.dNSName or {}) do if T.match(host,name) then return true end end
        return false -- A SAN must take precedence over the legacy common name.
    end
    for _,entry in ipairs(cert:subject() or {}) do
        if entry.name=='commonName' and T.match(host,entry.value) then return true end
    end
    return false
end
function T.factory(expected_host,cafile)
    return function()
        local socket=require('socket')
        local ssl=require('ssl')
        local conn={sock=assert(socket.tcp()),timeout=10}
        function conn:settimeout(value) self.timeout=value; return self.sock:settimeout(value) end
        function conn:connect(host,port)
            if host~=expected_host or tonumber(port)~=443 then self:close(); return nil,'untrusted_tls_host' end
            local ok,err=self.sock:connect(host,port)
            if not ok then self:close(); return nil,err end
            local wrapped,wrap_err=ssl.wrap(self.sock,{mode='client',protocol='tlsv1_2',verify='peer',options='all',cafile=cafile})
            if not wrapped then self:close(); return nil,wrap_err end
            self.sock=wrapped
            self.sock:settimeout(self.timeout)
            self.sock:sni(host)
            local handshake,handshake_err=self.sock:dohandshake()
            if not handshake then self:close(); return nil,handshake_err end
            local valid,matched=pcall(T.verify,self.sock:getpeercertificate(),host)
            if not valid or not matched then self:close(); return nil,'tls_hostname_mismatch' end
            return 1
        end
        function conn:send(...) return self.sock:send(...) end
        function conn:receive(...) return self.sock:receive(...) end
        function conn:close() return self.sock:close() end
        function conn:getfd() return self.sock:getfd() end
        function conn:dirty() return self.sock:dirty() end
        return conn
    end
end
return T
