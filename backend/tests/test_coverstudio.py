import io
import json
import uuid

import pytest
from PIL import Image
from sqlalchemy import select, func

from app.api import cover
from app.config import get_settings
from app.db import SessionLocal
from app.models import User, FileAsset, UsageLog
from app.services.coverstudio.store import CoverStore, StoreError
from app.tools.registry import ToolResult
from conftest import make_client


@pytest.fixture
def archive(tmp_path, monkeypatch):
    value = CoverStore(tmp_path / 'cover')
    monkeypatch.setattr(cover, 'store', lambda: value)
    monkeypatch.setattr(cover.module, 'enabled', lambda: True)
    cover.pair_limiter.hits.clear()
    return value


async def enroll(client):
    pair = await client.post('/api/cover/v1/devices/pair')
    assert pair.status_code == 200, pair.text
    payload = pair.json()
    assert payload['enrollment_uri'].startswith('familos-cover://pair?')
    async with make_client() as anon:
        value = await anon.post('/api/cover/v1/devices/enroll', json={'pairing_code': payload['pairing_code'], 'device_name': 'Synthetic iPhone'})
        assert value.status_code == 200, value.text
        assert (await anon.post('/api/cover/v1/devices/enroll', json={'pairing_code': payload['pairing_code']})).status_code == 400
    return value.json()


def test_pairing_expiry_replay_token_hashes_and_scoping(tmp_path):
    store = CoverStore(tmp_path)
    pair = store.create_pairing('owner')
    enrollment = store.enroll(pair['pairing_code'], 'Synthetic')
    assert store.authenticate(enrollment['access_token'])['owner_id'] == 'owner'
    assert enrollment['access_token'].encode() not in store.path.read_bytes()
    assert pair['pairing_code'].encode() not in store.path.read_bytes()
    with pytest.raises(StoreError):
        store.enroll(pair['pairing_code'], 'Replay')
    store.revoke('other', enrollment['device_id'])
    assert store.authenticate(enrollment['access_token'])
    store.revoke('owner', enrollment['device_id'])
    assert store.authenticate(enrollment['access_token']) is None
    pair = store.create_pairing('owner')
    with store.connection() as db:
        db.execute('UPDATE pairings SET expires=0')
    with pytest.raises(StoreError):
        store.enroll(pair['pairing_code'], 'Expired')


def test_jobs_idempotent_exclusive_recover_and_owner_scoped(tmp_path):
    store = CoverStore(tmp_path)
    value, created = store.create_job('a', 'request', 'A circular artwork', 'minimal')
    assert created
    duplicate, created = store.create_job('a', 'request', 'A circular artwork', 'minimal')
    assert not created and duplicate['id'] == value['id']
    with pytest.raises(StoreError):
        store.create_job('a', 'request', 'Changed prompt', 'minimal')
    with pytest.raises(StoreError):
        store.create_job('a', 'new-request', 'Another artwork', 'minimal')
    assert not store.job('b', value['id'])
    assert not store.running('b', value['id'])
    assert store.running('a', value['id'])
    assert not store.running('a', value['id'])
    store.recover()
    assert store.job('a', value['id'])['status'] == 'failed'
    next_job, _ = store.create_job('a', 'next', 'Next artwork', 'photo')
    store.finish('a', next_job['id'], file_id='synthetic')
    assert len(store.gallery('a')) == 1 and store.gallery('b') == []


@pytest.mark.asyncio
async def test_mobile_scope_revocation_permissions_and_disabled(anna, admin, bob, kid, archive, monkeypatch):
    for client in (bob, kid):
        assert (await client.get('/api/cover/v1/images')).status_code == 403
    device = await enroll(anna)
    async with make_client(token=device['access_token']) as mobile:
        assert (await mobile.get('/api/cover/v1/mobile/profile')).json()['owner_name'] == 'Anna'
        assert (await mobile.get('/api/cover/v1/mobile/images')).status_code == 200
        assert (await mobile.get('/api/auth/me')).status_code == 401
        assert (await mobile.get('/api/cover/v1/devices')).status_code == 401
        assert (await mobile.get('/api/cover/v1/mobile/images/not-owned/content')).status_code == 404
        await admin.delete('/api/cover/v1/devices/' + device['device_id'])
        assert (await mobile.get('/api/cover/v1/mobile/profile')).status_code == 200
        await anna.delete('/api/cover/v1/devices/' + device['device_id'])
        assert (await mobile.get('/api/cover/v1/mobile/profile')).status_code == 401
    monkeypatch.setattr(cover.module, 'enabled', lambda: False)
    assert (await anna.get('/api/cover/v1/images')).status_code == 404
    assert (await admin.get('/api/admin/cover-module')).json()['enabled'] is False


@pytest.mark.asyncio
async def test_generation_shared_gallery_owned_content_and_usage(anna, admin, archive, tmp_path, monkeypatch):
    monkeypatch.setattr(get_settings(), 'openai_api_key', 'synthetic-no-network')
    calls = []

    async def fake_generate(args, ctx):
        calls.append(args)
        image = Image.new('RGB', (32, 32), '#ee6633')
        buf = io.BytesIO(); image.save(buf, format='PNG')
        path = tmp_path / 'synthetic.png'; path.write_bytes(buf.getvalue())
        asset = FileAsset(id=uuid.uuid4().hex, family_id=ctx.user.family_id, owner_id=ctx.user.id, filename='synthetic.png', mime='image/png', path=str(path), size=path.stat().st_size, kind='generated')
        ctx.db.add(asset); await ctx.db.commit()
        return ToolResult('Synthetic image', artifacts=[{'file_id': asset.id}], usage={'provider': 'synthetic', 'model': 'test-only'})

    monkeypatch.setattr(cover, 'generate_image', fake_generate)
    body = {'request_id': str(uuid.uuid4()), 'prompt': 'A fox in a circular space scene', 'style': 'illustration'}
    first = await anna.post('/api/cover/v1/generate', json=body)
    assert first.status_code == 202, first.text
    identifier = first.json()['id']
    assert (await anna.post('/api/cover/v1/generate', json=body)).json()['id'] == identifier
    assert len(calls) == 1 and '94%' in calls[0]['prompt']
    job = (await anna.get('/api/cover/v1/jobs/' + identifier)).json()
    assert job['status'] == 'completed'
    assert (await admin.get('/api/cover/v1/jobs/' + identifier)).status_code == 404
    images = (await anna.get('/api/cover/v1/images')).json()
    image_id = images[0]['id']
    assert images[0]['prompt'] == body['prompt']
    assert (await admin.get('/api/cover/v1/images')).json() == []
    assert (await admin.get('/api/cover/v1/images/' + image_id + '/content')).status_code == 404
    device = await enroll(anna)
    async with make_client(token=device['access_token']) as mobile:
        assert (await mobile.get('/api/cover/v1/mobile/images')).json() == images
        full = await mobile.get('/api/cover/v1/mobile/images/' + image_id + '/content')
        thumb = await mobile.get('/api/cover/v1/mobile/images/' + image_id + '/content?thumbnail=true')
        assert full.status_code == thumb.status_code == 200
        assert full.headers['content-type'].startswith('image/png')
        assert thumb.headers['content-type'].startswith('image/jpeg')
        assert 'no-store' in full.headers['cache-control']
    async with SessionLocal() as db:
        user = (await db.execute(select(User).where(User.username == 'anna'))).scalar_one()
        assert (await db.execute(select(func.count()).select_from(UsageLog).where(UsageLog.user_id == user.id, UsageLog.detail == 'Cover Studio'))).scalar_one() == 1


@pytest.mark.asyncio
async def test_cloud_policy_failure_does_not_call_provider(anna, archive, monkeypatch):
    monkeypatch.setattr(get_settings(), 'openai_api_key', 'synthetic-no-network')
    async with SessionLocal() as db:
        user = (await db.execute(select(User).where(User.username == 'anna'))).scalar_one()
        old = user.policy
        user.policy = {**(old or {}), 'cloud_allowed': False}
        await db.commit()
    try:
        response = await anna.post('/api/cover/v1/generate', json={'request_id': str(uuid.uuid4()), 'prompt': 'A test image'})
        assert response.status_code == 403
    finally:
        async with SessionLocal() as db:
            user = (await db.execute(select(User).where(User.username == 'anna'))).scalar_one()
            user.policy = old
            await db.commit()


@pytest.mark.asyncio
async def test_reference_upload_edit_and_cross_profile_rejection(anna, admin, archive, monkeypatch):
    monkeypatch.setattr(get_settings(), 'comfyui_url', 'http://synthetic-no-network:8188')
    monkeypatch.setattr(get_settings(), 'image_provider', 'comfyui')
    image = io.BytesIO(); Image.new('RGB', (16, 16), '#ff8800').save(image, format='PNG')
    upload = await anna.post('/api/cover/v1/references', files={'file': ('synthetic.png', image.getvalue(), 'image/png')})
    assert upload.status_code == 200, upload.text
    reference = upload.json()['file_id']
    body = {'request_id': str(uuid.uuid4()), 'prompt': 'Keep the subject, paint the suit yellow', 'provider': 'comfyui', 'reference_file_id': reference}
    assert (await admin.post('/api/cover/v1/generate', json=body)).status_code == 404
    captured = []
    async def fake_edit(args, ctx):
        captured.append(args)
        assert args['provider'] in ('comfyui', 'openai') and args['reference_file_id'] == reference
        return ToolResult('Synthetic editing error', is_error=True)
    monkeypatch.setattr(cover, 'generate_image', fake_edit)
    response = await anna.post('/api/cover/v1/generate', json=body)
    assert response.status_code == 202 and len(captured) == 1
    assert 'Preserve all details' in captured[0]['prompt']
    bad = await anna.post('/api/cover/v1/references', files={'file': ('bad.png', b'not-an-image', 'image/png')})
    assert bad.status_code == 400
    body['provider'] = 'openai'
    body['request_id'] = str(uuid.uuid4())
    monkeypatch.setattr(get_settings(), 'openai_api_key', 'synthetic')
    assert (await anna.post('/api/cover/v1/generate', json=body)).status_code == 202
    assert captured[-1]['provider'] == 'openai'
