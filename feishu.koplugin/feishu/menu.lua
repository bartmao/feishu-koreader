local M={}
function M.place(order)
    for _,items in pairs(order) do
        if type(items)=='table' then
            for i=#items,1,-1 do
                if items[i]=='feishu' then table.remove(items,i) end
            end
        end
    end
    local tools=order.tools
    if not tools then return end
    for i,id in ipairs(tools) do
        if id=='weread' then table.insert(tools,i+1,'feishu'); return end
    end
    -- Explicit order keeps the two plugins adjacent; absent plugins are omitted by KOReader.
    tools[#tools+1]='weread'
    tools[#tools+1]='feishu'
end
return M
