"""Synthetic editor transport and permission regressions; no real files or services."""
import asyncio
from types import SimpleNamespace
import pytest
from app.models import Role
from app.tools.mcp_client import MCPManager,Connection,ServerConfig
from app.services.tool_select import Lazy
from app.providers.base import ToolSpec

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
