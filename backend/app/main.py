import asyncio
import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import select

from .api import game_rooms, games, admin, approvals, artifacts, auth, chat, events, files, messaging, push, wellknown, native_app, folders, google_auth, projects, shares, tts, mail, sync
from .config import get_settings
from .db import SessionLocal, init_db
from .models import AgeGroup, Family, Role, User
from .security.passwords import hash_secret
from .services import settings_store
from .tools.mcp_client import mcp_manager

settings = get_settings()
logging.basicConfig(level=settings.log_level.upper())
# Remote page URLs may contain searches or credentials in query strings.
logging.getLogger("httpx").setLevel(logging.WARNING)
log = logging.getLogger("familai")


async def bootstrap_admin() -> None:
    async with SessionLocal() as db:
        if (await db.execute(select(User.id).limit(1))).scalar_one_or_none():
            return
        if settings.cookie_secure and (len(settings.admin_password) < 12 or settings.admin_password == "change-me-before-production"):
            raise RuntimeError("Imposta ADMIN_PASSWORD personale di almeno 12 caratteri prima dell'avvio")
        fam = Family(name=settings.family_name)
        db.add(fam)
        await db.flush()
        db.add(User(family_id=fam.id, email=settings.admin_email.lower(), username="admin",
                    display_name=settings.admin_name, avatar="👨‍💻", role=Role.admin, age_group=AgeGroup.adult,
                    password_hash=hash_secret(settings.admin_password)))
        await db.commit()
        log.warning("Creato amministratore iniziale %s — cambia la password e registra una passkey!", settings.admin_email)


@asynccontextmanager
async def lifespan(app: FastAPI):
    if settings.cookie_secure and (len(settings.secret_key) < 32 or settings.secret_key == "change-me-before-production"):
        raise RuntimeError("Imposta SECRET_KEY casuale (almeno 32 caratteri) prima dell'avvio HTTPS")
    from .services import backup as _backup
    try:
        _backup.apply_pending()   # ripristino richiesto dal pannello: va fatto prima di aprire il DB
    except Exception:
        log.exception("Ripristino del backup fallito: continuo con i dati attuali")
    await init_db()
    await bootstrap_admin()
    async with SessionLocal() as db:
        await settings_store.apply(db)   # chiavi/modelli salvati dal pannello admin
    try:
        from .services import workspace as _ws
        async with SessionLocal() as db:
            n = await _ws.backfill_chat_folders(db)   # file di chat gia' esistenti -> Documenti > CHAT > <titolo>
            if n:
                log.info("Cartella CHAT: sistemati %d file di conversazioni esistenti", n)
    except Exception:
        log.exception("Sistemazione della cartella CHAT fallita (continuo)")
    from .api.installation import apply_runtime
    apply_runtime()
    from .api.cover import store as cover_store
    await asyncio.to_thread(cover_store().recover)
    await mcp_manager.start()
    from .services.security_alerts import worker
    from contextlib import suppress
    alerts = asyncio.create_task(worker())
    from .services.browser_reviews import worker_loop
    browser_checks = asyncio.create_task(worker_loop())
    from .api.wellness import processing_loop
    wellness_checks = asyncio.create_task(processing_loop())
    try:
        yield
    finally:
        wellness_checks.cancel()
        with suppress(asyncio.CancelledError):
            await wellness_checks
        browser_checks.cancel()
        with suppress(asyncio.CancelledError):
            await browser_checks
        alerts.cancel()
        with suppress(asyncio.CancelledError):
            await alerts
        await mcp_manager.stop()


from pathlib import Path as _P

_VERSION = next((p.read_text().strip() for p in (_P("VERSION"), _P("../VERSION"), _P("/app/VERSION")) if p.exists()), "dev")
app = FastAPI(title="FamilOS", version=_VERSION, lifespan=lifespan, docs_url="/api/docs", openapi_url="/api/openapi.json")

class DevelopmentCORS(CORSMiddleware):
    async def __call__(self, scope, receive, send):
        # App capabilities are checked by the gateway, including CORS preflight.
        if scope.get('type') == 'http' and scope.get('path','').startswith('/api/app-gateway/'):
            return await self.app(scope, receive, send)
        return await super().__call__(scope, receive, send)

if not settings.cookie_secure:  # solo sviluppo: frontend Vite su un'altra porta
    app.add_middleware(DevelopmentCORS, allow_origins=["http://localhost:5173"], allow_credentials=True,
                       allow_methods=["*"], allow_headers=["*"])

from .services import activity as _activity  # noqa: E402

app.middleware("http")(_activity.middleware)   # registro attivita' (Organizzazione › Log)


@app.middleware("http")
async def private_response_cache(request, call_next):
    response = await call_next(request)
    if request.url.path.startswith(("/api/auth/", "/api/admin/", "/api/mail/", "/api/wellness/", "/api/cover/")):
        response.headers["Cache-Control"] = "no-store, private"
    return response

for r in (game_rooms.router, games.router, auth.router, google_auth.router, chat.router, projects.router, shares.router, admin.router, artifacts.router, tts.router, approvals.router, mail.router, folders.router, push.router, native_app.router, messaging.router, events.router, sync.router):
    app.include_router(r, prefix="/api")
from .api import branding, installation, education, browser, parental, lockscreen, app_access, updates
from .api import remote_browser
app.include_router(remote_browser.router, prefix="/api")
from .api import browser_approvals
app.include_router(browser_approvals.router, prefix="/api")
app.include_router(browser_approvals.parent_router, prefix="/api")
app.include_router(updates.router, prefix="/api")
from .api import installed_apps
app.include_router(installed_apps.router, prefix="/api")
from .api import cover
app.include_router(cover.router, prefix="/api")
app.include_router(cover.admin_router, prefix="/api")
from .api import wellness, wellness_module
app.include_router(wellness.router, prefix="/api")
app.include_router(wellness_module.router, prefix="/api")
app.include_router(app_access.router, prefix="/api")
app.include_router(branding.router, prefix="/api")
app.include_router(education.router, prefix="/api")
app.include_router(browser.router, prefix="/api")
app.include_router(parental.router, prefix="/api")
app.include_router(lockscreen.router, prefix="/api")
app.include_router(installation.router, prefix="/api")
app.include_router(files.router, prefix="/api")   # /api/files (upload/lista)
app.include_router(files.router)                  # /files/{id} (download inline, dietro Caddy)
app.include_router(wellknown.router)              # /.well-known/* (app nativa: passkey e link nell'app)


@app.get("/api/health")
async def health():
    return {"status": "ok", "version": app.version}
