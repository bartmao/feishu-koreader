"""Run production Lua modules with injected network/archive adapters, no credentials."""
import base64
import json
from pathlib import Path
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile

from lupa import LuaRuntime, lua_type

ROOT = Path(__file__).resolve().parents[1]
PNG = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j6ioAAAAASUVORK5CYII=')


class Harness:
    def __init__(self):
        self.lua = LuaRuntime(encoding=None, unpack_returned_tuples=True)
        self.lua.execute(b'package.path = "feishu.koplugin/?.lua;" .. package.path')
        self.lua.globals()[b'pydecode'] = lambda s: self.to_lua(json.loads(s))
        self.lua.globals()[b'pyencode'] = lambda t: json.dumps(self.from_lua(t), ensure_ascii=False).encode()
        self.lua.execute(b'package.preload.json=function() return {decode=pydecode,encode=pyencode} end')
        self.lua.globals()[b'pymkdir'] = lambda s: Path(s.decode()).mkdir(parents=True, exist_ok=True)
        self.lua.execute(b'package.preload.util=function() return {makePath=pymkdir} end')
        self.lua.globals()[b'pyb64'] = lambda s: base64.b64encode(s)
        self.lua.execute(b'package.preload.mime=function() return {b64=pyb64} end')
        self.archives = {}
        self.lua.globals()[b'zipopen'] = self.zipopen
        self.lua.globals()[b'zipadd'] = self.zipadd
        self.lua.globals()[b'zipclose'] = self.zipclose
        self.lua.globals()[b'ziplist'] = self.ziplist
        self.lua.execute(b'''
            package.preload['ffi/archiver']=function()
                local W={}; W.__index=W
                function W:new() return setmetatable({},self) end
                function W:open(p) self.p=p; return zipopen(p) end
                function W:setZipCompression(m) self.m=m; return true end
                function W:addFileFromMemory(p,s) return zipadd(self.p,p,s,self.m) end
                function W:close() zipclose(self.p) end
                local R={}; R.__index=R
                function R:new() return setmetatable({},self) end
                function R:open(p) self.entries=ziplist(p); return self.entries~=nil end
                function R:iterate() local i=0; return function() i=i+1; return self.entries[i] end end
                function R:close() end
                return {Writer=W,Reader=R}
            end
        ''')

    def zipopen(self, p):
        self.archives[p] = zipfile.ZipFile(p.decode(), 'w')
        return True

    def zipadd(self, p, name, data, method):
        self.archives[p].writestr(name.decode(), data,
            compress_type=zipfile.ZIP_STORED if method == b'store' else zipfile.ZIP_DEFLATED)
        return True

    def zipclose(self, p):
        self.archives.pop(p).close()

    def ziplist(self, p):
        with zipfile.ZipFile(p.decode()) as z:
            assert z.testzip() is None
            return self.to_lua([{'path': x} for x in z.namelist()])

    def to_lua(self, value):
        if isinstance(value, dict):
            return self.lua.table_from({k.encode() if isinstance(k, str) else k: self.to_lua(v) for k, v in value.items()})
        if isinstance(value, list):
            return self.lua.table_from([self.to_lua(v) for v in value])
        if isinstance(value, str):
            return value.encode()
        return value

    def from_lua(self, value):
        if lua_type(value) == 'table':
            keys = list(value.keys())
            if keys and all(isinstance(k, int) for k in keys):
                return [self.from_lua(value[i]) for i in range(1, len(keys) + 1)]
            return {self.from_lua(k): self.from_lua(v) for k, v in value.items()}
        if isinstance(value, bytes):
            return value.decode()
        return value

    def module(self, name):
        result = self.lua.eval(b'require')(name.encode())
        return result[0] if isinstance(result, tuple) else result

    def client(self, responses, config=None):
        self.requests = []
        self.sleeps = []
        self.saved = []
        def request(url, method, headers, body=None):
            self.requests.append((url, method, self.from_lua(headers), body))
            status, data = responses.pop(0)
            if not isinstance(data, bytes):
                data = json.dumps(data).encode()
            return status, data, self.to_lua({})
        config = config or {'app_id': 'cli_test', 'app_secret': 'secret_fixture', 'access_token': 'fixture', 'expires_at': 9999999999, 'account_id': 'ou_test'}
        return self.module('feishu/client')[b'new'](self.to_lua(config), lambda c: self.saved.append(self.from_lua(c)), request, self.sleeps.append)


def text(s):
    return {'elements': [{'text_run': {'content': s}}]}


def fixture():
    return [
        {'block_id': 'doc1', 'children': ['h1','p1','o1','o2','code1','grid1','table1','img1','unsupported']},
        {'block_id': 'h1', 'heading1': text('中文 & 标题')},
        {'block_id': 'p1', 'text': text('<script>不可执行</script>')},
        {'block_id': 'o1', 'ordered': text('第一项')},
        {'block_id': 'o2', 'ordered': text('第二项')},
        {'block_id': 'code1', 'code': text('a = 1\nb = 2')},
        {'block_id': 'grid1', 'grid': {}, 'children': ['column1']},
        {'block_id': 'column1', 'grid_column': {}, 'children': ['nested']},
        {'block_id': 'nested', 'bullet': text('嵌套段落')},
        {'block_id': 'table1', 'table': {'property': {'row_size': 1, 'column_size': 2}, 'cells': ['cell1','cell2']}},
        {'block_id': 'cell1', 'table_cell': {}, 'children': ['t1']},
        {'block_id': 'cell2', 'table_cell': {}, 'children': ['t2']},
        {'block_id': 't1', 'text': text('表格 A')},
        {'block_id': 't2', 'text': text('表格 B')},
        {'block_id': 'img1', 'image': {'token': 'imgToken'}},
        {'block_id': 'unsupported', 'block_type': 43, 'whiteboard': {'token': 'boardToken'}},
    ]


class Tests(unittest.TestCase):
    def setUp(self): self.h = Harness()

    def test_all_lua_parses(self):
        for path in (ROOT/'feishu.koplugin').rglob('*.lua'):
            result = self.h.lua.eval(b'loadfile')(str(path).encode())
            self.assertFalse(isinstance(result, tuple), path)

    def test_recent_and_wiki_use_official_endpoints(self):
        client = self.h.client([(200, {'code': 0, 'data': {'res_units': [{'entity_type': 'WIKI', 'title_highlighted': '<em>标题</em>', 'result_meta': {'token': 'wiki1', 'url': 'https://a.feishu.cn/wiki/wiki1', 'last_open_time': 123}}], 'has_more': True, 'page_token': 'next'}}), (200, {'code': 0, 'data': {'node': {'obj_type': 'docx', 'obj_token': 'doc1'}}})])
        page=client[b'recent'](client, b'cursor')
        self.assertEqual(page[b'items'][1][b'title'], '标题'.encode())
        self.assertEqual(client[b'resolve'](client,page[b'items'][1]), b'doc1')
        body=json.loads(self.h.requests[0][3])
        self.assertEqual(body['doc_filter']['sort_type'],'OPEN_TIME')
        self.assertEqual(body['page_token'],'cursor')

    def test_pagination_reads_latest_without_history_permission(self):
        client=self.h.client([(200,{'code':0,'data':{'items':[{'block_id':'a'}],'has_more':True,'page_token':'next'}}),(200,{'code':0,'data':{'items':[{'block_id':'b'}],'has_more':False}})])
        self.assertEqual(len(client[b'blocks'](client,b'doc1',8)),2)
        self.assertTrue(all(b'document_revision_id=-1' in req[0] for req in self.h.requests))
        self.assertIn(b'page_token=next',self.h.requests[1][0])

    def test_repeated_pagination_rejected(self):
        response=(200,{'code':0,'data':{'items':[],'has_more':True,'page_token':'same'}})
        client=self.h.client([response,response])
        with self.assertRaisesRegex(Exception,'invalid_pagination'): client[b'blocks'](client,b'doc1',1)

    def test_retry_refresh_and_rotation(self):
        client=self.h.client([(401,{}),(200,{'access_token':'new_fixture','refresh_token':'rotated_fixture','expires_in':7200}),(200,{'code':0,'data':{'res_units':[]}})])
        client[b'config'][b'refresh_token']=b'old_fixture'
        client[b'recent'](client)
        self.assertEqual(client[b'config'][b'refresh_token'],b'rotated_fixture')
        self.assertEqual(self.h.requests[-1][2]['authorization'],'Bearer new_fixture')

    def test_rate_limit_has_bounded_backoff(self):
        client=self.h.client([(429,{}),(503,{}),(200,{'code':0,'data':{'res_units':[]}})])
        client[b'recent'](client)
        self.assertEqual(self.h.sleeps,[2,4])

    def test_device_flow_pending_slowdown_and_completion(self):
        client=self.h.client([(200,{'device_code':'fixture','verification_uri_complete':'https://accounts.feishu.cn/oauth/v1/device/verify?fixture=1','expires_in':240,'interval':5}), (400,{'error':'authorization_pending'}),(400,{'error':'slow_down'}),(200,{'access_token':'new_fixture','refresh_token':'refresh_fixture','expires_in':7200})])
        flow=client[b'startLogin'](client)
        self.assertEqual(client[b'pollLogin'](client,flow),b'pending')
        self.assertEqual(client[b'pollLogin'](client,flow),b'slow_down')
        self.assertEqual(client[b'pollLogin'](client,flow),b'complete')
        self.assertIsNone(client[b'config'][b'account_id'])
        self.assertEqual(self.h.requests[0][0],b'https://accounts.feishu.cn/oauth/v1/device_authorization')

    def test_invalid_token_does_not_overwrite_config(self):
        client=self.h.client([(400,{'error':'invalid_grant'})])
        client[b'config'][b'refresh_token']=b'old_fixture'
        with self.assertRaisesRegex(Exception,'login_required'): client[b'refresh'](client)
        self.assertEqual(client[b'config'][b'access_token'],b'fixture')
        self.assertEqual(self.h.saved,[])

    def test_registration_creates_only_per_user_credentials(self):
        client=self.h.client([(200,{'device_code':'fixture','user_code':'abc123','expire_in':600}),(200,{'error':'authorization_pending'}),(200,{'client_id':'cli_personal','client_secret':'personal_fixture','user_info':{'tenant_brand':'feishu'}})])
        flow=client[b'startRegistration'](client)
        self.assertEqual(flow[b'kind'],b'registration')
        self.assertEqual(client[b'pollRegistration'](client,flow),b'pending')
        self.assertEqual(client[b'pollRegistration'](client,flow),b'complete')
        self.assertEqual(self.h.saved[-1]['app_id'],'cli_personal')
        self.assertNotIn('access_token',self.h.saved[-1])

    def test_transport_verifies_tls_and_disallows_redirect(self):
        self.h.lua.execute(b'''
            package.preload.ltn12=function() return {source={string=function(x) return x end}} end
            package.preload.socketutil=function() return {set_timeout=function() end,reset_timeout=function() end} end
            package.preload['socket.http']=function() return {request=function(req)
                assert(type(req.create)=='function' and req.redirect==false and req.headers.host=='open.feishu.cn')
                req.sink('content')
                return 1,302,{location='https://evil.example/'}
            end} end
        ''')
        transport=self.h.module('feishu/transport')[b'request']
        with self.assertRaisesRegex(Exception,'redirect_not_supported'):
            transport(b'https://open.feishu.cn/test',b'GET',self.h.to_lua({}))
        with self.assertRaisesRegex(Exception,'untrusted_endpoint'):
            transport(b'https://evil.example/test',b'GET',self.h.to_lua({}))

    def test_tls_san_and_wildcard_validation(self):
        tls=self.h.module('feishu/tls')
        self.assertTrue(tls[b'match'](b'open.feishu.cn',b'*.feishu.cn'))
        self.assertFalse(tls[b'match'](b'a.b.feishu.cn',b'*.feishu.cn'))
        self.assertFalse(tls[b'match'](b'feishu.cn.evil.com',b'*.feishu.cn'))
        cert=self.h.lua.eval(b'''{extensions=function() return {['2.5.29.17']={dNSName={'evil.example'}}} end,
            subject=function() return {{name='commonName',value='open.feishu.cn'}} end}''')
        self.assertFalse(tls[b'verify'](cert,b'open.feishu.cn'))

    def test_epub_xml_images_and_structure(self):
        files={}
        report=self.h.module('feishu/epub')[b'build'](self.h.to_lua({'document_id':'doc1','title':'示例 & 文档'}),self.h.to_lua(fixture()),b'https://a.feishu.cn/docx/doc1',lambda _:PNG,lambda name,data,*_:files.__setitem__(name.decode(),data))
        self.assertEqual(next(iter(files)),'mimetype')
        for name,data in files.items():
            if name.endswith(('.xml','.xhtml','.opf')): ET.fromstring(data)
        content=files['OEBPS/chapter-1.xhtml'].decode()
        self.assertIn('a = 1\nb = 2',content)
        self.assertIn('<ol start="2">',content)
        self.assertIn('&lt;script&gt;',content)
        self.assertIn('表格 B',content)
        self.assertEqual(files['OEBPS/images/imgToken.png'],PNG)
        self.assertEqual(len(report[b'warnings']),1)

    def test_broken_tree_and_image_fail_closed(self):
        epub=self.h.module('feishu/epub')
        doc=self.h.to_lua({'document_id':'doc1','title':'test'})
        with self.assertRaisesRegex(Exception,'missing_child_block'):
            epub[b'build'](doc,self.h.to_lua([{'block_id':'doc1','children':['missing']}]),b'https://a.feishu.cn/docx/doc1',lambda _:PNG,lambda *_:None)
        with self.assertRaisesRegex(Exception,'unsupported_image_format'):
            epub[b'build'](doc,self.h.to_lua(fixture()),b'https://a.feishu.cn/docx/doc1',lambda _:b'<html>login</html>',lambda *_:None)

    def test_source_rejects_arbitrary_host(self):
        c=self.h.module('feishu/common')
        with self.assertRaises(Exception): c[b'source'](b'https://evil.example/docx/test')
        with self.assertRaises(Exception): c[b'id'](b'../../credentials')
        self.assertIsNone(c[b'url'](b'javascript:alert(1)'))

    def test_update_failure_preserves_previous_book(self):
        with tempfile.TemporaryDirectory() as d:
            store=self.h.module('feishu/store')[b'new'](d.encode())
            config={'app_id':'cli_test','account_id':'ou_test','access_token':'fixture','expires_at':9999999999}
            doc={'document_id':'doc1','title':'示例','revision_id':1}
            def responses(revision, image=PNG):
                meta=dict(doc,revision_id=revision)
                return [(200,{'code':0,'data':{'document':meta}}),(200,{'code':0,'data':{'items':fixture(),'has_more':False}}),(200,{'code':0,'data':{'document':meta}}),(200,image)]
            item=self.h.to_lua({'token':'doc1','entity_type':'DOC','url':'https://a.feishu.cn/docx/doc1','title':'示例'})
            client=self.h.client(responses(1),config)
            progress=[]
            book=store[b'download'](store,client,item,lambda s:progress.append(s.decode()))
            self.assertTrue(any('内容块' in s for s in progress))
            self.assertTrue(any('1 / 1' in s for s in progress))
            self.assertTrue(any('校验 EPUB' in s for s in progress))
            self.assertEqual(progress[-1],'保存书架记录…')
            first=Path(book[b'path'].decode()); original=first.read_bytes()
            with zipfile.ZipFile(first) as z:
                self.assertIsNone(z.testzip())
                self.assertEqual(z.infolist()[0].compress_type,zipfile.ZIP_STORED)
            client=self.h.client(responses(2,b'bad image'),config)
            with self.assertRaisesRegex(Exception,'unsupported_image_format'): store[b'download'](store,client,item)
            current=store[b'books'](store,self.h.to_lua(config))[b'doc1']
            self.assertEqual(current[b'revision'],1)
            self.assertEqual(first.read_bytes(),original)
            changed=responses(2)
            changed[2]=(200,{'code':0,'data':{'document':dict(doc,revision_id=3)}})
            client=self.h.client(changed,config)
            with self.assertRaisesRegex(Exception,'document_changed_retry'):
                store[b'download'](store,client,item)
            self.assertEqual(store[b'books'](store,self.h.to_lua(config))[b'doc1'][b'revision'],1)
            self.assertEqual(first.read_bytes(),original)
            client=self.h.client(responses(2),config)
            new=store[b'download'](store,client,item)
            self.assertNotEqual(new[b'path'],book[b'path'])
            self.assertEqual(new[b'previous_path'],book[b'path'])
            self.assertTrue(first.exists())

    def test_403_preserves_stage_and_code_without_server_payload(self):
        client=self.h.client([(403,{'code':1069603,'msg':'private document secret_fixture'})])
        with self.assertRaises(Exception) as caught:
            client[b'media'](client,b'imgToken')
        error=str(caught.exception)
        self.assertIn('feishu_api:image:403:1069603',error)
        self.assertNotIn('secret_fixture',error)
        message=self.h.module('feishu/errors')[b'message'](error.encode()).decode()
        self.assertIn('图片读取',message)
        self.assertNotIn('重新扫码',message)
        self.assertIn('已有 EPUB 保留',message)

    def test_reader_media_uses_authenticated_official_preview(self):
        client=self.h.client([(200,PNG)])
        data=client[b'media'](client,b'imgToken')
        self.assertEqual(data[0] if isinstance(data,tuple) else data,PNG)
        self.assertEqual(self.h.requests[0][0],b'https://open.feishu.cn/open-apis/drive/v1/medias/imgToken/preview_download?preview_type=16')
        self.assertEqual(self.h.requests[0][2]['authorization'],'Bearer fixture')

    def test_empty_preview_403_does_not_fallback_or_claim_zero_api_code(self):
        client=self.h.client([(403,b'')])
        with self.assertRaises(Exception) as caught: client[b'media'](client,b'imgToken')
        self.assertEqual(len(self.h.requests),1)
        message=self.h.module('feishu/errors')[b'message'](str(caught.exception).encode()).decode()
        self.assertIn('未返回飞书错误码',message)
        self.assertNotIn('飞书代码 0',message)

    def test_body_permission_and_expired_auth_have_distinct_messages(self):
        errors=self.h.module('feishu/errors')
        body=errors[b'message'](b'feishu_api:body:403:1770032').decode()
        expired=errors[b'message'](b'login_required').decode()
        self.assertIn('正文读取',body)
        self.assertNotIn('重新扫码',body)
        self.assertIn('重新扫码',expired)

    def test_menu_is_adjacent_and_idempotent(self):
        menu=self.h.module('feishu/menu')
        for tools in [['foo','more_tools'],['weread','foo','feishu']]:
            order=self.h.to_lua({'tools':tools,'more_tools':['bar','feishu']})
            menu[b'place'](order); menu[b'place'](order)
            result=self.h.from_lua(order)
            self.assertEqual(result['tools'].count('feishu'),1)
            self.assertEqual(result['tools'].count('weread'),1)
            self.assertEqual(result['tools'].index('feishu'),result['tools'].index('weread')+1)
            self.assertNotIn('feishu',result['more_tools'])

    def test_progress_widget_cleanup_success_error_and_cancel(self):
        self.h.lua.execute(b'''
            ui={scheduled={},shown={},closed=0,dirty=0}
            function ui:show(w) self.shown[#self.shown+1]=w end
            function ui:close(w) self.closed=self.closed+1; if w.dismiss_callback then w.dismiss_callback() end end
            function ui:forceRePaint() end
            function ui:setDirty() self.dirty=self.dirty+1 end
            function ui:scheduleIn(_,f) self.scheduled[f]=true end
            function ui:unschedule(f) self.scheduled[f]=nil end
            local info={}
            function info:new(t) setmetatable(t,{__index=self}); t:init(); return t end
            function info:init() self[1]={free=function() end} end
            package.preload['ui/uimanager']=function() return ui end
            package.preload['ui/widget/infomessage']=function() return info end
            package.preload['ui/widget/container/widgetcontainer']=function()
                return {extend=function(_,t) return t end}
            end
            for _,n in ipairs({'menu','buttondialog','inputdialog','qrmessage'}) do
                package.preload['ui/widget/'..n]=function() return {} end
            end
            package.preload['logger']=function() return {warn=function() end} end
            package.preload['ui/network/manager']=function()
                return {runWhenOnline=function(_,f) f() end}
            end
            package.preload['ui/trapper']=function() return {
                wrap=function(_,f) f() end,
                dismissableRunInSubprocess=function(_,task,w)
                    w.dismiss_callback=function() error('completed job callback retained') end
                    local result=task()
                    for f in pairs(ui.scheduled) do f() end
                    if cancel_job then
                        w.dismiss_callback=nil; ui:close(w)
                        return false
                    end
                    return true,result
                end
            } end
            plugin=require('main')
            plugin.store={progress=function(self,s) self.text=s end,
                readProgress=function(self) return self.text end}
        ''')
        for mode in ['success','error','cancel']:
            self.h.lua.globals()[b'cancel_job']=mode=='cancel'
            self.h.lua.globals()[b'fail_job']=mode=='error'
            self.h.lua.execute(b'''
                done=false
                plugin:job('start',function()
                    plugin.store:progress('image 1 / 2')
                    if fail_job then error('feishu_api:image:403:1069603') end
                    return 'book'
                end,function(value) done=value=='book' end,nil,true)
                assert(plugin.busy==false)
                assert(next(ui.scheduled)==nil)
                assert(ui.dirty>0)
                assert(done==(not fail_job and not cancel_job))
            ''')


if __name__=='__main__': unittest.main(verbosity=2)
