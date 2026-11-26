import io
from contextlib import asynccontextmanager
from types import SimpleNamespace

import httpx
import pytest
from PIL import Image, PngImagePlugin
from sqlalchemy import select

from app.config import get_settings
from app.db import SessionLocal
from app.models import User, FileAsset
from app.services import comfyui_images
from app.tools import media
from app.tools.registry import ToolContext


@pytest.mark.asyncio
@pytest.mark.parametrize('with_reference', [False, True])
async def test_flux_workflow_poll_download_and_strip_metadata(monkeypatch, with_reference):
    settings = get_settings()
    monkeypatch.setattr(settings, 'comfyui_url', 'http://comfy.test:8188')
    monkeypatch.setattr(settings, 'comfyui_clip', 'CaseSensitiveEncoder.safetensors')
    output = io.BytesIO()
    meta = PngImagePlugin.PngInfo(); meta.add_text('prompt', 'private workflow metadata')
    Image.new('RGB', (32, 32), '#aa3300').save(output, format='PNG', pnginfo=meta)
    calls = []

    def handler(request):
        calls.append(request)
        if request.url.path == '/upload/image':
            assert with_reference and b'image/png' in request.content
            return httpx.Response(200, json={'name': 'reference.png', 'subfolder': 'FamilOS'})
        if request.url.path == '/prompt':
            import json
            graph = json.loads(request.content)['prompt']
            assert graph['2']['inputs']['clip_name'] == 'CaseSensitiveEncoder.safetensors'
            assert graph['2']['inputs']['type'] == 'flux2'
            assert graph['9']['inputs']['steps'] == 4
            assert graph['5']['class_type'] == 'EmptyFlux2LatentImage'
            if with_reference:
                assert graph['13']['inputs']['image'] == 'FamilOS/reference.png'
                assert graph['16']['class_type'] == 'ReferenceLatent'
                assert graph['6']['inputs']['conditioning'] == ['16', 0]
            return httpx.Response(200, json={'prompt_id': 'synthetic-id', 'node_errors': {}})
        if request.url.path == '/history/synthetic-id':
            return httpx.Response(200, json={'synthetic-id': {'status': {'completed': True, 'status_str': 'success'}, 'outputs': {'12': {'images': [{'filename': 'owned.png', 'subfolder': 'FamilOS', 'type': 'output'}]}}}})
        if request.url.path == '/view':
            assert request.url.params['subfolder'] == 'FamilOS'
            return httpx.Response(200, content=output.getvalue())
        raise AssertionError('Unexpected endpoint')

    @asynccontextmanager
    async def no_socket(*args): yield None
    monkeypatch.setattr(comfyui_images, "progress_socket", no_socket)
    original = httpx.AsyncClient
    monkeypatch.setattr(comfyui_images.httpx, 'AsyncClient', lambda **kwargs: original(transport=httpx.MockTransport(handler), **kwargs))
    data = await comfyui_images.generate('synthetic fox', '1024x1024', reference=output.getvalue() if with_reference else None)
    with Image.open(io.BytesIO(data)) as image:
        assert image.getpixel((0, 0)) == (170, 51, 0)
        assert 'prompt' not in image.info
    assert len(calls) == (4 if with_reference else 3)


@pytest.mark.asyncio
async def test_local_images_work_with_cloud_disabled_and_keep_owner(anna, monkeypatch):
    s = get_settings()
    monkeypatch.setattr(s, 'image_provider', 'comfyui')
    monkeypatch.setattr(s, 'comfyui_url', 'http://comfy.test:8188')
    monkeypatch.setattr(s, 'openai_api_key', '')
    image = io.BytesIO(); Image.new('RGB', (8, 8), '#ffaa00').save(image, format='PNG')
    async def local(prompt, size):
        assert size == '1024x1024'
        return image.getvalue()
    monkeypatch.setattr(comfyui_images, 'generate', local)
    async with SessionLocal() as db:
        user = (await db.execute(select(User).where(User.username == 'anna'))).scalar_one()
        ctx = ToolContext(user=user, policy={'cloud_allowed': False, 'allowed_providers': ['ollama']}, db=db)
        result = await media.generate_image({'prompt': 'A local fox'}, ctx)
        assert not result.is_error
        assert result.usage['provider'] == 'comfyui'
        asset = await db.get(FileAsset, result.artifacts[0]['file_id'])
        assert asset.owner_id == user.id
        blocked = await media.generate_image({'prompt': 'A fox', 'provider': 'openai'}, ctx)
        assert blocked.is_error and 'cloud' in blocked.content


def test_explicit_local_provider_never_falls_back_to_cloud(monkeypatch):
    monkeypatch.setattr(get_settings(), 'image_provider', 'comfyui')
    monkeypatch.setattr(get_settings(), 'comfyui_url', '')
    assert media.resolve_image_provider() == 'comfyui'
    assert media.image_permission_error({'allowed_image_providers': []}, 'comfyui')
    with pytest.raises(ValueError):
        media.resolve_image_provider('http://client-supplied-url')
