local json=require('json')
local C=require('feishu/common')
local Store={}; Store.__index=Store
local function private(path,mode)
    local ok,ffi=pcall(require,'ffi')
    if ok then pcall(function() require('ffi/posix_h'); ffi.C.chmod(path,mode) end) end
end
local function read(path)
    local f=io.open(path,'rb'); if not f then return {} end
    local s=f:read('*a'); f:close()
    local ok,t=pcall(json.decode,s)
    assert(ok and type(t)=='table','local_metadata_corrupt')
    return t
end
local function write(path,t)
    local f=assert(io.open(path..'.tmp','wb'),'local_write_failed')
    private(path..'.tmp',384) -- 0600 where the filesystem supports Unix permissions.
    local ok=f:write(json.encode(t)); local closed=f:close()
    assert(ok and closed,'local_write_failed')
    assert(os.rename(path..'.tmp',path),'local_commit_failed')
end
function Store.new(root)
    require('util').makePath(root)
    private(root,448) -- 0700
    return setmetatable({root=root},Store)
end
function Store:config() return read(self.root..'/credentials.json') end
function Store:saveConfig(t) write(self.root..'/credentials.json',t) end
function Store:progress(text) write(self.root..'/progress.json',{text=text}) end
function Store:readProgress() return read(self.root..'/progress.json').text end
function Store:account(config)
    assert(config.account_id,'login_required')
    return self.root..'/'..C.id(config.app_id)..'/'..C.id(config.account_id)
end
function Store:books(config) return read(self:account(config)..'/library.json') end
function Store:download(client,item,progress)
    progress=progress or function() end
    local config=client.config
    local root=self:account(config)
    require('util').makePath(root)
    progress('解析文档链接…')
    local id=client:resolve(item)
    progress('读取文档信息…')
    local doc=client:document(id)
    assert(doc and doc.document_id==id and doc.revision_id,'invalid_document_metadata')
    progress('下载正文…')
    local blocks=client:blocks(id,doc.revision_id,function(count)
        progress('下载正文：已获取 '..count..' 个内容块')
    end)
    progress('检查文档版本…')
    local after=client:document(id)
    assert(after.revision_id==doc.revision_id,'document_changed_retry')
    local media_total,media_done,media_bytes,seen=0,0,0,{}
    for _,block in ipairs(blocks) do
        local token=block.image and block.image.token
        if token and not seen[token] then seen[token]=true; media_total=media_total+1 end
    end
    local base=root..'/'..id..'-r'..tostring(doc.revision_id)..'-'..os.time()
    -- Never overwrite an EPUB that KOReader may still have open.
    local n=0
    while true do
        local existing=io.open(base..'.epub','rb')
        if not existing then break end
        existing:close(); n=n+1; base=base..'-'..n
    end
    local tmp=base..'.part'
    local writer=require('ffi/archiver').Writer:new{}
    assert(writer:open(tmp,'epub'),'archive_open_failed')
    local ok,result=pcall(function()
        progress('转换正文并生成 EPUB…')
        return require('feishu/epub').build(doc,blocks,item.url,function(token)
            progress('下载图片：'..(media_done+1)..' / '..media_total..'（已完成 '..media_done..'）')
            local data=client:media(token)
            media_done=media_done+1; media_bytes=media_bytes+#data
            progress(string.format('图片：%d / %d，已下载 %.1f MiB',media_done,media_total,media_bytes/1048576))
            return data
        end,
            function(path,data,stored)
                assert(writer:setZipCompression(stored and 'store' or 'deflate'),'archive_compression_failed')
                assert(writer:addFileFromMemory(path,data,os.time()),'archive_write_failed')
            end)
    end)
    writer:close()
    if not ok then os.remove(tmp); error(result,0) end
    -- Re-open and enumerate archive entries before publishing the new file.
    progress('校验 EPUB 文件…')
    local reader=require('ffi/archiver').Reader:new{}
    assert(reader:open(tmp),'archive_validation_failed')
    local found={}
    for entry in reader:iterate() do
        if reader.extractToMemory then
            if not reader:extractToMemory(entry.path) then break end
        end
        found[entry.path]=true
    end
    local valid=not reader.err and found['mimetype'] and found['META-INF/container.xml'] and found['OEBPS/package.opf'] and found['OEBPS/nav.xhtml']
    reader:close()
    if not valid then os.remove(tmp); error('archive_validation_failed',0) end
    progress('保存书架记录…')
    assert(os.rename(tmp,base..'.epub'),'epub_commit_failed')
    local books=self:books(config)
    local previous=books[id]
    books[id]={document_id=id,title=doc.title,source=item,path=base..'.epub',revision=doc.revision_id,
        downloaded_at=os.time(),warnings=result.warnings,previous_path=previous and previous.path}
    write(root..'/library.json',books)
    return books[id]
end
return Store
