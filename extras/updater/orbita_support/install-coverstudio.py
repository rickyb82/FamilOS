#!/usr/bin/env python3
"""Install a reviewed source release and enable optional Cover Studio for its owner.

The optional install-config.json is deployment-private and never part of source.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time


def main():
    if os.geteuid() != 0:
        raise SystemExit('Eseguire con sudo sul server Orbita')
    stage = Path(__file__).resolve().parent
    meta = json.loads((stage / 'release.json').read_text())
    state = json.loads(Path('/opt/orbita/data/install-status.json').read_text())
    if state.get('familos_revision') not in (meta['expected_base'], meta['revision']):
        raise SystemExit('FamilOS è cambiato dopo la preparazione del pacchetto: nessuna modifica eseguita. Preparare un aggiornamento sulla revisione corrente.')
    for name, digest in meta['integration'].items():
        if hashlib.sha256((stage / name).read_bytes()).hexdigest() != digest:
            raise SystemExit('Checksum integrazione non valido: ' + name)
    if hashlib.sha256((stage / 'source.tar.gz').read_bytes()).hexdigest() != meta['sha256']:
        raise SystemExit('Checksum sorgenti non valido')
    config = json.loads((stage / 'install-config.json').read_text())
    owner = config['owner_id']
    if not isinstance(owner, str) or not owner or len(owner) > 120:
        raise SystemExit('Profilo proprietario non valido')
    print('Installazione Cover Studio e generatore FLUX locale. Archivio e associazioni delle altre app vengono conservati.', flush=True)
    subprocess.run([sys.executable, str(stage / 'update-node.py')], env={**os.environ, 'ORBITA_UPDATE_STAGE': str(stage)}, check=True)
    script = '''import asyncio,json,sys
from app.db import SessionLocal
from app.models import User,Role
from app.services.coverstudio import module
from app.services import settings_store
from app.services.comfyui_images import probe
from app.services.apps import app_enabled
async def main():
 cfg=json.loads(sys.argv[1])
 async with SessionLocal() as db:
  user=await db.get(User,cfg['owner_id'])
  assert user is not None and user.is_active and user.role!=Role.child,'Profilo proprietario non disponibile'
  if user.apps is not None and 'coverstudio' not in user.apps:user.apps=[*user.apps,'coverstudio']
  for key in ('comfyui_url','comfyui_unet','comfyui_clip','comfyui_vae'):
   await settings_store.set_value(db,key,cfg[key],user.id)
  await settings_store.set_value(db,'image_provider','comfyui',user.id)
  await settings_store.set_value(db,'comfyui_fallback_openai','true',user.id)
  await db.commit()
  await settings_store.apply(db)
  module.configure(True)
  result=await probe()
  assert app_enabled(user,'coverstudio')
  print(json.dumps({'cover_studio_enabled':True,'owner_name':user.display_name,'image_provider':'comfyui','comfyui_probe':result,'existing_data_preserved':True},ensure_ascii=False))
asyncio.run(main())
'''
    result = subprocess.run(['docker', 'compose', 'exec', '-T', 'familos-backend', 'python', '-c', script, json.dumps(config)], cwd='/opt/orbita', check=True, stdout=subprocess.PIPE, text=True)
    # The configuration above runs in an isolated process. Restart the API only
    # after the database commit so its lifespan loads the new provider settings.
    subprocess.run(['docker', 'compose', 'restart', '--no-deps', 'familos-backend'], cwd='/opt/orbita', check=True)
    health = ['docker', 'compose', 'exec', '-T', 'familos-backend', 'python', '-c', "import urllib.request;urllib.request.urlopen('http://127.0.0.1:8000/api/health',timeout=3)"]
    for attempt in range(60):
        ready = subprocess.run(health, cwd='/opt/orbita', stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if ready.returncode == 0:
            break
        time.sleep(2)
    else:
        raise RuntimeError('Cover Studio configurato, ma il servizio API non è tornato disponibile')
    report = stage / 'result.json'
    report.write_text(result.stdout)
    report.chmod(0o600)
    owner_stat = stage.stat()
    os.chown(report, owner_stat.st_uid, owner_stat.st_gid)
    print(result.stdout, flush=True)
    print('COVER STUDIO INSTALLATO. Ricarica FamilOS e apri Cover Studio → iPhone → Crea QR di associazione.', flush=True)


if __name__ == '__main__':
    os.umask(0o077)
    main()
