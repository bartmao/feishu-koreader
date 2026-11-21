local M = {}
function M.id(s)
    assert(type(s) == "string" and s:match("^[A-Za-z0-9_-]+$") and #s < 200, "invalid_id")
    return s
end
function M.escape(s)
    return (tostring(s or ""):gsub("[%z\001-\008\011\012\014-\031]", ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"):gsub("'", "&apos;"))
end
function M.encode(s)
    return (tostring(s):gsub("([^%w%-%._~])", function(c) return string.format("%%%02X", c:byte()) end))
end
function M.form(t)
    local a = {}
    for k,v in pairs(t) do a[#a+1] = M.encode(k) .. "=" .. M.encode(v) end
    table.sort(a)
    return table.concat(a, "&")
end
function M.url(s)
    if type(s) == "string" and (s:match("^https://[^%s<>]+$") or s:match("^http://[^%s<>]+$")) then return s end
end
function M.source(s)
    local host, kind, token = tostring(s):match("^https://([%w%.%-]+)/(docx)/([%w]+)")
    if not host then host, kind, token = tostring(s):match("^https://([%w%.%-]+)/(wiki)/([%w]+)") end
    assert(host and (host:match("%.feishu%.cn$") or host:match("%.larkoffice%.com$") or host:match("%.larksuite%.com$")), "unsupported_document_url")
    return { token=M.id(token), entity_type=kind == "wiki" and "WIKI" or "DOC", url="https://"..host.."/"..kind.."/"..token }
end
return M
