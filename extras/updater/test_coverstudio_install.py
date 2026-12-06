import hashlib,importlib.util,json,os
from pathlib import Path
from types import SimpleNamespace
import pytest

SOURCE=Path(__file__).parent/'orbita_support'/'install-coverstudio.py'

@pytest.fixture
def installer(tmp_path,monkeypatch):
 spec=importlib.util.spec_from_file_location('cover_installer_under_test',SOURCE)
 module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
 module.__file__=str(tmp_path/'install-coverstudio.py')
 for name,data in [('source.tar.gz',b'synthetic archive'),('update-node.py',b'synthetic updater')]: (tmp_path/name).write_bytes(data)
 meta={'revision':'a'*40,'expected_base':'b'*40,'sha256':hashlib.sha256((tmp_path/'source.tar.gz').read_bytes()).hexdigest(),'integration':{'update-node.py':hashlib.sha256((tmp_path/'update-node.py').read_bytes()).hexdigest()}}
 (tmp_path/'release.json').write_text(json.dumps(meta));(tmp_path/'status.json').write_text(json.dumps({'familos_revision':'b'*40}))
 (tmp_path/'install-config.json').write_text(json.dumps({'owner_id':'synthetic-owner','comfyui_url':'http://comfy.test:8188','comfyui_unet':'synthetic-model','comfyui_clip':'synthetic-encoder','comfyui_vae':'synthetic-vae'}))
 monkeypatch.setattr(module,'Path',lambda value: tmp_path/'status.json' if str(value)=='/opt/orbita/data/install-status.json' else Path(value))
 monkeypatch.setattr(module.os,'geteuid',lambda:0);monkeypatch.setattr(module.os,'chown',lambda *args:None)
 calls=[]
 def run(args,**kwargs): calls.append((args,kwargs));return SimpleNamespace(stdout='{"cover_studio_enabled":true}\n',returncode=0)
 monkeypatch.setattr(module.subprocess,'run',run)
 return module,tmp_path,calls

def test_changed_revision_aborts_before_updates(installer):
 m,p,calls=installer;(p/'status.json').write_text(json.dumps({'familos_revision':'c'*40}))
 with pytest.raises(SystemExit,match='cambiato'):m.main()
 assert not calls

def test_bad_checksum_aborts_before_updates(installer):
 m,p,calls=installer;(p/'source.tar.gz').write_bytes(b'changed')
 with pytest.raises(SystemExit,match='Checksum'):m.main()
 assert not calls

def test_nonroot_aborts_before_updates(installer,monkeypatch):
 m,p,calls=installer;monkeypatch.setattr(m.os,'geteuid',lambda:501)
 with pytest.raises(SystemExit,match='sudo'):m.main()
 assert not calls

def test_verified_stage_uses_bounded_updater_and_configured_owner(installer):
 m,p,calls=installer;m.main()
 assert len(calls)==4
 assert calls[0][0][1]==str(p/'update-node.py')
 assert calls[1][0][:7]==['docker','compose','exec','-T','familos-backend','python','-c']
 assert json.loads(calls[1][0][-1])['owner_id']=='synthetic-owner'
 assert calls[1][1]['cwd']=='/opt/orbita'
 assert calls[2][0]==['docker','compose','restart','--no-deps','familos-backend']
 assert '/api/health' in calls[3][0][-1]
 assert (p/'result.json').stat().st_mode & 0o777 == 0o600

def test_live_api_reloads_only_after_database_configuration(installer,monkeypatch):
 m,p,calls=installer
 state={'stored':'openai','live':'openai','health_checks':0}
 def run(args,**kwargs):
  calls.append((args,kwargs))
  if args[:3]==['docker','compose','exec'] and 'settings_store.set_value' in args[-2]:
   state['stored']='comfyui'
  elif args[:3]==['docker','compose','restart']:
   state['live']=state['stored']
  elif args[:3]==['docker','compose','exec'] and '/api/health' in args[-1]:
   assert state['live']=='comfyui'
   state['health_checks']+=1
   return SimpleNamespace(returncode=1 if state['health_checks']==1 else 0)
  return SimpleNamespace(stdout='{"cover_studio_enabled":true}\n',returncode=0)
 monkeypatch.setattr(m.subprocess,'run',run)
 monkeypatch.setattr(m.time,'sleep',lambda _:None)
 m.main()
 assert state['live']=='comfyui'
 assert state['health_checks']==2

def test_failed_restart_never_reports_success(installer,monkeypatch):
 m,p,calls=installer
 original=m.subprocess.run
 def run(args,**kwargs):
  if args[:3]==['docker','compose','restart']:
   raise m.subprocess.CalledProcessError(1,args)
  return original(args,**kwargs)
 monkeypatch.setattr(m.subprocess,'run',run)
 with pytest.raises(m.subprocess.CalledProcessError):m.main()
 assert not (p/'result.json').exists()
