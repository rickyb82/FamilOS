import json
import uuid
from datetime import datetime,timedelta
from zoneinfo import ZoneInfo
from types import SimpleNamespace
from unittest.mock import AsyncMock
import pytest
from app.models import Role
from app.services.homepulse.nutrition import NutritionStore,food_items,day_key,estimate_meal
from app.services.homepulse.store import ConflictError,StoreError,HomePulseStore


def entry(day='2026-01-03',**updates):
    return {'id':str(uuid.uuid4()),'date':day,'text':'Esempio sintetico','meal':'pranzo','revision':0,
            'items':[{'name':'Piatto sintetico','quantity':'una porzione','kcal':500,'protein_g':25,'carbs_g':60,'fat_g':16,'fiber_g':5}],**updates}


def energy(owner,day):
    return {'total_kcal':2500,'active_kcal':600,'basal_kcal_day':2000,'coverage_fraction':.75,'complete_daily_expenditure':False}


def test_confirm_retry_edit_backdate_delete_and_persisted_reports(tmp_path):
    store=NutritionStore(tmp_path,energy)
    payload=entry();saved=store.save_entry('a',payload)
    assert store.save_entry('a',payload)==saved # interrupted ACK, no duplicate
    assert store.report('a',payload['date'])['totals']['kcal']==500
    assert store.report('other',payload['date'])['entries']==[]
    moved={**saved,'date':'2026-01-02','items':[{**saved['items'][0],'kcal':700}]}
    updated=store.save_entry('a',moved)
    assert updated['revision']==2
    assert store.report('a','2026-01-03')['totals']['kcal']==0
    assert store.report('a','2026-01-02')['totals']['kcal']==700
    with pytest.raises(ConflictError):store.save_entry('a',{**saved,'text':'stale revision'})
    with pytest.raises(ConflictError):store.delete_entry('a',saved['id'],1)
    assert store.report('a','2026-01-02')['entries']
    store.delete_entry('other',updated['id'],2)
    assert store.report('a','2026-01-02')['entries']
    store.delete_entry('a',updated['id'],2)
    assert store.delete_entry('a',updated['id'],2)['deleted']
    with pytest.raises(ConflictError):store.save_entry('a',payload) # delayed retry cannot resurrect
    reopened=NutritionStore(tmp_path,energy)
    assert reopened.report('a','2026-01-02')['totals']['kcal']==0
    with reopened.db() as db:
        stored=json.loads(db.execute('SELECT body FROM nutrition_reports WHERE owner=? AND day=?',('a','2026-01-02')).fetchone()[0])
        assert stored['totals']['kcal']==0
        assert db.execute('SELECT count(*) FROM nutrition_entries').fetchone()[0]==0
        assert 'Esempio sintetico' not in str([dict(r) for r in db.execute('SELECT * FROM nutrition_deleted')])


def test_partial_calories_do_not_become_a_complete_deficit_or_clinical_deficiency(tmp_path):
    store=NutritionStore(tmp_path,energy)
    saved=store.save_entry('a',entry())
    report=store.report('a',saved['date'])
    assert report['targets']['kcal']==2800-round(1.5*7700/30.4375)
    assert report['targets']['protein_g']>0
    assert report['target_is_provisional'] and not report['balance_is_complete']
    assert report['energy']['active_kcal']==600 # not added to 1.4*BMR again
    report=store.complete_day('a',saved['date'],True)
    assert report['complete'] and not report['balance_is_complete']
    unknown={**saved,'items':[{**saved['items'][0],'kcal':None,'protein_g':None}]}
    store.save_entry('a',unknown)
    report=store.report('a',saved['date'])
    assert report['unknown_items']['kcal']==1 and report['remaining']['kcal'] is None
    assert report['intake_minus_recorded_expenditure_kcal'] is None


def test_manual_plan_and_sport_increase_without_double_count(tmp_path):
    burned={'active':600}
    def cost(owner,day):return {**energy(owner,day),'active_kcal':burned['active']}
    store=NutritionStore(tmp_path,cost)
    baseline=store.report('a','2026-01-03')['targets']['kcal']
    burned['active']=1500
    increased=store.report('a','2026-01-03')['targets']['kcal']
    assert increased-baseline==700
    plan=store.save_plan('a',{'revision':0,'monthly_loss_kg':1,'maintenance_kcal':3000,'protein_g':120})
    report=store.report('a','2026-01-03')
    assert report['targets']['kcal']==3000-round(7700/30.4375)
    assert report['targets']['protein_g']==120
    assert not report['target_is_provisional']
    with pytest.raises(ConflictError):store.save_plan('a',{'revision':0,'monthly_loss_kg':2})
    assert store.plan('other')['revision']==0


@pytest.mark.parametrize('bad',[float('nan'),float('inf'),-1,True,'100',20000])
def test_invalid_nutrients_rejected(bad):
    with pytest.raises(StoreError):food_items([{**entry()['items'][0],'kcal':bad}])


def test_dates_use_rome_and_accept_older_days_only():
    assert day_key('2026-01-02')=='2026-01-02'
    tomorrow=(datetime.now(ZoneInfo('Europe/Rome'))+timedelta(days=1)).date().isoformat()
    for bad in (tomorrow,'2026-1-2','wrong','1999-01-01'):
        with pytest.raises(StoreError):day_key(bad)


@pytest.mark.asyncio
async def test_ai_preview_is_validated_and_does_not_save(monkeypatch,tmp_path):
    from app.providers import registry
    from app.policy import permissions
    output={'items':entry()['items'],'assumptions':'porzione dichiarata','questions':[]}
    class Provider:
        default_model='synthetic'
        def models(self):return [{'id':'synthetic'}]
        async def stream(self,*args,**kwargs):
            assert args[3]==[] # no tool execution from a food description
            yield SimpleNamespace(type='text_delta',text=json.dumps(output))
    monkeypatch.setattr(permissions,'effective_policy',lambda u:{'allowed_providers':['ollama']})
    monkeypatch.setattr(registry,'available_providers',lambda:[{'id':'ollama','models':[{'id':'synthetic'}],'default_model':'synthetic'}])
    monkeypatch.setattr(registry,'get_provider',lambda pid:Provider())
    value=await estimate_meal('un pasto sintetico',SimpleNamespace(role=Role.adult,policy={}),AsyncMock())
    assert value['items'][0]['kcal']==500 and value['saved'] is False
    assert NutritionStore(tmp_path).report('a','2026-01-03')['entries']==[]
    output['items'][0]['kcal']=-1
    with pytest.raises(StoreError):await estimate_meal('test',SimpleNamespace(role=Role.adult,policy={}),AsyncMock())


@pytest.mark.asyncio
async def test_routes_browser_bridge_and_profile_isolation(anna,bob,kid,tmp_path,monkeypatch):
    from app.api import wellness
    from app.services.homepulse import module
    from app.db import SessionLocal
    from app.models import User
    from sqlalchemy import select
    from httpx import AsyncClient,ASGITransport
    from app.main import app
    monkeypatch.setattr(module,'enabled',lambda:True)
    archive=HomePulseStore(tmp_path/'wellness')
    monkeypatch.setattr(wellness,'store',lambda:archive)
    payload=entry()
    saved=await anna.put('/api/wellness/v1/nutrition/entries/'+payload['id'],json=payload)
    assert saved.status_code==200,saved.text
    for client in (bob,kid):assert (await client.get('/api/wellness/v1/nutrition/day')).status_code==403
    async with AsyncClient(transport=ASGITransport(app=app),base_url='http://test') as anon:
        assert (await anon.get('/api/wellness/v1/nutrition/day')).status_code==401
        async with SessionLocal() as db:
            owner=(await db.execute(select(User).where(User.username=='anna'))).scalar_one().id
        pairing=archive.create_pairing(owner);device=archive.enroll(pairing['pairing_code'],'synthetic iPhone')
        headers={'Authorization':'Bearer '+device['access_token']}
        response=await anon.get('/api/wellness/v1/nutrition/day?date=2026-01-03',headers=headers)
        assert response.status_code==200,response.text
        assert len(response.json()['entries'])==1
        assert (await anon.get('/api/wellness/v1/nutrition/day?owner=another',headers=headers)).json()['entries']==[] # today's date
        assert (await anon.delete('/api/wellness/v1/nutrition/entries/'+payload['id']+'?revision=1',headers=headers)).status_code==200
        archive.revoke(owner,device['device_id'])
        assert (await anon.get('/api/wellness/v1/nutrition/day',headers=headers)).status_code==401


@pytest.mark.asyncio
@pytest.mark.parametrize('selection',[{'locked_model':'openai/personal-model'},{'provider':'auto'},{}])
async def test_food_ai_respects_personal_model_and_reports_provider_failure(monkeypatch,selection):
    from app.providers import registry
    from app.policy import permissions
    from app.services import model_catalog
    user=SimpleNamespace(role=Role.admin,policy=selection)
    monkeypatch.setattr(permissions,'effective_policy',lambda u:{'allowed_providers':['ollama','openai'],**selection})
    monkeypatch.setattr(registry,'available_providers',lambda:[{'id':'ollama'},{'id':'openai'}])
    monkeypatch.setattr(model_catalog,'catalog',lambda u,p:[{'id':'openai','default_model':'personal-model','models':[{'id':'personal-model'}]}])
    selected=[]
    class Provider:
        default_model='default-model'
        def models(self):return [{'id':'personal-model'},{'id':'default-model'}]
        async def stream(self,model,*args,**kwargs):
            assert model=='personal-model'
            yield SimpleNamespace(type='error',error='internal diagnostic must not leak')
    monkeypatch.setattr(registry,'get_provider',lambda pid:selected.append(pid) or Provider())
    with pytest.raises(StoreError,match='non ha completato') as failure:
        await estimate_meal('100 g di riso sintetico',user,AsyncMock())
    assert selected==['openai']
    assert 'internal diagnostic' not in str(failure.value)


@pytest.mark.asyncio
async def test_food_provider_runtime_failure_returns_actionable_503(anna,monkeypatch):
    from app.services.homepulse import nutrition,module
    monkeypatch.setattr(module,'enabled',lambda:True)
    async def unavailable(*args,**kwargs):
        raise RuntimeError('private provider response must not leak')
    monkeypatch.setattr(nutrition,'estimate_meal',unavailable)
    response=await anna.post('/api/wellness/v1/nutrition/estimate',json={'text':'100 g di riso sintetico'})
    assert response.status_code==503
    assert 'descrizione non è stata cancellata' in response.json()['detail']
    assert 'private provider' not in response.text
