"""Synthetic editor transport and permission regressions; no real files or services."""
import asyncio
from types import SimpleNamespace
import pytest
from app.models import Role
from app.tools.mcp_client import MCPManager,Connection,ServerConfig
from app.services.tool_select import Lazy
from app.providers.base import ToolSpec
from contextlib import asynccontextmanager

@pytest.mark.asyncio
async def test_editors_are_scoped_to_member_and_chat_and_reused(monkeypatch):
    manager=MCPManager();cfg=ServerConfig(name='wordcraft')
    manager.conns['wordcraft']=Connection(cfg=cfg,connected=True,session=object())
    async def run(conn):
        conn.connected=True;conn.session=object();conn.ready.set()
        await conn.stop.wait()
        conn.connected=False;conn.session=None
    monkeypatch.setattr(manager,'_run',run)
    def ctx(user,chat):return SimpleNamespace(user=SimpleNamespace(id=user,role=Role.adult),conversation_id=chat)
    a,b,c=await asyncio.gather(manager.editor_connection('wordcraft',ctx('a','chat-a')),manager.editor_connection('wordcraft',ctx('a','chat-b')),manager.editor_connection('wordcraft',ctx('b','chat-a')))
    assert len({id(a),id(b),id(c)})==3
    assert await manager.editor_connection('wordcraft',ctx('a','chat-a')) is a
    # Idle chats are not silently discarded: they can contain unsaved work.
    a.last_used=0
    assert await manager.editor_connection('wordcraft',ctx('a','chat-a')) is a
    await manager.stop()
    assert not manager.editor_conns

def test_discovery_limits_provider_payload_and_only_searches_allowed_candidates():
    allowed=[ToolSpec('mcp__gridcraft__write_range','Modifica un foglio Excel',{}),ToolSpec('read_document','Leggi documento',{})]
    lazy=Lazy(allowed,{'read_document'},'Crea un foglio Excel',set(),max_tools=3)
    assert len(lazy.tools)<=3
    assert 'mcp__gridcraft__write_range' in lazy.find('gridcraft write_range')
    assert 'mcp__wordcraft__save_document' not in lazy.find('wordcraft save_document')

@pytest.mark.asyncio
async def test_editor_session_cannot_bypass_server_role():
    manager=MCPManager()
    manager.conns['wordcraft']=Connection(cfg=ServerConfig(name='wordcraft',min_role='adult'),connected=True,session=object())
    ctx=SimpleNamespace(user=SimpleNamespace(id='child',role=Role.child),conversation_id='child-chat')
    with pytest.raises(RuntimeError,match='permesso'):
        await manager.editor_connection('wordcraft',ctx)
    assert not manager.editor_conns

@pytest.mark.asyncio
async def test_home_layout_and_dock_are_validated_and_saved_on_profile(admin):
    layout={'items':[{'folder':'studio','name':'Scuola','apps':['wordcraft','gridcraft']}], 'hidden':['pdfcraft'], 'widgets':[{'id':'files','app':'files','kind':'recent','size':'large'}], 'positions':{'large':{'folder:studio':{'x':1,'y':2}}}}
    result=await admin.put('/api/auth/prefs',json={'home':layout,'appearance':{'dock':'left'}})
    assert result.status_code==200
    me=(await admin.get('/api/auth/me')).json()
    assert me['prefs']['home']==layout
    assert me['prefs']['appearance']['dock']=='left'
    assert me['prefs']['appearance']['lock_after_minutes']==0
    invalid={**layout,'positions':{'large':{'folder:studio':{'x':100,'y':2}}}}
    assert (await admin.put('/api/auth/prefs',json={'home':invalid})).status_code==422
    assert (await admin.get('/api/auth/me')).json()['prefs']['home']==layout

@pytest.mark.asyncio
@pytest.mark.parametrize('command,args,expose_desktop',[
    ('socat',['-','TCP:wordcraft:7982'],False),
    ('wordcraft-cli',['mcp','--connect','127.0.0.1:7981'],True),
])
async def test_chat_only_exposes_ui_tools_when_the_editor_has_a_desktop(monkeypatch,command,args,expose_desktop):
    import mcp
    import mcp.client.stdio
    from app.tools import registry
    monkeypatch.setattr(registry,'_tools',{})
    tools=[SimpleNamespace(name=name,description=name,inputSchema={}) for name in ('get_text','ui_inspect','click')]
    class Session:
        def __init__(self,*args):pass
        async def __aenter__(self):return self
        async def __aexit__(self,*args):pass
        async def initialize(self):pass
        async def list_tools(self):return SimpleNamespace(tools=tools)
    @asynccontextmanager
    async def transport(*args):yield (object(),object())
    monkeypatch.setattr(mcp,'ClientSession',Session)
    monkeypatch.setattr(mcp.client.stdio,'stdio_client',transport)
    manager=MCPManager();conn=Connection(cfg=ServerConfig(name='wordcraft',command=command,args=args))
    task=asyncio.create_task(manager._run(conn))
    try:
        await asyncio.wait_for(conn.ready.wait(),1)
        assert conn.connected and 'mcp__wordcraft__get_text' in registry.all_tools()
        assert ('mcp__wordcraft__ui_inspect' in registry.all_tools()) is expose_desktop
        assert ('mcp__wordcraft__click' in registry.all_tools()) is expose_desktop
        assert len(conn.tools)==3  # Full server inventory remains available for diagnostics.
    finally:
        conn.stop.set();await task

@pytest.mark.asyncio
async def test_helper_save_as_updates_only_its_members_open_document(monkeypatch):
    manager=MCPManager()
    class Session:
        fail=False
        async def call_tool(self,*args,**kwargs):
            return SimpleNamespace(content=[SimpleNamespace(type='text',text='synthetic_error' if self.fail else '{}')],isError=self.fail)
    session=Session();conn=Connection(cfg=ServerConfig(name='wordcraft'),connected=True,session=session)
    async def connected(*args):return conn
    monkeypatch.setattr(manager,'editor_connection',connected)
    a=SimpleNamespace(user=SimpleNamespace(id='a'),conversation_id='shared-chat')
    b=SimpleNamespace(user=SimpleNamespace(id='b'),conversation_id='shared-chat')
    await manager.call('wordcraft','open_document',{'path':'/data/wordcraft/original-a.docx'},ctx=a)
    await manager.call('wordcraft','open_document',{'path':'/data/wordcraft/original-b.docx'},ctx=b)
    await manager.call('wordcraft','save_document',{'path':'/data/wordcraft/copy-a.docx'},ctx=a)
    assert manager._open[manager._document_key('wordcraft',a)]=='/data/wordcraft/copy-a.docx'
    assert manager._open[manager._document_key('wordcraft',b)]=='/data/wordcraft/original-b.docx'
    session.fail=True
    with pytest.raises(RuntimeError,match='synthetic_error'):
        await manager.call('wordcraft','save_document',{'path':'/data/wordcraft/failed.docx'},ctx=a)
    assert manager._open[manager._document_key('wordcraft',a)]=='/data/wordcraft/copy-a.docx'
    session.fail=False
    await manager.call('wordcraft','new_document',{},ctx=a)
    assert manager._document_key('wordcraft',a) not in manager._open
    assert manager._document_key('wordcraft',b) in manager._open

def test_model_can_reopen_pdf_artifact_without_changing_user_visible_result():
    from app.services.chat_service import _tool_model_message
    fid='a'*32
    original={'role':'tool','content':[{'type':'tool_result','name':'pdf_tool','content':'Fatto con PdfCraft: prova.pdf','artifacts':[{'file_id':fid,'filename':'prova.pdf','url':'https://example.test/?token=PRIVATE'}]}]}
    modeled=_tool_model_message(original)
    assert fid in modeled['content'][0]['content'] and 'prova.pdf' in modeled['content'][0]['content']
    assert 'PRIVATE' not in modeled['content'][0]['content']
    assert original['content'][0]['content']=='Fatto con PdfCraft: prova.pdf'
    assert _tool_model_message(modeled)==modeled
    # Historical messages use the same path, so a later turn retains the usable file ID.
    assert _tool_model_message(original)==modeled

def test_file_reference_survives_large_tool_output_clipping(monkeypatch):
    from app.services import chat_service
    monkeypatch.setattr(chat_service,'TOOL_RESULT_CHARS',400)
    fid='b'*32
    message={'role':'tool','content':[{'type':'tool_result','content':'x'*2000,'artifacts':[{'file_id':fid,'filename':'large.pdf'}]}]}
    text=chat_service._tool_model_message(message)['content'][0]['content']
    assert fid in text and 'RISULTATO TAGLIATO' in text

@pytest.mark.asyncio
async def test_saved_artifact_reference_survives_history_hydration_and_repair(monkeypatch):
    from app.services import chat_service,compaction
    fid='c'*32
    result={'type':'tool_result','tool_use_id':'pdf-create','name':'pdf_tool','content':'PDF creato',
            'artifacts':[{'file_id':fid,'filename':'created.pdf'}]}
    messages=[SimpleNamespace(role='user',content=[{'type':'text','text':'Crea PDF'}]),
              SimpleNamespace(role='assistant',content=[{'type':'tool_use','id':'pdf-create','name':'pdf_tool','input':{}}]),
              SimpleNamespace(role='tool',content=[result])]
    class Database:
        async def execute(self,*args):
            return SimpleNamespace(scalars=lambda:SimpleNamespace(all=lambda:messages))
    async def unchanged(db,conv,msgs):return msgs
    monkeypatch.setattr(compaction,'maybe_compact',unchanged)
    history=await chat_service.build_history(SimpleNamespace(id='synthetic-chat'),Database())
    modeled=[chat_service._tool_model_message(message) for message in history]
    assert fid in modeled[-1]['content'][0]['content']
    assert messages[-1].content[0]['content']=='PDF creato'
