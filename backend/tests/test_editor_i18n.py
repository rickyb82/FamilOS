"""Le traduzioni degli editor nella build (extras/artcraft/fetch-i18n.sh, Dockerfile.web, Dockerfile.cli).

WordCraft e PdfCraft non portano piu' le traduzioni nel proprio repository: le incorporano da
storytold/craft-i18n, al commit del loro `craft-i18n.rev`, solo se la build passa CRAFT_I18N_DIR. Senza, l'editor esce in
inglese (successo con l'aggiornamento del 16 novembre 2026). Lo script e' eseguito davvero, contro un repository git
locale che fa da craft-i18n.

Le frasi italiane che quel commit non ha ancora stanno in extras/artcraft/i18n-it/<app>.tsv e si aggiungono al catalogo
scaricato prima della compilazione (`fetch-i18n.sh --extra`): in fondo a questo file le prove di quel passo e dei file."""
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ARTCRAFT = Path(__file__).resolve().parents[2] / "extras" / "artcraft"
SCRIPT = ARTCRAFT / "fetch-i18n.sh"

pytestmark = pytest.mark.skipif(not shutil.which("git"), reason="serve git")


def clean_env(**extra: str) -> dict[str, str]:
    """Niente GIT_* ereditato: lanciati da un hook di git (GIT_DIR, GIT_INDEX_FILE…) i comandi qui sotto scriverebbero
    nel repository di chi sta lavorando invece che in quello di prova."""
    return {"PATH": "/usr/local/bin:/usr/bin:/bin", "HOME": "/nonexistent", "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null", **extra}


def git(cwd: Path, *args: str) -> str:
    done = subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false",
                           *args], cwd=cwd, capture_output=True, text=True, check=True, env=clean_env())
    return done.stdout.strip()


@pytest.fixture
def upstream(tmp_path: Path) -> tuple[Path, str, str]:
    """Un craft-i18n finto con due commit: il primo (quello fissato dall'app) e uno piu' recente."""
    repo = tmp_path / "craft-i18n"
    (repo / "locales" / "it").mkdir(parents=True)
    (repo / "language-data" / "en").mkdir(parents=True)
    git(repo, "init", "-q", "-b", "main")
    # come GitHub: si puo' chiedere un commit raggiungibile anche se non e' la punta di un ramo
    git(repo, "config", "uploadpack.allowReachableSHA1InWant", "true")
    (repo / "locales" / "it" / "common.tsv").write_text("\tSave\tSalva\n")
    (repo / "locales" / "it" / "wordcraft.tsv").write_text("\tParagraph\tParagrafo\n")
    (repo / "language-data" / "en" / "words.txt").write_text("word\n")
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "first")
    pinned = git(repo, "rev-parse", "HEAD")
    (repo / "locales" / "it" / "wordcraft.tsv").write_text("\tParagraph\tParagrafo\n\tFont\tCarattere\n")
    git(repo, "commit", "-q", "-am", "second")
    return repo, pinned, git(repo, "rev-parse", "HEAD")


def fetch(app: Path, dest: Path, repo: Path, shell: str = "sh", **extra: str) -> subprocess.CompletedProcess:
    env = clean_env(I18N_REPO=repo.as_uri(), **extra)
    # in una cartella vuota: un file creato per sbaglio da git (un'opzione arrivata dal commit) si vedrebbe li'
    cwd = app.parent / "cwd"
    cwd.mkdir(exist_ok=True)
    return subprocess.run([shell, str(SCRIPT), str(app), str(dest)], capture_output=True, text=True, env=env, cwd=cwd)


def app_with(tmp_path: Path, rev: str | None) -> Path:
    app = tmp_path / "app"
    app.mkdir()
    if rev is not None:
        (app / "craft-i18n.rev").write_text(rev + "\n")
    return app


def test_the_pinned_commit_is_what_the_build_gets(tmp_path, upstream):
    repo, pinned, newest = upstream
    dest = tmp_path / "out"
    done = fetch(app_with(tmp_path, pinned), dest, repo)
    assert done.returncode == 0, done.stdout + done.stderr
    assert git(dest, "rev-parse", "HEAD") == pinned != newest
    # il commit dell'app, non l'ultimo: la riga aggiunta dopo non c'e'
    assert (dest / "locales" / "it" / "wordcraft.tsv").read_text() == "\tParagraph\tParagrafo\n"
    assert (dest / "locales" / "it" / "common.tsv").is_file() and (dest / "language-data" / "en" / "words.txt").is_file()
    assert pinned in done.stdout and "scaricato" in done.stdout


def test_an_app_with_its_own_translations_downloads_nothing(tmp_path, upstream):
    repo, _pinned, _newest = upstream
    dest = tmp_path / "out"
    app = app_with(tmp_path, None)
    # un build.rs che non c'entra con le traduzioni, come in GridCraft o IdeaCraft
    (app / "crates" / "ui-egui").mkdir(parents=True)
    (app / "crates" / "ui-egui" / "build.rs").write_text('fn main() { println!("cargo::rerun-if-changed=build.rs"); }\n')
    done = fetch(app, dest, repo)
    assert done.returncode == 0 and not dest.exists()
    assert "nessun craft-i18n.rev" in done.stdout


@pytest.mark.parametrize("where", ["crates/ui-egui", "apps/wordcraft-web"])
def test_an_app_that_reads_the_folder_but_lost_its_pin_stops_the_build(tmp_path, upstream, where):
    """Il file del commit spostato o rinominato a monte: senza questo controllo la build uscirebbe in inglese in silenzio."""
    repo, _pinned, _newest = upstream
    dest = tmp_path / "out"
    app = app_with(tmp_path, None)
    (app / where).mkdir(parents=True)
    (app / where / "build.rs").write_text('fn main() { let _ = std::env::var_os("CRAFT_I18N_DIR"); }\n')
    done = fetch(app, dest, repo)
    assert done.returncode == 1 and not dest.exists()
    assert "legge CRAFT_I18N_DIR ma non ha craft-i18n.rev" in done.stdout


NOT_A_COMMIT = ["main", "e56d262", "--upload-pack=touch x", "E56D26244BBAC099BFD42E23FB12F78A4BE418A7",
                "e56d26244bbac099bfd42e23fb12f78a4be418a7 --depth=2", "g" * 40, "a" * 41, "a" * 39 + "\\",
                "refs/heads/main" + "a" * 25, "é" * 20]


@pytest.mark.parametrize("rev", ["", *NOT_A_COMMIT])
def test_only_a_full_commit_id_in_the_apps_file_is_accepted(tmp_path, upstream, rev):
    repo, _pinned, _newest = upstream
    dest = tmp_path / "out"
    done = fetch(app_with(tmp_path, rev), dest, repo)
    assert done.returncode == 1 and not dest.exists()
    assert "non e' un commit" in done.stdout
    assert list((tmp_path / "cwd").iterdir()) == []


@pytest.mark.skipif(not shutil.which("bash"), reason="serve bash")
@pytest.mark.parametrize("rev", ["E56D26244BBAC099BFD42E23FB12F78A4BE418A7", "é" * 20, "refs/heads/main" + "a" * 25])
def test_the_check_is_the_same_under_bash_in_a_utf8_locale(tmp_path, upstream, rev):
    """In una localizzazione UTF-8 `[0-9a-f]` di bash puo' comprendere altre lettere: lo script si mette in LC_ALL=C."""
    repo, _pinned, _newest = upstream
    dest = tmp_path / "out"
    done = fetch(app_with(tmp_path, rev), dest, repo, shell="bash", LANG="en_US.UTF-8", LC_COLLATE="en_US.UTF-8")
    assert done.returncode == 1 and not dest.exists() and "non e' un commit" in done.stdout


def test_a_value_with_a_backslash_is_reported_as_it_is(tmp_path, upstream):
    repo, _pinned, _newest = upstream
    done = fetch(app_with(tmp_path, "a" * 38 + "\\n"), tmp_path / "out", repo)
    assert done.returncode == 1 and "'" + "a" * 38 + "\\n' non e' un commit" in done.stdout


def test_a_missing_source_folder_is_an_error_and_not_an_app_with_its_own_translations(tmp_path, upstream):
    repo, _pinned, _newest = upstream
    (tmp_path / "cwd").mkdir()
    done = fetch(tmp_path / "missing", tmp_path / "out", repo)
    assert done.returncode == 1 and "non e' una cartella" in done.stdout and not (tmp_path / "out").exists()


def test_a_commit_that_cannot_be_fetched_stops_the_build(tmp_path, upstream):
    repo, _pinned, _newest = upstream
    dest = tmp_path / "out"
    done = fetch(app_with(tmp_path, "0" * 40), dest, repo)
    assert done.returncode == 1 and "non riesco a scaricare" in done.stdout
    # chi aggiorna deve capire se riprovare serve: la rete, oppure un commit che in quel repository non c'e'
    assert "basta riprovare" in done.stdout and "va corretto craft-i18n.rev" in done.stdout


def hostile(tmp_path: Path, change) -> tuple[Path, str]:
    """Un craft-i18n con dentro qualcosa che un commit onesto non ha."""
    repo = tmp_path / "hostile"
    (repo / "locales" / "it").mkdir(parents=True)
    git(repo, "init", "-q", "-b", "main")
    git(repo, "config", "uploadpack.allowReachableSHA1InWant", "true")
    (repo / "locales" / "it" / "common.tsv").write_text("@id\tlanguage.name\tItaliano\n")
    change(repo)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "x")
    return repo, git(repo, "rev-parse", "HEAD")


def test_a_commit_with_a_symlink_is_refused(tmp_path):
    """include_str! seguirebbe il collegamento: un file qualunque del container finirebbe nel wasm servito a tutti."""
    secret = tmp_path / "secret.txt"
    secret.write_text("not for the public wasm\n")
    repo, rev = hostile(tmp_path, lambda r: (r / "locales" / "it" / "wordcraft.tsv").symlink_to(secret))
    dest = tmp_path / "out"
    done = fetch(app_with(tmp_path, rev), dest, repo)
    assert done.returncode == 1 and "collegamenti, sottomoduli o nomi di file non ammessi" in done.stdout
    assert not (dest / "locales").exists()


@pytest.mark.parametrize("name", ["bad\nname.tsv", 'quo"te.tsv', "back\\slash.tsv"])
def test_a_commit_with_a_file_name_that_could_write_a_cargo_directive_is_refused(tmp_path, name):
    repo, rev = hostile(tmp_path, lambda r: (r / "locales" / "it" / name).write_text("x\n"))
    dest = tmp_path / "out"
    done = fetch(app_with(tmp_path, rev), dest, repo)
    assert done.returncode == 1 and "nomi di file non ammessi" in done.stdout and not (dest / "locales").exists()


def test_ordinary_names_with_spaces_and_accents_are_accepted(tmp_path):
    def change(r: Path) -> None:
        (r / "language-data" / "it").mkdir(parents=True)
        (r / "language-data" / "it" / "LICENSE città vecchia (2024).txt").write_text("ok\n")
        script = r / "tools.sh"
        script.write_text("#!/bin/sh\n")
        script.chmod(0o755)
    repo, rev = hostile(tmp_path, change)
    dest = tmp_path / "out"
    done = fetch(app_with(tmp_path, rev), dest, repo)
    assert done.returncode == 0, done.stdout + done.stderr
    assert (dest / "language-data" / "it" / "LICENSE città vecchia (2024).txt").read_text() == "ok\n"


def test_a_checkout_without_locales_stops_the_build(tmp_path):
    repo = tmp_path / "other"
    repo.mkdir()
    git(repo, "init", "-q", "-b", "main")
    git(repo, "config", "uploadpack.allowReachableSHA1InWant", "true")
    (repo / "README.md").write_text("not craft-i18n\n")
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "x")
    done = fetch(app_with(tmp_path, git(repo, "rev-parse", "HEAD")), tmp_path / "out", repo)
    assert done.returncode == 1 and "non contiene la cartella locales" in done.stdout


def test_nothing_is_written_over_an_existing_folder(tmp_path, upstream):
    repo, pinned, _newest = upstream
    dest = tmp_path / "out"
    dest.mkdir()
    (dest / "mine.txt").write_text("keep\n")
    done = fetch(app_with(tmp_path, pinned), dest, repo)
    assert done.returncode == 1 and "non e' vuota" in done.stdout
    assert sorted(p.name for p in dest.iterdir()) == ["mine.txt"] and (dest / "mine.txt").read_text() == "keep\n"


def check(i18n: Path, dist: Path) -> subprocess.CompletedProcess:
    return subprocess.run(["sh", str(SCRIPT), "--check", str(i18n), str(dist)], capture_output=True, text=True, env=clean_env())


def built(tmp_path: Path, *wasm: bytes) -> Path:
    dist = tmp_path / "dist"
    dist.mkdir()
    for n, content in enumerate(wasm):
        (dist / f"app-{n}_bg.wasm").write_bytes(b"\0asm\x01\0\0\0" + content)
    (dist / "index.html").write_text("<html></html>")
    return dist


def catalogs(tmp_path: Path, common: str | None = "# Italiano\n\tSave\tSalva\n@id\tlanguage.name\tItaliano\n") -> Path:
    i18n = tmp_path / "i18n"
    (i18n / "locales" / "it").mkdir(parents=True)
    if common is not None:
        (i18n / "locales" / "it" / "common.tsv").write_text(common)
    return i18n


def test_a_build_that_embeds_the_italian_catalog_passes_the_check(tmp_path):
    # il catalogo sta nel secondo file: basta che uno lo contenga (PdfCraft ha anche il worker dell'OCR)
    dist = built(tmp_path, b"worker", b"...\tSave\tSalva\n@id\tlanguage.name\tItaliano\n\tOpen\tApri...")
    done = check(catalogs(tmp_path), dist)
    assert done.returncode == 0 and "contiene il catalogo italiano" in done.stdout


@pytest.mark.parametrize("wasm", [[b"Save Open Print"], [b"@id\tlanguage.name\tFran\xc3\xa7ais\n"], [b"language.name Italiano"], []])
def test_a_build_without_the_italian_catalog_fails_the_check(tmp_path, wasm):
    """L'editor compilato senza CRAFT_I18N_DIR, com'era dopo l'aggiornamento del 16 novembre: la build si ferma."""
    done = check(catalogs(tmp_path), built(tmp_path, *wasm))
    assert done.returncode == 1 and "non contiene il catalogo italiano" in done.stdout


def test_the_check_follows_the_name_the_catalog_gives(tmp_path):
    i18n = catalogs(tmp_path, "@id\tlanguage.name\titaliano (Italia)\n")
    assert check(i18n, built(tmp_path, b"x@id\tlanguage.name\titaliano (Italia)\ny")).returncode == 0
    (tmp_path / "dist" / "app-0_bg.wasm").write_bytes(b"x@id\tlanguage.name\tItaliano\ny")
    assert check(i18n, tmp_path / "dist").returncode == 1


def test_without_downloaded_translations_there_is_nothing_to_check(tmp_path):
    """GridCraft, DeckCraft, IdeaCraft: le traduzioni sono nel sorgente e /craft-i18n non esiste."""
    dist = built(tmp_path, b"anything")
    done = check(tmp_path / "missing", dist)
    assert done.returncode == 0 and "nessun catalogo italiano" in done.stdout
    assert check(catalogs(tmp_path, None), dist).returncode == 0


def test_a_catalog_without_its_language_name_fails_the_check(tmp_path):
    done = check(catalogs(tmp_path, "\tSave\tSalva\n"), built(tmp_path, b"\tSave\tSalva\n"))
    assert done.returncode == 1 and "non ha la riga language.name" in done.stdout


def test_the_web_build_runs_the_check_after_compiling():
    text = (ARTCRAFT / "Dockerfile.web").read_text()
    after_build = text.split("trunk build --release &&", 1)[1]
    assert "sh /usr/local/bin/fetch-i18n --check /craft-i18n /src/dist/web" in after_build



def test_the_script_parses():
    assert subprocess.run(["sh", "-n", str(SCRIPT)], capture_output=True).returncode == 0


@pytest.mark.parametrize("dockerfile, source, build", [
    ("Dockerfile.web", "/src", "trunk build --release"),
    ("Dockerfile.cli", "/src", "cargo build --release -p ${APP}-cli"),
])
def test_every_editor_build_fetches_the_translations_and_hands_them_to_the_compiler(dockerfile, source, build):
    text = (ARTCRAFT / dockerfile).read_text()
    lines = text.splitlines()
    clone = lines.index("COPY --from=craft_src . /src")
    copy = lines.index("COPY fetch-i18n.sh /usr/local/bin/fetch-i18n")
    run = lines.index(f"RUN sh /usr/local/bin/fetch-i18n {source} /craft-i18n")
    compile_ = next(i for i, line in enumerate(lines) if build in line)
    # dopo il clone dell'app (il commit sta in un suo file), prima della compilazione
    assert clone < copy < run < compile_
    # la compilazione vede la cartella, e una cartella non valida e' un errore invece di un editor in inglese
    step = "\n".join(lines[compile_ - 1:compile_ + 1])
    # CRAFT_PROOF_EMBED: la sillabazione italiana resta incorporata anche quando il predefinito di craft-proof cambiera'
    assert ("if [ -d /craft-i18n/locales ]; then export CRAFT_I18N_DIR=/craft-i18n CRAFT_I18N_REQUIRED=1 "
            "CRAFT_PROOF_EMBED=de,pl,pt,it,ru; fi;") in step
    # nessuna manopola che la produzione non usa: compose non passa altri argomenti a queste build
    assert not re.search(r"\bI18N_(REPO|REV)\b", text.replace("CRAFT_I18N_", ""))


# ---- le frasi italiane in piu' (fetch-i18n.sh --extra, extras/artcraft/i18n-it/) ----

EXTRAS = ARTCRAFT / "i18n-it"
CATALOG = "# WordCraft\n\tParagraph\tParagrafo\n\tFont\tCarattere\n"
COMMON = "# Italiano\n\tSave\tSalva\n@id\tlanguage.name\tItaliano\n"


def extra_setup(tmp_path: Path, rows: str | None, catalog: str | None = CATALOG, app: str = "wordcraft") -> tuple[Path, Path]:
    """Le traduzioni scaricate (con il catalogo dell'app, se dato) e la cartella delle righe in piu'."""
    i18n = catalogs(tmp_path, COMMON)
    if catalog is not None:
        (i18n / "locales" / "it" / f"{app}.tsv").write_text(catalog, encoding="utf-8")
    extras = tmp_path / "i18n-it"
    extras.mkdir()
    if rows is not None:
        (extras / f"{app}.tsv").write_text(rows, encoding="utf-8")
    return i18n, extras


def extra(i18n: Path, extras: Path, app: str = "wordcraft", shell: str = "sh") -> subprocess.CompletedProcess:
    return subprocess.run([shell, str(SCRIPT), "--extra", str(i18n), app, str(extras)], capture_output=True, text=True,
                          env=clean_env())


def test_only_the_rows_the_catalog_lacks_are_added_and_only_once(tmp_path):
    rows = ("# gia' nell'originale\n\tParagraph\tCapoverso\n\tSave\tRegistra\n#\n# scritte qui\n\n"
            "\tJoin Lines\tUnisci righe\n@plural\t{n} font|{n} fonts\t{n} carattere|{n} caratteri\n"
            "spacing\tOpen\tArioso\n")
    i18n, extras = extra_setup(tmp_path, rows)
    catalog = i18n / "locales" / "it" / "wordcraft.tsv"
    done = extra(i18n, extras)
    assert done.returncode == 0, done.stdout + done.stderr
    # in coda, nell'ordine del file; «Paragraph» resta com'era nel catalogo e «Save» resta quello condiviso
    assert catalog.read_text(encoding="utf-8") == (CATALOG + "\tJoin Lines\tUnisci righe\n"
                                                   "@plural\t{n} font|{n} fonts\t{n} carattere|{n} caratteri\nspacing\tOpen\tArioso\n")
    assert (i18n / "locales" / "it" / "common.tsv").read_text() == COMMON
    assert "3 frasi italiane aggiunte a wordcraft" in done.stdout
    # l'ultima riga aggiunta e' il segno che --check cerchera' nell'editor compilato
    assert (i18n / ".righe-in-piu").read_text(encoding="utf-8") == "spacing\tOpen\tArioso\n"
    # una seconda volta (o quando l'originale ha ricevuto le righe) non aggiunge nulla
    before = catalog.read_bytes()
    again = extra(i18n, extras)
    assert again.returncode == 0 and "ha gia' tutte le frasi" in again.stdout and catalog.read_bytes() == before


def test_the_same_text_in_another_context_is_another_row(tmp_path):
    """«Open» il verbo e «Open» la spaziatura ariosa sono due righe: conta la coppia contesto + testo."""
    i18n, extras = extra_setup(tmp_path, "\tOpen\tApri\nspacing\tOpen\tArioso\n", CATALOG + "\tOpen\tApri\n")
    assert extra(i18n, extras).returncode == 0
    assert (i18n / "locales" / "it" / "wordcraft.tsv").read_text(encoding="utf-8").endswith("\tOpen\tApri\nspacing\tOpen\tArioso\n")


def test_a_catalog_that_ends_without_a_newline_keeps_its_last_row(tmp_path):
    i18n, extras = extra_setup(tmp_path, "\tJoin Lines\tUnisci righe\n", "\tParagraph\tParagrafo")
    assert extra(i18n, extras).returncode == 0
    assert (i18n / "locales" / "it" / "wordcraft.tsv").read_text() == "\tParagraph\tParagrafo\n\tJoin Lines\tUnisci righe\n"


def test_windows_line_ends_and_a_byte_order_mark_do_not_hide_a_row_the_catalog_has(tmp_path):
    i18n, extras = extra_setup(tmp_path, "\ufeff\tParagraph\tCapoverso\r\n\tJoin Lines\tUnisci righe\r\n",
                               "\ufeff\tParagraph\tParagrafo\r\n")
    done = extra(i18n, extras)
    assert done.returncode == 0 and "1 frasi italiane aggiunte" in done.stdout, done.stdout + done.stderr
    assert (i18n / "locales" / "it" / "wordcraft.tsv").read_bytes().endswith(b"\tParagraph\tParagrafo\r\n\tJoin Lines\tUnisci righe\n")


@pytest.mark.parametrize("bad", ["\tOnly two columns\n", "\tNo translation\t\n", "\t\tNo source\n",
                                 "\tOne\tUno\tin piu'\n", "no tabs at all\n"])
def test_a_row_that_is_not_a_catalog_row_stops_the_build(tmp_path, bad):
    """Un errore in i18n-it/ e' di questo repository: la build si ferma invece di consegnare un catalogo rotto."""
    i18n, extras = extra_setup(tmp_path, "\tJoin Lines\tUnisci righe\n" + bad)
    done = extra(i18n, extras)
    assert done.returncode == 1 and "non e' «contesto TAB inglese TAB traduzione»" in done.stdout
    assert "extras/artcraft/i18n-it/wordcraft.tsv in FamilOS" in done.stdout          # il file da correggere, per nome
    assert "riga 2 non valida" in done.stderr
    assert (i18n / "locales" / "it" / "wordcraft.tsv").read_text(encoding="utf-8") == CATALOG and not (i18n / ".righe-in-piu").exists()


def test_an_app_without_extra_rows_or_without_downloaded_translations_is_left_alone(tmp_path):
    i18n, extras = extra_setup(tmp_path, None)
    done = extra(i18n, extras)                                   # nessun i18n-it/wordcraft.tsv
    assert done.returncode == 0 and "nessuna frase italiana da aggiungere" in done.stdout
    assert (i18n / "locales" / "it" / "wordcraft.tsv").read_text() == CATALOG
    (extras / "gridcraft.tsv").write_text("\tSum\tSomma\n")    # GridCraft non scarica nulla: /craft-i18n non esiste
    done = extra(tmp_path / "missing", extras, "gridcraft")
    assert done.returncode == 0 and "nessuna frase italiana da aggiungere" in done.stdout and not (tmp_path / "missing").exists()


def test_extra_rows_with_no_catalog_to_join_stop_the_build(tmp_path):
    """Il catalogo dell'app e' stato rinominato o tolto a monte: le righe in piu' non arriverebbero a nessuno."""
    i18n, extras = extra_setup(tmp_path, "\tJoin Lines\tUnisci righe\n", catalog=None)
    done = extra(i18n, extras)
    assert done.returncode == 1 and "non hanno un catalogo a cui aggiungersi" in done.stdout
    assert "extras/artcraft/i18n-it/wordcraft.tsv in FamilOS" in done.stdout


@pytest.mark.parametrize("app", ["../wordcraft", "word craft", "Wordcraft", "wordcraft.tsv", ""])
def test_only_an_app_name_picks_the_file(tmp_path, app):
    i18n, extras = extra_setup(tmp_path, "\tJoin Lines\tUnisci righe\n")
    done = extra(i18n, extras, app)
    assert done.returncode != 0 and (i18n / "locales" / "it" / "wordcraft.tsv").read_text() == CATALOG


@pytest.mark.skipif(not shutil.which("bash"), reason="serve bash")
def test_the_extra_step_is_the_same_under_bash(tmp_path):
    i18n, extras = extra_setup(tmp_path, "\tJoin Lines\tUnisci righe\n\tÈ già aperto\tÈ già aperto\n")
    done = extra(i18n, extras, shell="bash")
    assert done.returncode == 0 and "2 frasi italiane aggiunte" in done.stdout
    assert (i18n / ".righe-in-piu").read_text(encoding="utf-8") == "\tÈ già aperto\tÈ già aperto\n"


def test_the_check_wants_the_added_rows_in_the_built_editor_too(tmp_path):
    i18n, extras = extra_setup(tmp_path, "\tJoin Lines\tUnisci righe\n")
    assert extra(i18n, extras).returncode == 0
    name = b"...@id\tlanguage.name\tItaliano\n"
    # compilato con il catalogo scaricato ma senza le righe aggiunte (un passo saltato, una cache vecchia)
    stale = check(i18n, built(tmp_path, name + b"\tParagraph\tParagrafo\n"))
    assert stale.returncode == 1 and "non contiene le frasi italiane aggiunte da FamilOS" in stale.stdout
    (tmp_path / "dist" / "app-0_bg.wasm").write_bytes(name + b"\tParagraph\tParagrafo\n\tJoin Lines\tUnisci righe\n")
    fresh = check(i18n, tmp_path / "dist")
    assert fresh.returncode == 0 and "contiene anche le frasi italiane aggiunte da FamilOS" in fresh.stdout


def test_the_web_build_adds_the_extra_rows_between_the_download_and_the_compiler():
    lines = (ARTCRAFT / "Dockerfile.web").read_text().splitlines()
    fetch_ = lines.index("RUN sh /usr/local/bin/fetch-i18n /src /craft-i18n")
    copy = lines.index("COPY i18n-it /i18n-it")
    run = lines.index("RUN sh /usr/local/bin/fetch-i18n --extra /craft-i18n ${APP} /i18n-it")
    compile_ = next(i for i, line in enumerate(lines) if "trunk build --release" in line)
    assert fetch_ < copy < run < compile_


def extra_rows(path: Path) -> list[tuple[str, str, str]]:
    out = []
    for n, line in enumerate(path.read_text(encoding="utf-8").split("\n")[:-1], 1):
        if line.startswith("#"):
            continue
        cols = line.split("\t")
        assert len(cols) == 3 and cols[1] and cols[2], f"{path.name}:{n}: non e' «contesto TAB inglese TAB traduzione»"
        assert line == line.rstrip("\r") and "\ufeff" not in line, f"{path.name}:{n}"
        out.append((cols[0], cols[1], cols[2]))
    return out


def holes(text: str) -> list[str]:
    return sorted(re.findall(r"\{[^{}]*\}", text))


def test_the_extra_files_of_this_repository_are_catalog_rows():
    """Quello che la build aggiungerebbe davvero: righe intere, una per frase, con i segnaposto dell'inglese."""
    files = sorted(EXTRAS.glob("*.tsv"))
    assert {f.stem for f in files} == {"wordcraft", "pdfcraft"}     # le app con un craft-i18n.rev
    for f in files:
        assert f.read_text(encoding="utf-8").endswith("\n")
        rows = extra_rows(f)
        assert len(rows) > 50 and len({(c, s) for c, s, _ in rows}) == len(rows), f"{f.name}: una frase due volte"
        for context, source, translation in rows:
            if context in ("@plural", "@msgplural"):
                other = source.split("|")[-1]
                assert all(holes(form) == holes(other) for form in translation.split("|")), f"{f.name}: {source}"
            else:
                assert holes(translation) == holes(source), f"{f.name}: {source}"
            assert source.endswith("…") == translation.endswith("…"), f"{f.name}: {source}"


def test_the_real_extra_files_go_through_the_script(tmp_path):
    for f in sorted(EXTRAS.glob("*.tsv")):
        base = tmp_path / f.stem
        base.mkdir()
        i18n, _ = extra_setup(base, None, "\tParagraph\tParagrafo\n", app=f.stem)
        done = extra(i18n, EXTRAS, f.stem)
        assert done.returncode == 0, f.name + done.stdout + done.stderr
        rows = extra_rows(f)
        taken = {("", "Paragraph"), ("", "Save"), ("@id", "language.name")}
        want = [r for r in rows if (r[0], r[1]) not in taken]
        got = (i18n / "locales" / "it" / f"{f.stem}.tsv").read_text(encoding="utf-8").split("\n")[1:-1]
        assert got == ["\t".join(r) for r in want], f.name

