import time
from app.services.homepulse.store import HomePulseStore
from app.services.homepulse.sleep import NATIVE_ABI
from app.services.homepulse.processing import CONTRACT
ABI='ecore-3.6.2-general-hr-output-48-v1'
def result(**patch):
 return {'status':'ok','process_true':True,'deinit_returned':True,'version':[3,6,2],'mapping':{'complete':True},'sleep_native_abi':NATIVE_ABI,'sleep_capture_complete':True,'heart_rate_native_abi':ABI,'heart_rate_capture_complete':True,'heart_rate_outputs':[{'native_abi':ABI,'timestamp_utc_seconds':1700000000,'heart_rate_bpm':75,'quality_raw':0}],**patch}
def test_publishes_original_good_zero_quality_once_at_acquisition_time(tmp_path):
 s=HomePulseStore(tmp_path)
 s.publish_processed('owner',[],result())
 s.publish_processed('owner',[],result())
 with s.connection() as db:
  rows=[dict(r) for r in db.execute("SELECT * FROM points WHERE owner_id='owner' AND kind='heart_rate'")]
 assert len(rows)==1 and rows[0]['t']==1700000000 and rows[0]['value']==75
 assert rows[0]['quality']==0 and rows[0]['source']=='oura-ordinary-history'
 assert s.state('other')['latest'].get('heart_rate') is None
 assert 'ordinary-hr-v3' in CONTRACT

def test_failed_native_capture_or_wrong_abi_never_publishes(tmp_path):
 for i,patch in enumerate([{'heart_rate_capture_complete':False},{'heart_rate_native_abi':'unknown'},{'process_true':False},{'deinit_returned':False},{'mapping':{'complete':False}}]):
  s=HomePulseStore(tmp_path/str(i));s.publish_processed('owner',[],result(**patch))
  with s.connection() as db:assert db.execute('SELECT count(*) FROM points').fetchone()[0]==0

def test_sleep_specific_error_does_not_discard_successful_ordinary_heart_capture(tmp_path):
 s=HomePulseStore(tmp_path)
 s.publish_processed('owner',[],result(sleep_capture_complete=False,sleep_callback_errors=['synthetic sleep-only failure']))
 with s.connection() as db:assert db.execute("SELECT count(*) FROM points WHERE kind='heart_rate'").fetchone()[0]==1

def test_zero_invalid_and_future_values_do_not_appear_as_bpm(tmp_path):
 s=HomePulseStore(tmp_path)
 rows=[{'native_abi':ABI,'timestamp_utc_seconds':1700000000+i,'heart_rate_bpm':v,'quality_raw':0} for i,v in enumerate([0,True,75.2,-2])]
 rows.append({'native_abi':ABI,'timestamp_utc_seconds':int(time.time())+1000,'heart_rate_bpm':75,'quality_raw':0})
 s.publish_processed('owner',[],result(heart_rate_outputs=rows))
 with s.connection() as db:assert db.execute('SELECT count(*) FROM points').fetchone()[0]==0
