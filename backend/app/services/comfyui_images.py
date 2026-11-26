"""Local FLUX.2 Klein inference using only stock ComfyUI nodes.

Protocol: Comfy-Org/ComfyUI script_examples/websockets_api_example.py.
The administrator configures the server; clients cannot supply arbitrary URLs or workflows.
"""
import asyncio
import io
import json
from contextlib import asynccontextmanager
import logging
import secrets
import time
import uuid
from urllib.parse import urlsplit, urlencode

import httpx
from PIL import Image

from ..config import get_settings
log = logging.getLogger(__name__)


class LocalImageUnavailable(RuntimeError):
    """A confirmed local availability failure; never an ambiguous accepted job."""


def server_url():
    value = get_settings().comfyui_url.rstrip('/')
    parts = urlsplit(value)
    if parts.scheme not in ('http', 'https') or not parts.hostname or parts.username or parts.password or parts.query or parts.fragment:
        raise ValueError('Configura un indirizzo HTTP o HTTPS valido per ComfyUI')
    return value


def workflow(prompt, width=1024, height=1024, reference_name=None):
    s = get_settings()
    graph = {
        '1': {'class_type': 'UNETLoader', 'inputs': {'unet_name': s.comfyui_unet, 'weight_dtype': 'default'}},
        '2': {'class_type': 'CLIPLoader', 'inputs': {'clip_name': s.comfyui_clip, 'type': 'flux2', 'device': 'default'}},
        '3': {'class_type': 'VAELoader', 'inputs': {'vae_name': s.comfyui_vae}},
        '4': {'class_type': 'CLIPTextEncode', 'inputs': {'text': prompt, 'clip': ['2', 0]}},
        '5': {'class_type': 'EmptyFlux2LatentImage', 'inputs': {'width': width, 'height': height, 'batch_size': 1}},
        '6': {'class_type': 'BasicGuider', 'inputs': {'model': ['1', 0], 'conditioning': ['4', 0]}},
        '7': {'class_type': 'RandomNoise', 'inputs': {'noise_seed': secrets.randbits(53)}},
        '8': {'class_type': 'KSamplerSelect', 'inputs': {'sampler_name': 'euler'}},
        '9': {'class_type': 'Flux2Scheduler', 'inputs': {'steps': 4, 'width': width, 'height': height}},
        '10': {'class_type': 'SamplerCustomAdvanced', 'inputs': {'noise': ['7', 0], 'guider': ['6', 0], 'sampler': ['8', 0], 'sigmas': ['9', 0], 'latent_image': ['5', 0]}},
        '11': {'class_type': 'VAEDecode', 'inputs': {'samples': ['10', 0], 'vae': ['3', 0]}},
        '12': {'class_type': 'SaveImage', 'inputs': {'images': ['11', 0], 'filename_prefix': 'FamilOS/' + uuid.uuid4().hex}},
    }
    if reference_name:
        graph.update({
            '13': {'class_type': 'LoadImage', 'inputs': {'image': reference_name}},
            '14': {'class_type': 'ImageScaleToTotalPixels', 'inputs': {'image': ['13', 0], 'upscale_method': 'lanczos', 'megapixels': 1.0, 'resolution_steps': 16}},
            '15': {'class_type': 'VAEEncode', 'inputs': {'pixels': ['14', 0], 'vae': ['3', 0]}},
            '16': {'class_type': 'ReferenceLatent', 'inputs': {'conditioning': ['4', 0], 'latent': ['15', 0]}},
        })
        graph['6']['inputs']['conditioning'] = ['16', 0]
    return graph


async def probe():
    async with httpx.AsyncClient(timeout=10, follow_redirects=False, trust_env=False) as client:
        r = await client.get(server_url() + '/object_info')
        r.raise_for_status()
        info = r.json()
    s = get_settings()
    expected = [('UNETLoader', 'unet_name', s.comfyui_unet), ('CLIPLoader', 'clip_name', s.comfyui_clip), ('VAELoader', 'vae_name', s.comfyui_vae)]
    for node, name, value in expected:
        choices = info.get(node, {}).get('input', {}).get('required', {}).get(name, [[]])[0]
        if value not in choices:
            raise ValueError(f'Modello ComfyUI non disponibile: {value}')
    for node in {n['class_type'] for n in workflow('probe').values()}:
        if node not in info:
            raise ValueError(f'Nodo ComfyUI non disponibile: {node}')
    return {'ok': True, 'detail': 'ComfyUI collegato · ' + s.comfyui_unet}


@asynccontextmanager
async def progress_socket(base, client_id):
    from websockets.asyncio.client import connect
    parts = urlsplit(base)
    url = parts._replace(scheme='wss' if parts.scheme == 'https' else 'ws', path=parts.path.rstrip('/') + '/ws', query=urlencode({'clientId': client_id})).geturl()
    socket = None
    try:
        socket = await connect(url, open_timeout=15, max_size=4 * 1024 * 1024, proxy=None)
    except (OSError, TimeoutError):
        pass  # HTTP history remains a supported fallback for servers without WebSockets.
    try:
        yield socket
    finally:
        if socket is not None:
            await socket.close()


async def download_image(client, base, item):
    async with client.stream('GET', base + '/view', params={'filename': item['filename'], 'subfolder': item.get('subfolder', ''), 'type': item.get('type', 'output')}) as download:
        download.raise_for_status()
        raw = bytearray()
        async for chunk in download.aiter_bytes():
            raw.extend(chunk)
            if len(raw) > 32 * 1024 * 1024:
                raise ValueError('Immagine ComfyUI troppo grande')
    def normalize():
        with Image.open(io.BytesIO(raw)) as image:
            if image.width * image.height > 16_000_000:
                raise ValueError('Immagine ComfyUI troppo grande')
            output = io.BytesIO()
            image.convert('RGB').save(output, format='PNG')
            return output.getvalue()
    return await asyncio.to_thread(normalize)


async def generate(prompt, size, reference=None):
    dimensions = {'1024x1024': (1024, 1024), '1024x1536': (1024, 1536), '1536x1024': (1536, 1024)}
    if size not in dimensions:
        raise ValueError('Formato immagine non supportato')
    try: base = server_url()
    except ValueError as exc: raise LocalImageUnavailable('ComfyUI non configurato') from exc
    width, height = dimensions[size]
    client_id = str(uuid.uuid4())
    async with httpx.AsyncClient(timeout=30, follow_redirects=False, trust_env=False) as client:
        try:
            health = await client.get(base + '/system_stats', timeout=5)
            health.raise_for_status()
        except (httpx.ConnectError, httpx.ConnectTimeout, httpx.ReadTimeout) as exc:
            raise LocalImageUnavailable('ComfyUI non raggiungibile') from exc
        except httpx.HTTPStatusError as exc:
            raise LocalImageUnavailable('ComfyUI momentaneamente non disponibile') from exc
        return await _execute(client, base, client_id, prompt, width, height, reference)


async def _execute(client, base, client_id, prompt, width, height, reference):
    async with progress_socket(base, client_id) as socket:
        reference_name = None
        if reference is not None:
            upload = await client.post(base + '/upload/image', data={'type': 'input', 'overwrite': 'false'}, files={'image': ('familos-' + uuid.uuid4().hex + '.png', reference, 'image/png')})
            upload.raise_for_status()
            value = upload.json()
            reference_name = '/'.join(part for part in [value.get('subfolder', ''), value['name']] if part)
        try:
            response = await client.post(base + '/prompt', json={'prompt': workflow(prompt, width, height, reference_name), 'client_id': client_id})
        except (httpx.ConnectError, httpx.ConnectTimeout) as exc:
            raise LocalImageUnavailable('ComfyUI non raggiungibile') from exc
        if response.status_code != 200:
            raise ValueError('ComfyUI ha rifiutato il workflow: verifica modelli e nodi nelle impostazioni')
        queued = response.json()
        if queued.get('node_errors') or not queued.get('prompt_id'):
            raise ValueError('Workflow ComfyUI non valido per i modelli configurati')
        prompt_id = queued['prompt_id']
        log.info('ComfyUI accepted FamilOS prompt %s', prompt_id)
        deadline = time.monotonic() + 600
        while time.monotonic() < deadline:
            images = []
            if socket is not None:
                try:
                    message = await asyncio.wait_for(socket.recv(), timeout=2)
                    if isinstance(message, str):
                        event = json.loads(message)
                        details = event.get('data', {})
                        if details.get('prompt_id') == prompt_id:
                            if event.get('type') in ('execution_start', 'executed', 'execution_error', 'execution_interrupted'):
                                log.info('ComfyUI FamilOS event %s node %s', event.get('type'), details.get('node'))
                            if event.get('type') in ('execution_error', 'execution_interrupted'):
                                if event.get('type') == 'execution_error' and ('OutOfMemory' in str(details.get('exception_type')) or 'out of memory' in str(details.get('exception_message')).lower()):
                                    raise LocalImageUnavailable('Risorse GPU di FLUX momentaneamente non disponibili')
                                raise ValueError('ComfyUI ha interrotto la generazione: ' + str(details.get('exception_message', 'controlla la console'))[:180])
                            if event.get('type') == 'executed' and str(details.get('node')) == '12':
                                images = details.get('output', {}).get('images', [])
                except TimeoutError:
                    pass
                except (OSError, EOFError):
                    socket = None
            if not images:
                response = await client.get(base + '/history/' + prompt_id)
                response.raise_for_status()
                result = response.json().get(prompt_id)
                if result:
                    status = result.get('status', {})
                    if status.get('status_str') == 'error':
                        raise ValueError('ComfyUI non ha completato l’immagine: controlla la sua console')
                    images = result.get('outputs', {}).get('12', {}).get('images', [])
                    if status.get('completed') and not images:
                        raise ValueError('ComfyUI ha completato il workflow senza un’immagine')
            if images:
                return await download_image(client, base, images[0])
            if socket is None:
                await asyncio.sleep(2)
    raise TimeoutError('ComfyUI sta impiegando troppo tempo. Controlla la sua coda prima di riprovare.')
