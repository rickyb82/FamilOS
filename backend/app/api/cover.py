"""Optional Cover Studio API. Mobile credentials never grant access to other apps."""
import asyncio
import base64
import io
import logging
from functools import lru_cache
from urllib.parse import urlencode
from uuid import UUID

import qrcode
from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, Request, Response, UploadFile, File
from fastapi.responses import FileResponse
from pydantic import BaseModel, ConfigDict, Field
from typing import Literal

from ..config import get_settings
from ..db import get_db, SessionLocal
from ..models import User, Role, FileAsset
from ..policy.permissions import effective_policy, tool_allowed, check_daily_quota, log_usage, check_time_window
from ..security.sessions import require_adult, require_admin, RateLimiter, client_ip
from ..services.apps import app_enabled
from ..services.coverstudio import module
from ..services.coverstudio.store import CoverStore, StoreError
from ..tools.media import generate_image, resolve_image_provider, image_permission_error
from ..tools.registry import ToolContext

router = APIRouter(prefix='/cover/v1', tags=['cover-studio'])
admin_router = APIRouter(prefix='/admin/cover-module', tags=['cover-installation'])
pair_limiter = RateLimiter(12, 300)
log = logging.getLogger(__name__)


@lru_cache(maxsize=1)
def store():
    return CoverStore(get_settings().data_dir / 'coverstudio')


def check_user(user):
    if not module.enabled():
        raise HTTPException(404, 'Cover Studio non installato')
    if not user or not user.is_active or user.role == Role.child or not app_enabled(user, 'coverstudio'):
        raise HTTPException(403, 'Cover Studio non abilitato per questo profilo')
    return user


async def browser_user(ctx=Depends(require_adult)):
    return check_user(ctx.user)


async def mobile_user(request: Request, db=Depends(get_db)):
    auth = request.headers.get('authorization', '')
    if not auth.startswith('Bearer cv_') or len(auth) > 150:
        raise HTTPException(401, 'Associa Cover Studio dal tuo profilo FamilOS')
    device = await asyncio.to_thread(store().authenticate, auth[7:])
    if not device:
        raise HTTPException(401, 'Associazione scaduta o revocata')
    return check_user(await db.get(User, device['owner_id']))


class Enrollment(BaseModel):
    pairing_code: str = Field(min_length=20, max_length=128)
    device_name: str = Field(default='iPhone', min_length=1, max_length=80)


class Generation(BaseModel):
    model_config = ConfigDict(extra='forbid')
    request_id: UUID
    prompt: str = Field(min_length=3, max_length=2000)
    style: Literal['illustration', 'photo', 'minimal'] = 'illustration'
    provider: Literal['auto', 'comfyui', 'openai'] = 'auto'
    reference_file_id: str | None = Field(default=None, min_length=32, max_length=32)


@admin_router.get('')
async def module_status(ctx=Depends(require_admin)):
    return {'enabled': module.enabled(), 'bundled': True, 'data_preserved': True}


class ModuleChange(BaseModel):
    model_config = ConfigDict(extra='forbid', strict=True)
    enabled: bool
    confirm_maintenance: bool = False


@admin_router.put('')
async def module_change(body: ModuleChange, request: Request, ctx=Depends(require_admin), db=Depends(get_db)):
    from .updates import recent_admin
    from .auth import audit
    recent_admin(ctx, body.confirm_maintenance)
    result = module.configure(body.enabled)
    await audit(db, 'cover_module', request, ctx.user, 'enabled' if body.enabled else 'disabled')
    return result


@router.post('/devices/pair')
async def pair(request: Request, user=Depends(browser_user)):
    value = await asyncio.to_thread(store().create_pairing, user.id)
    uri = 'familos-cover://pair?' + urlencode({'server': str(request.base_url).rstrip('/'), 'code': value['pairing_code']})
    image = qrcode.make(uri)
    buf = io.BytesIO()
    image.save(buf, format='PNG')
    return {**value, 'enrollment_uri': uri, 'qr_png_data_url': 'data:image/png;base64,' + base64.b64encode(buf.getvalue()).decode()}


@router.post('/devices/enroll')
async def enroll(body: Enrollment, request: Request, db=Depends(get_db)):
    if not module.enabled():
        raise HTTPException(404, 'Cover Studio non installato')
    pair_limiter.check(client_ip(request))
    try:
        result = await asyncio.to_thread(store().enroll, body.pairing_code, body.device_name)
    except StoreError as e:
        raise HTTPException(400, str(e)) from None
    try:
        user = check_user(await db.get(User, result['owner_id']))
    except HTTPException:
        await asyncio.to_thread(store().revoke, result['owner_id'], result['device_id'])
        raise
    return {'device_id': result['device_id'], 'access_token': result['access_token'], 'owner_name': user.display_name}


@router.get('/devices')
async def devices(user=Depends(browser_user)):
    return await asyncio.to_thread(store().devices, user.id)


@router.delete('/devices/{identifier}')
async def revoke(identifier: str, user=Depends(browser_user)):
    await asyncio.to_thread(store().revoke, user.id, identifier)
    return {'revoked': True}


@router.get('/mobile/profile')
async def profile(user=Depends(mobile_user)):
    return {'owner_name': user.display_name}


def generation_policy(user, requested='auto'):
    check_user(user)
    policy = effective_policy(user)
    check_time_window(policy)
    provider = resolve_image_provider(requested)
    if error := image_permission_error(policy, provider):
        raise HTTPException(403, error)
    if not tool_allowed(policy, 'generate_image'):
        raise HTTPException(403, 'Generazione immagini non abilitata per questo profilo')
    if provider == 'openai' and not get_settings().openai_api_key:
        raise HTTPException(409, 'Configura il generatore immagini nelle impostazioni AI di FamilOS')
    if provider == 'comfyui' and not get_settings().comfyui_url and not (get_settings().comfyui_fallback_openai and get_settings().openai_api_key and not image_permission_error(policy, 'openai')):
        raise HTTPException(409, 'Configura ComfyUI nelle impostazioni AI di FamilOS')
    return policy


async def run_generation(owner, identifier):
    if not await asyncio.to_thread(store().running, owner, identifier):
        return
    try:
        async with SessionLocal() as db:
            user = await db.get(User, owner)
            job = await asyncio.to_thread(store().job, owner, identifier)
            policy = generation_policy(user, job['provider'])
            await check_daily_quota(db, user, policy, 'image')
            styles = {'illustration': 'Bold, clean illustration with strong outlines.', 'photo': 'Photographic style with a clear subject and natural colors.', 'minimal': 'Minimal graphic design, a few strong shapes, generous negative space.'}
            prompt = ('Create a square artwork for a circular e-ink phone case. Keep ALL important subjects inside a centered circle of diameter 94% of the canvas. '
                      'White outside the circle. No phone or case mockup, no UI, no watermark. Strong contrast and legible details at 400 pixels. '
                      + styles[job['style']] + '\nUser description: ' + job['prompt'])
            if job['reference_file_id']:
                prompt += '\nEdit the provided reference image according to the user description. Preserve all details the user did not ask to change.'
            result = await asyncio.wait_for(generate_image({'prompt': prompt, 'size': '1024x1024', 'provider': job['provider'], 'reference_file_id': job['reference_file_id']}, ToolContext(user=user, policy=policy, db=db)), timeout=660)
            if result.is_error or not result.artifacts:
                raise HTTPException(502, result.content or 'Il generatore non ha restituito un’immagine')
            asset = await db.get(FileAsset, result.artifacts[0]['file_id'])
            if not asset or asset.owner_id != owner or not asset.mime.startswith('image/'):
                raise RuntimeError('Immagine generata non disponibile')
            usage = result.usage or {}
            await log_usage(db, user, 'image', usage.get('provider', 'openai'), usage.get('model', get_settings().image_model), detail='Cover Studio')
            await asyncio.to_thread(store().finish, owner, identifier, asset.id, provider=usage.get('provider'), fallback_reason=usage.get('fallback_reason'))
    except Exception as e:
        detail = str(e.detail)[:500] if isinstance(e, HTTPException) else 'Creazione interrotta. Controlla i Documenti di FamilOS prima di riprovare.'
        log.warning('Cover Studio generation failed: %s', type(e).__name__)
        await asyncio.to_thread(store().finish, owner, identifier, error=detail)


async def create_generation(body, background, user, db):
    policy = generation_policy(user, body.provider)
    if body.reference_file_id:
        reference = await db.get(FileAsset, body.reference_file_id)
        if not reference or reference.owner_id != user.id or not reference.mime.startswith('image/'):
            raise HTTPException(404, 'Immagine di riferimento non disponibile')
    await check_daily_quota(db, user, policy, 'image')
    prompt = body.prompt.strip()
    if len(prompt) < 3:
        raise HTTPException(400, 'Scrivi una descrizione per l’immagine')
    try:
        job, created = await asyncio.to_thread(store().create_job, user.id, str(body.request_id), prompt, body.style, resolve_image_provider(body.provider), body.reference_file_id)
    except StoreError as e:
        raise HTTPException(409, str(e)) from None
    if created:
        background.add_task(run_generation, user.id, job['id'])
    return job


@router.post('/generate', status_code=202)
async def generate(body: Generation, background: BackgroundTasks, user=Depends(browser_user), db=Depends(get_db)):
    return await create_generation(body, background, user, db)


@router.post('/mobile/generate', status_code=202)
async def mobile_generate(body: Generation, background: BackgroundTasks, user=Depends(mobile_user), db=Depends(get_db)):
    return await create_generation(body, background, user, db)


async def upload_reference(file, user, db):
    import uuid
    data = await file.read(12 * 1024 * 1024 + 1)
    if len(data) > 12 * 1024 * 1024:
        raise HTTPException(413, 'Scegli una foto entro 12 MB')
    def normalize():
        from PIL import Image, ImageOps
        with Image.open(io.BytesIO(data)) as image:
            if image.width * image.height > 25_000_000:
                raise ValueError('Immagine troppo grande')
            image = ImageOps.exif_transpose(image)
            image.thumbnail((1600, 1600))
            output = io.BytesIO(); image.convert('RGB').save(output, format='PNG')
            return output.getvalue()
    try: normalized = await asyncio.to_thread(normalize)
    except Exception: raise HTTPException(400, 'Foto non leggibile: usa un’immagine JPEG, PNG o WebP') from None
    from ..services.quota import ensure_space
    await ensure_space(db, user, len(normalized))
    identifier = uuid.uuid4().hex
    path = get_settings().uploads_dir / (identifier + '.png')
    await asyncio.to_thread(path.write_bytes, normalized)
    asset = FileAsset(id=identifier, family_id=user.family_id, owner_id=user.id, filename='riferimento-cover.png', mime='image/png', size=len(normalized), path=str(path), kind='upload')
    db.add(asset); await db.commit()
    return {'file_id': identifier}


@router.post('/references')
async def reference(file: UploadFile = File(...), user=Depends(browser_user), db=Depends(get_db)):
    return await upload_reference(file, user, db)


@router.post('/mobile/references')
async def mobile_reference(file: UploadFile = File(...), user=Depends(mobile_user), db=Depends(get_db)):
    return await upload_reference(file, user, db)


async def get_job(identifier, user):
    value = await asyncio.to_thread(store().job, user.id, identifier)
    if not value:
        raise HTTPException(404, 'Creazione non trovata')
    return value


@router.get('/jobs/{identifier}')
async def job(identifier: str, user=Depends(browser_user)):
    return await get_job(identifier, user)


@router.get('/mobile/jobs/{identifier}')
async def mobile_job(identifier: str, user=Depends(mobile_user)):
    return await get_job(identifier, user)


@router.get('/images')
async def images(user=Depends(browser_user)):
    return await asyncio.to_thread(store().gallery, user.id)


@router.get('/mobile/images')
async def mobile_images(user=Depends(mobile_user)):
    return await asyncio.to_thread(store().gallery, user.id)


async def image_content(identifier, thumbnail, user, db):
    item = await asyncio.to_thread(store().image, user.id, identifier)
    asset = await db.get(FileAsset, item['file_id']) if item else None
    if not asset or asset.owner_id != user.id or not asset.mime.startswith('image/'):
        raise HTTPException(404, 'Immagine non trovata')
    headers = {'Cache-Control': 'no-store, private'}
    if thumbnail:
        def resize():
            from PIL import Image, ImageOps
            with Image.open(asset.path) as image:
                image = ImageOps.exif_transpose(image)
                image.thumbnail((480, 480))
                output = io.BytesIO()
                image.convert('RGB').save(output, format='JPEG', quality=85)
                return output.getvalue()
        try:
            return Response(await asyncio.to_thread(resize), media_type='image/jpeg', headers=headers)
        except (OSError, ValueError):
            raise HTTPException(404, 'Immagine non disponibile') from None
    return FileResponse(asset.path, media_type=asset.mime, headers=headers)


@router.get('/images/{identifier}/content')
async def content(identifier: str, thumbnail: bool = False, user=Depends(browser_user), db=Depends(get_db)):
    return await image_content(identifier, thumbnail, user, db)


@router.get('/mobile/images/{identifier}/content')
async def mobile_content(identifier: str, thumbnail: bool = False, user=Depends(mobile_user), db=Depends(get_db)):
    return await image_content(identifier, thumbnail, user, db)


@router.delete('/images/{identifier}')
async def remove(identifier: str, user=Depends(browser_user)):
    await asyncio.to_thread(store().remove_image, user.id, identifier)
    return {'removed_from_gallery': True, 'original_in_documents': True}
