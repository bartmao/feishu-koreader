local E={}
function E.message(value)
    local raw=tostring(value or 'unknown_error')
    local stage,status,code=raw:match('feishu_api:([%w_]+):(%d+):(%d+)')
    if stage then
        local names={image='图片读取',body='正文读取',wiki='知识库解析',list='最近访问',identity='用户身份',document='文档信息'}
        local detail=code=='0' and '未返回飞书错误码' or ('飞书代码 '..code)
        local text=(names[stage] or stage)..'失败（HTTP '..status..'，'..detail..'）。'
        if status=='403' then
            text=text..'\n飞书拒绝了此操作。请检查应用授权及该文档的访问/下载权限。'
            if stage=='image' then text=text..'图片预览接口也拒绝了访问，本次未保存新版。' end
        elseif status=='401' or code=='99991663' or code=='99991668' then
            text=text..'\n授权可能已失效，请重新扫码登录。'
        else text=text..'\n请保留错误码以便排查。' end
        return text..'\n已有 EPUB 保留。'
    end
    local key=raw:match('([%w_]+)$') or 'unknown_error'
    if key=='document_changed_retry' then
        return '下载期间文档有更新，请重新下载。\n本次未替换旧版 EPUB。'
    end
    if key=='login_required' or key=='authorization_denied_or_expired' then
        return '授权已失效或未完成，请重新扫码登录。\n已有 EPUB 保留。'
    end
    return '飞书操作失败：'..key..'\n已有 EPUB 保留。'
end
return E
