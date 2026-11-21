local C = require("feishu/common")
local E = {}
local function xml(body) return '<?xml version="1.0" encoding="UTF-8"?>\n'..body end
local function page(title,body)
    return xml('<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN"><head><title>'..C.escape(title)..'</title><link rel="stylesheet" type="text/css" href="style.css"/></head><body>'..body..'</body></html>')
end
function E.inline(elements, plain)
    local out={}
    for _,e in ipairs(elements or {}) do
        local r=e.text_run
        local s
        if r then s=C.escape(r.content)
        elseif e.equation then s=C.escape(e.equation.content)
        elseif e.mention_user then s='[提及用户]'
        elseif e.mention_doc then s=C.escape(e.mention_doc.title or '[引用文档]')
        else s='[未支持的行内内容]' end
        if not plain then
            local style=(r or e.mention_doc or {}).text_element_style or {}
            if style.inline_code then s='<code>'..s..'</code>' end
            if style.bold then s='<strong>'..s..'</strong>' end
            if style.italic then s='<em>'..s..'</em>' end
            if style.strikethrough then s='<del>'..s..'</del>' end
            local link=style.link and C.url(style.link.url)
            if link then s='<a href="'..C.escape(link)..'">'..s..'</a>' end
        end
        out[#out+1]=s
    end
    local text=table.concat(out)
    if plain then return text end
    return (text:gsub('\n','<br/>'))
end
function E.build(doc, blocks, source, get_media, emit)
    C.id(doc.document_id)
    local index, images, warnings, active={},{},{},{}
    for _,b in ipairs(blocks) do
        assert(not index[b.block_id], 'duplicate_block')
        index[C.id(b.block_id)]=b
    end
    local root=assert(index[doc.document_id], 'missing_root_block')
    local ordered_seq={}
    for _,parent in pairs(index) do
        local number=0
        for _,id in ipairs(parent.children or {}) do
            local b=index[id]
            if b and b.ordered then number=tonumber(b.ordered.sequence) or number+1; ordered_seq[id]=number
            else number=0 end
        end
    end
    local media_size=0
    local function warn(b)
        warnings[#warnings+1]={block_id=b.block_id,block_type=b.block_type}
        return '<p class="unsupported">[此内容请在飞书查看] <a href="'..C.escape(source..'#'..b.block_id)..'">打开原文</a></p>'
    end
    local render
    local function children(b, depth)
        local out={}
        for _,id in ipairs(b.children or {}) do out[#out+1]=render(id,depth+1) end
        return table.concat(out,'\n')
    end
    render=function(id,depth)
        assert(depth<64 and not active[id], 'invalid_block_tree')
        local b=assert(index[id], 'missing_child_block')
        active[id]=true
        local body,attrs='', ' id="b-'..C.escape(id)..'"'
        local h
        for n=1,9 do if b['heading'..n] then h=n; break end end
        if h then
            local tag='h'..math.min(h,6)
            body='<'..tag..attrs..'>'..E.inline(b['heading'..h].elements)..'</'..tag..'>'..children(b,depth)
        elseif b.text then body='<p'..attrs..'>'..E.inline(b.text.elements)..'</p>'..children(b,depth)
        elseif b.bullet or b.ordered then
            local field=b.bullet or b.ordered
            local tag=b.bullet and 'ul' or 'ol'
            local start=ordered_seq[id] or tonumber(field.sequence)
            body='<'..tag..(tag=='ol' and start and ' start="'..math.floor(start)..'"' or '')..'><li'..attrs..'>'..E.inline(field.elements)..children(b,depth)..'</li></'..tag..'>'
        elseif b.code then body='<pre'..attrs..'><code>'..E.inline(b.code.elements,true)..'</code></pre>'
        elseif b.quote then body='<blockquote'..attrs..'>'..E.inline(b.quote.elements)..children(b,depth)..'</blockquote>'
        elseif b.todo then body='<p'..attrs..'>'..(b.todo.style and b.todo.style.done and '☑ ' or '☐ ')..E.inline(b.todo.elements)..'</p>'..children(b,depth)
        elseif b.divider then body='<hr'..attrs..'/>'
        elseif b.image then
            local token=C.id(b.image.token)
            if not images[token] then
                local data=assert(get_media(token), 'image_download_failed')
                local ext,mt
                if data:sub(1,8)=='\137PNG\r\n\26\n' then ext,mt='png','image/png'
                elseif data:sub(1,3)=='\255\216\255' then ext,mt='jpg','image/jpeg'
                elseif data:sub(1,3)=='GIF' then ext,mt='gif','image/gif'
                else error('unsupported_image_format',0) end
                media_size=media_size+#data
                assert(media_size<=100*1024*1024, 'book_media_too_large')
                local asset={href='images/'..token..'.'..ext,media_type=mt}
                emit('OEBPS/'..asset.href,data)
                images[token]=asset
            end
            body='<figure'..attrs..'><img alt="飞书文档图片" src="'..images[token].href..'"/></figure>'
        elseif b.table then
            local p=b.table.property or {}
            local rows,cols=tonumber(p.row_size),tonumber(p.column_size)
            local cells=b.table.cells or b.children or {}
            assert(rows and cols and rows*cols<=20000, 'invalid_table')
            local parts={'<table'..attrs..'>'}
            local covered={}
            for r=1,rows do
                parts[#parts+1]='<tr>'
                for col=1,cols do
                    local i=(r-1)*cols+col
                    if not covered[i] then
                        local merge=(p.merge_info or {})[i] or {}
                        local rs,cs=math.max(1,merge.row_span or 1),math.max(1,merge.col_span or 1)
                        for rr=r,r+rs-1 do for cc=col,col+cs-1 do covered[(rr-1)*cols+cc]=true end end
                        parts[#parts+1]='<td rowspan="'..rs..'" colspan="'..cs..'">'..render(assert(cells[i],'missing_table_cell'),depth+1)..'</td>'
                    end
                end
                parts[#parts+1]='</tr>'
            end
            parts[#parts+1]='</table>'; body=table.concat(parts)
        elseif b.table_cell or b.grid or b.grid_column or b.callout or b.quote_container then
            body='<div'..attrs..'>'..children(b,depth)..'</div>'
        else body='<div'..attrs..'>'..warn(b)..children(b,depth)..'</div>' end
        active[id]=nil
        return body
    end
    emit('mimetype','application/epub+zip',true)
    emit('META-INF/container.xml',xml('<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/package.opf" media-type="application/oebps-package+xml"/></rootfiles></container>'))
    local sections,section={},nil
    for _,id in ipairs(root.children or {}) do
        local b=assert(index[id],'missing_child_block')
        if not section or b.heading1 or b.heading2 then
            section={id='chapter-'..(#sections+1),title=(b.heading1 or b.heading2) and E.inline((b.heading1 or b.heading2).elements,true) or C.escape(doc.title),parts={}}
            sections[#sections+1]=section
        end
        section.parts[#section.parts+1]=render(id,0)
    end
    if #sections==0 then sections={{id='chapter-1',title=C.escape(doc.title),parts={'<p>空文档</p>'}}} end
    local nav,manifest,spine={},{},{}
    for _,s in ipairs(sections) do
        emit('OEBPS/'..s.id..'.xhtml',page(doc.title,table.concat(s.parts,'\n')))
        nav[#nav+1]='<li><a href="'..s.id..'.xhtml">'..s.title..'</a></li>'
        manifest[#manifest+1]='<item id="'..s.id..'" href="'..s.id..'.xhtml" media-type="application/xhtml+xml"/>'
        spine[#spine+1]='<itemref idref="'..s.id..'"/>'
    end
    local image_keys={}; for k in pairs(images) do image_keys[#image_keys+1]=k end; table.sort(image_keys)
    for i,k in ipairs(image_keys) do local a=images[k]; manifest[#manifest+1]='<item id="img-'..i..'" href="'..a.href..'" media-type="'..a.media_type..'"/>' end
    emit('OEBPS/nav.xhtml',page('目录','<nav epub:type="toc"><h1>目录</h1><ol>'..table.concat(nav)..'</ol></nav>'))
    emit('OEBPS/style.css','body{line-height:1.5} img{max-width:100%;height:auto} pre{white-space:pre-wrap;word-wrap:break-word} table{border-collapse:collapse;font-size:0.85em} td{border:1px solid;padding:0.3em;vertical-align:top} blockquote{margin-left:1em;border-left:2px solid;padding-left:0.6em} .unsupported{font-style:italic} h1,h2{page-break-before:auto}')
    emit('OEBPS/package.opf',xml('<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="bookid">feishu-'..doc.document_id..'</dc:identifier><dc:title>'..C.escape(doc.title)..'</dc:title><dc:language>zh-CN</dc:language><dc:source>'..C.escape(source)..'</dc:source><meta property="dcterms:modified">'..os.date('!%Y-%m-%dT%H:%M:%SZ')..'</meta></metadata><manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="css" href="style.css" media-type="text/css"/>'..table.concat(manifest)..'</manifest><spine>'..table.concat(spine)..'</spine></package>'))
    return {warnings=warnings,sections=#sections,media_bytes=media_size}
end
return E
