"""Only hashes of short-lived pairing codes and revocable device tokens are stored."""
import hashlib
import secrets
import sqlite3
import time
import uuid
from contextlib import contextmanager
from pathlib import Path


class StoreError(ValueError):
    pass


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


class CoverStore:
    def __init__(self, root: Path):
        self.root = root
        root.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.path = root / 'cover.sqlite3'
        with self.connection() as db:
            db.executescript('''
            CREATE TABLE IF NOT EXISTS pairings(code_hash TEXT PRIMARY KEY,owner_id TEXT NOT NULL,expires REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS devices(id TEXT PRIMARY KEY,owner_id TEXT NOT NULL,name TEXT NOT NULL,token_hash TEXT UNIQUE NOT NULL,created REAL NOT NULL,revoked INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS jobs(id TEXT PRIMARY KEY,owner_id TEXT NOT NULL,request_id TEXT NOT NULL,prompt TEXT NOT NULL,style TEXT NOT NULL,status TEXT NOT NULL,created REAL NOT NULL,image_id TEXT,error TEXT,UNIQUE(owner_id,request_id));
            CREATE UNIQUE INDEX IF NOT EXISTS one_active_cover_job ON jobs(owner_id) WHERE status IN ('pending','running');
            CREATE TABLE IF NOT EXISTS images(id TEXT PRIMARY KEY,owner_id TEXT NOT NULL,file_id TEXT NOT NULL,title TEXT NOT NULL,prompt TEXT NOT NULL,style TEXT NOT NULL,created REAL NOT NULL);
            ''')
            if 'provider' not in {r[1] for r in db.execute('PRAGMA table_info(jobs)')}:
                db.execute("ALTER TABLE jobs ADD COLUMN provider TEXT NOT NULL DEFAULT 'auto'")
            if 'reference_file_id' not in {r[1] for r in db.execute('PRAGMA table_info(jobs)')}:
                db.execute('ALTER TABLE jobs ADD COLUMN reference_file_id TEXT')
            columns = {r[1] for r in db.execute('PRAGMA table_info(images)')}
            for name in ('provider', 'fallback_reason'):
                if name not in columns:
                    db.execute(f'ALTER TABLE images ADD COLUMN {name} TEXT')
        self.path.chmod(0o600)

    @contextmanager
    def connection(self):
        db = sqlite3.connect(self.path, timeout=15)
        db.row_factory = sqlite3.Row
        try:
            with db:
                yield db
        finally:
            db.close()

    def create_pairing(self, owner):
        code = secrets.token_urlsafe(32)
        now = time.time()
        with self.connection() as db:
            db.execute('DELETE FROM pairings WHERE owner_id=? OR expires<?', (owner, now))
            db.execute('INSERT INTO pairings VALUES(?,?,?)', (digest(code), owner, now + 300))
        return {'pairing_code': code, 'expires_at': now + 300}

    def enroll(self, code, name):
        token, identifier = 'cv_' + secrets.token_urlsafe(40), uuid.uuid4().hex
        with self.connection() as db:
            db.execute('BEGIN IMMEDIATE')
            row = db.execute('SELECT * FROM pairings WHERE code_hash=? AND expires>?', (digest(code), time.time())).fetchone()
            if not row:
                raise StoreError('QR scaduto o già usato: creane uno nuovo in FamilOS')
            db.execute('DELETE FROM pairings WHERE code_hash=?', (digest(code),))
            db.execute('INSERT INTO devices(id,owner_id,name,token_hash,created) VALUES(?,?,?,?,?)', (identifier, row['owner_id'], name, digest(token), time.time()))
        return {'device_id': identifier, 'owner_id': row['owner_id'], 'access_token': token}

    def authenticate(self, token):
        with self.connection() as db:
            row = db.execute('SELECT id,owner_id,name FROM devices WHERE token_hash=? AND revoked=0', (digest(token),)).fetchone()
            return dict(row) if row else None

    def devices(self, owner):
        with self.connection() as db:
            return [dict(r) for r in db.execute('SELECT id,name,created FROM devices WHERE owner_id=? AND revoked=0 ORDER BY created DESC', (owner,))]

    def revoke(self, owner, identifier):
        with self.connection() as db:
            db.execute('UPDATE devices SET revoked=1 WHERE owner_id=? AND id=?', (owner, identifier))

    def create_job(self, owner, request_id, prompt, style, provider='auto', reference_file_id=None):
        with self.connection() as db:
            db.execute('BEGIN IMMEDIATE')
            old = db.execute('SELECT * FROM jobs WHERE owner_id=? AND request_id=?', (owner, request_id)).fetchone()
            if old:
                if old['prompt'] != prompt or old['style'] != style or old['provider'] != provider or old['reference_file_id'] != reference_file_id:
                    raise StoreError('Richiesta già usata con una descrizione diversa')
                return dict(old), False
            if db.execute("SELECT id FROM jobs WHERE owner_id=? AND status IN ('pending','running')", (owner,)).fetchone():
                raise StoreError('Una creazione è già in corso: attendi il risultato')
            identifier = uuid.uuid4().hex
            db.execute('INSERT INTO jobs(id,owner_id,request_id,prompt,style,status,created,provider,reference_file_id) VALUES(?,?,?,?,?,?,?,?,?)', (identifier, owner, request_id, prompt, style, 'pending', time.time(), provider, reference_file_id))
            return dict(db.execute('SELECT * FROM jobs WHERE id=?', (identifier,)).fetchone()), True

    def job(self, owner, identifier):
        with self.connection() as db:
            row = db.execute('SELECT * FROM jobs WHERE owner_id=? AND id=?', (owner, identifier)).fetchone()
            return dict(row) if row else None

    def running(self, owner, identifier):
        with self.connection() as db:
            return db.execute("UPDATE jobs SET status='running' WHERE owner_id=? AND id=? AND status='pending'", (owner, identifier)).rowcount == 1

    def finish(self, owner, identifier, file_id=None, error=None, provider=None, fallback_reason=None):
        with self.connection() as db:
            row = db.execute('SELECT * FROM jobs WHERE owner_id=? AND id=?', (owner, identifier)).fetchone()
            if not row:
                raise StoreError('Creazione non trovata')
            image_id = uuid.uuid4().hex if file_id else None
            if image_id:
                db.execute('INSERT INTO images(id,owner_id,file_id,title,prompt,style,created,provider,fallback_reason) VALUES(?,?,?,?,?,?,?,?,?)', (image_id, owner, file_id, row['prompt'][:100], row['prompt'], row['style'], time.time(), provider, fallback_reason))
            db.execute('UPDATE jobs SET status=?,image_id=?,error=? WHERE owner_id=? AND id=?', ('completed' if file_id else 'failed', image_id, error, owner, identifier))

    def recover(self):
        with self.connection() as db:
            db.execute("UPDATE jobs SET status='failed',error='Il server è stato riavviato durante la creazione. Controlla i Documenti prima di riprovare.' WHERE status IN ('pending','running')")

    def gallery(self, owner):
        with self.connection() as db:
            return [dict(r) for r in db.execute('SELECT * FROM images WHERE owner_id=? ORDER BY created DESC LIMIT 200', (owner,))]

    def image(self, owner, identifier):
        with self.connection() as db:
            row = db.execute('SELECT * FROM images WHERE owner_id=? AND id=?', (owner, identifier)).fetchone()
            return dict(row) if row else None

    def remove_image(self, owner, identifier):
        with self.connection() as db:
            db.execute('DELETE FROM images WHERE owner_id=? AND id=?', (owner, identifier))
