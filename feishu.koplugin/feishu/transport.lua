local M = {}
function M.request(url, method, headers, body, limit)
    local host = url:match("^https://([^/]+)/")
    assert(host == "open.feishu.cn" or host == "accounts.feishu.cn" or host == "open.larksuite.com" or host == "accounts.larksuite.com", "untrusted_endpoint")
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socketutil = require("socketutil")
    local module_path=debug.getinfo(1,'S').source:sub(2):match('^(.*)/[^/]+$')
    assert(module_path,'plugin_path_missing')
    local connector=require('feishu/tls').factory(host,module_path..'/../certs/cacert.pem')
    local chunks, bytes = {}, 0
    limit = limit or 16*1024*1024
    headers = headers or {}
    if body then headers["content-length"] = tostring(#body) end
    socketutil:set_timeout(10, 40)
    headers.host=host
    local started=os.time()
    -- LuaSocket's HTTP parser runs over our mandatory TLS connector. An https:
    -- scheme here would delegate back to the old, unpatched ssl.https module.
    local ok, result, status, response_headers = pcall(http.request, {
        url='http://'..host..':443'..url:sub(#('https://'..host)+1),
        create=connector, method=method, headers=headers, redirect=false,
        source=body and ltn12.source.string(body),
        sink=function(chunk, err)
            if chunk then
                if os.time()-started>40 then return nil,'response_timeout' end
                bytes=bytes+#chunk
                if bytes>limit then return nil, "response_too_large" end
                chunks[#chunks+1]=chunk
            end
            if err then return nil, err end
            return 1
        end,
    })
    socketutil:reset_timeout()
    assert(ok and result, "network_or_tls_error")
    status=tonumber(status)
    assert(status, "invalid_http_status")
    -- Never forward a user's Authorization header to a redirect destination.
    assert(status<300 or status>=400, "redirect_not_supported")
    return status, table.concat(chunks), response_headers or {}
end
return M
