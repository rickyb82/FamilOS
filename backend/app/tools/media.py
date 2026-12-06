"""Shared image generation for chat and Cover Studio: OpenAI or local ComfyUI."""
import base64
import uuid
from ..config import get_settings
from ..models import FileAsset
from .registry import ToolContext, ToolResult, register

settings = get_settings()

def resolve_image_provider(requested='auto'):
    provider = requested if requested != 'auto' else settings.image_provider
    if provider == 'auto':
        provider = 'comfyui' if settings.comfyui_url else 'openai'
    if provider not in ('openai', 'comfyui'):
        raise ValueError('Provider immagini non supportato')
    return provider


def image_permission_error(policy, provider):
    if provider not in policy.get('allowed_image_providers', ['openai', 'comfyui']):
        return 'Provider immagini non abilitato per il tuo profilo'
    if provider == 'openai' and (not policy.get('cloud_allowed', True) or 'openai' not in policy.get('allowed_providers', ['openai'])):
        return 'Le immagini cloud non sono abilitate per il tuo profilo'
    return None


@register("generate_image", "Genera un’immagine con l’AI configurata in FamilOS: FLUX locale su ComfyUI oppure OpenAI. Puoi scegliere il provider.",
    {"type":"object","properties":{"prompt":{"type":"string"},"reference_file_id":{"type":"string","description":"ID di una propria immagine da modificare. FLUX ha priorità; OpenAI solo su scelta manuale o fallback autorizzato. Descrivi cambiamenti e resa desiderata."},"provider":{"type":"string","enum":["auto","comfyui","openai"]},"size":{"type":"string","enum":["1024x1024","1024x1536","1536x1024"]}},"required":["prompt"]},
    usage_kind="image")
async def generate_image(args: dict, ctx: ToolContext) -> ToolResult:
    try: provider = resolve_image_provider(args.get('provider') or 'auto')
    except ValueError as error: return ToolResult(str(error), is_error=True)
    if error := image_permission_error(ctx.policy, provider):
        return ToolResult(error, is_error=True)
    if provider == 'openai' and not settings.openai_api_key:
        return ToolResult('Configura OpenAI per generare immagini.', is_error=True)
    if provider == 'comfyui' and not settings.comfyui_url and not settings.comfyui_fallback_openai:
        return ToolResult('Configura ComfyUI nelle impostazioni AI di FamilOS.', is_error=True)
    reference = None
    if reference_id := args.get('reference_file_id'):
        asset = await ctx.db.get(FileAsset, reference_id)
        if not asset or asset.owner_id != ctx.user.id or not asset.mime.startswith('image/'):
            return ToolResult('Immagine di riferimento non disponibile per il tuo profilo.', is_error=True)
        from pathlib import Path
        import asyncio
        path = Path(asset.path)
        if not path.is_file() or path.stat().st_size > 16 * 1024 * 1024:
            return ToolResult('Immagine di riferimento non disponibile o troppo grande.', is_error=True)
        # Normalize/strip metadata even for an image uploaded through Documents.
        def normalize_reference():
            import io
            from PIL import Image, ImageOps
            with Image.open(path) as image:
                if image.width * image.height > 25_000_000:
                    raise ValueError('Immagine di riferimento troppo grande')
                image = ImageOps.exif_transpose(image)
                image.thumbnail((1600, 1600))
                output = io.BytesIO(); image.convert('RGB').save(output, format='PNG')
                return output.getvalue()
        try: reference = await asyncio.to_thread(normalize_reference)
        except Exception: return ToolResult('Immagine di riferimento non leggibile.', is_error=True)
    prompt = str(args.get("prompt", "")).strip()
    if not prompt:
        return ToolResult("Descrizione vuota", is_error=True)
    if ctx.policy.get("moderation"):
        prompt = "Illustrazione sicura e adatta ai bambini. " + prompt
    try:
        fallback_reason = None
        if provider == 'comfyui':
            from ..services.comfyui_images import generate, LocalImageUnavailable
            try:
                if reference is None:
                    data = await generate(prompt, args.get('size') or '1024x1024')
                else:
                    data = await generate(prompt, args.get('size') or '1024x1024', reference=reference)
                model = settings.comfyui_unet
            except LocalImageUnavailable as exc:
                if not settings.comfyui_fallback_openai:
                    return ToolResult(str(exc) + '. Fallback OpenAI disattivato.', is_error=True)
                if denied := image_permission_error(ctx.policy, 'openai'):
                    return ToolResult(str(exc) + '. ' + denied, is_error=True)
                if not settings.openai_api_key:
                    return ToolResult(str(exc) + '. Configura OpenAI per abilitare il fallback.', is_error=True)
                fallback_reason = str(exc)
                provider = 'openai'
        if provider == 'openai':
            from openai import AsyncOpenAI
            client = AsyncOpenAI(api_key=settings.openai_api_key)
            if reference is None:
                response = await client.images.generate(model=settings.image_model, prompt=prompt, size=args.get("size") or "1024x1024", n=1)
            else:
                response = await client.images.edit(model=settings.image_model, image=('reference.png', reference, 'image/png'), prompt=prompt, size=args.get("size") or "1024x1024", n=1)
            encoded = response.data[0].b64_json
            if not encoded:
                return ToolResult("OpenAI non ha restituito l'immagine.", is_error=True)
            data = base64.b64decode(encoded)
            model = settings.image_model
        from ..services.quota import ensure_space
        await ensure_space(ctx.db, ctx.user, len(data))
        identifier = uuid.uuid4().hex
        path = settings.generated_dir / f"{identifier}.png"
        path.write_bytes(data)
        asset = FileAsset(id=identifier, family_id=ctx.user.family_id, owner_id=ctx.user.id,
            project_id=ctx.project_id, conversation_id=ctx.conversation_id, filename="immagine.png",
            mime="image/png", size=len(data), path=str(path), kind="generated")
        from ..services import workspace
        await workspace.place_in_conversation(ctx.db, asset)
        ctx.db.add(asset)
        await ctx.db.commit()
        message = 'FLUX non disponibile: immagine creata con OpenAI.' if fallback_reason else 'Immagine creata con ' + ('FLUX locale su ComfyUI.' if provider == 'comfyui' else 'OpenAI.')
        return ToolResult(message, artifacts=[{"type":"image","file_id":identifier,"url":f"/files/{identifier}","mime":"image/png"}],
            usage={"provider":provider,"model":model,"detail":"immagine (fallback da FLUX)" if fallback_reason else "immagine", "fallback_reason":fallback_reason})
    except Exception as error:
        return ToolResult(f"Generazione immagine non riuscita: {error}", is_error=True)
