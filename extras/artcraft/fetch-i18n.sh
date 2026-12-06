#!/bin/sh
# Traduzioni dell'interfaccia per la build di un'app Craft (Dockerfile.web, Dockerfile.cli).
#
# WordCraft, PdfCraft, PhotoCraft… non portano piu' le traduzioni nel proprio repository: le leggono da
# storytold/craft-i18n al commit scritto nel loro file `craft-i18n.rev` e le incorporano alla compilazione, se trovano
# la variabile CRAFT_I18N_DIR. Senza, l'app esce solo in inglese. Questo script scarica quel commit:
#
#   fetch-i18n.sh <cartella del sorgente dell'app> <cartella di destinazione>
#
# - l'app non ha `craft-i18n.rev` (GridCraft, DeckCraft, IdeaCraft: le traduzioni sono nel loro sorgente, o le aggiunge
#   familai-web-patch.py): non scarica nulla, la destinazione non viene creata, esce con 0;
# - l'app lo ha: scarica quel commit (solo quello, senza storia) e controlla che ci sia `locales/`; se non riesce esce
#   con 1 e un messaggio, cosi' la build si ferma invece di consegnare un editor in inglese;
# - l'app non lo ha ma i suoi build.rs leggono CRAFT_I18N_DIR (il file e' stato spostato o rinominato a monte): esce con
#   1, perche' quella build uscirebbe in inglese senza dirlo. Va adeguato questo script.
#
# I18N_REPO: da dove scaricare (predefinito l'originale; i test usano un repository locale).
#
# Dopo la compilazione dell'editor nel browser, la controprova:
#
#   fetch-i18n.sh --check <cartella delle traduzioni> <cartella con i .wasm compilati>
#
# Se le traduzioni scaricate hanno l'italiano, la riga che ne da' il nome (`@id language.name Italiano` in
# locales/it/common.tsv) deve trovarsi dentro uno dei .wasm: e' il segno che il catalogo italiano e' stato incorporato.
# Senza cartella delle traduzioni (app che le hanno nel sorgente) non controlla nulla.
#
# Fra lo scaricamento e la compilazione, le frasi italiane che l'originale non ha ancora:
#
#   fetch-i18n.sh --extra <cartella delle traduzioni> <app> <cartella con le righe in piu'>
#
# `<cartella con le righe in piu'>/<app>.tsv` (i18n-it/ in questo repository) ha righe nel formato dei cataloghi
# (contesto TAB testo inglese TAB traduzione): quelle gia' proposte a storytold/craft-i18n e non ancora unite, o non
# ancora arrivate al commit che l'app usa. Si aggiungono in coda a locales/it/<app>.tsv solo le righe che ne' quel
# catalogo ne' common.tsv hanno gia': quando l'originale le riceve, qui non si aggiunge piu' nulla. L'ultima riga
# aggiunta resta in <cartella delle traduzioni>/.righe-in-piu, e --check la cerca nei .wasm come l'altra.
set -eu
# [0-9a-f] vale per byte, qualunque sia la lingua della shell: in una localizzazione UTF-8 bash ci farebbe rientrare
# anche altre lettere
LC_ALL=C
export LC_ALL

# printf e non echo: un valore con una barra rovesciata si stampa cosi' com'e' anche con dash
fail() {
  printf '!! craft-i18n: %s\n' "$1"
  exit 1
}

if [ "${1:-}" = --check ]; then
  i18n=${2:?uso: fetch-i18n.sh --check <traduzioni> <cartella dei .wasm>}
  dist=${3:?uso: fetch-i18n.sh --check <traduzioni> <cartella dei .wasm>}
  catalog=$i18n/locales/it/common.tsv
  if [ ! -f "$catalog" ]; then
    echo "craft-i18n: nessun catalogo italiano da controllare"
    exit 0
  fi
  tab=$(printf '\t')
  marker=$(grep -m 1 "^@id${tab}language\.name${tab}." "$catalog" || true)
  [ -n "$marker" ] || fail "$catalog non ha la riga language.name"
  found=0
  for wasm in "$dist"/*.wasm; do
    [ -f "$wasm" ] || continue
    if grep -a -q -F -- "$marker" "$wasm"; then found=1; fi
  done
  [ "$found" = 1 ] || fail "l'editor compilato in $dist non contiene il catalogo italiano: uscirebbe in inglese"
  echo "craft-i18n: l'editor compilato contiene il catalogo italiano"
  if [ -s "$i18n/.righe-in-piu" ]; then
    marker=$(cat "$i18n/.righe-in-piu")
    found=0
    for wasm in "$dist"/*.wasm; do
      [ -f "$wasm" ] || continue
      if grep -a -q -F -- "$marker" "$wasm"; then found=1; fi
    done
    [ "$found" = 1 ] || fail "l'editor compilato in $dist non contiene le frasi italiane aggiunte da FamilOS"
    echo "craft-i18n: l'editor compilato contiene anche le frasi italiane aggiunte da FamilOS"
  fi
  exit 0
fi

if [ "${1:-}" = --extra ]; then
  i18n=${2:?uso: fetch-i18n.sh --extra <traduzioni> <app> <cartella delle righe in piu>}
  app=${3:?uso: fetch-i18n.sh --extra <traduzioni> <app> <cartella delle righe in piu>}
  extras=${4:?uso: fetch-i18n.sh --extra <traduzioni> <app> <cartella delle righe in piu>}
  case "$app" in *[!a-z0-9-]* | "") fail "'$app' non e' il nome di un'app" ;; esac
  extra=$extras/$app.tsv
  catalog=$i18n/locales/it/$app.tsv
  if [ ! -f "$extra" ] || [ ! -d "$i18n/locales" ]; then
    echo "craft-i18n: nessuna frase italiana da aggiungere per $app"
    exit 0
  fi
  # i due messaggi nominano il file com'e' in questo repository: nella build il percorso e' quello del container
  [ -f "$catalog" ] || fail "$catalog non c'e': le frasi in piu' di $app (extras/artcraft/i18n-it/$app.tsv in FamilOS) non hanno un catalogo a cui aggiungersi"
  common=$i18n/locales/it/common.tsv
  [ -f "$common" ] || common=/dev/null
  # una riga in piu' vale solo se e' intera: tre colonne, nessuna vuota. Una riga sbagliata ferma la build: e' un errore
  # di questo repository, non dell'originale
  added=$(awk -F '\t' -v extra="$extra" '
    { sub(/\r$/, "") }
    FNR == 1 { sub(/^\357\273\277/, "") }
    /^#/ || /^$/ { next }
    FILENAME != extra { seen[$1 FS $2] = 1; next }
    NF != 3 || $2 == "" || $3 == "" { printf "riga %d non valida\n", FNR > "/dev/stderr"; bad = 1; exit 1 }
    !(($1 FS $2) in seen) { seen[$1 FS $2] = 1; print }
  ' "$catalog" "$common" "$extra") || fail "extras/artcraft/i18n-it/$app.tsv in FamilOS ($extra) ha una riga che non e' «contesto TAB inglese TAB traduzione»"
  if [ -z "$added" ]; then
    echo "craft-i18n: $app ha gia' tutte le frasi italiane di $extra"
    exit 0
  fi
  # il catalogo puo' finire senza a capo
  [ -z "$(tail -c 1 "$catalog")" ] || echo >> "$catalog"
  printf '%s\n' "$added" >> "$catalog"
  printf '%s\n' "$added" | tail -n 1 > "$i18n/.righe-in-piu"
  echo "craft-i18n: $(printf '%s\n' "$added" | wc -l | tr -d ' ') frasi italiane aggiunte a $app da $extra"
  exit 0
fi

src=${1:?uso: fetch-i18n.sh <sorgente dell app> <destinazione>}
dest=${2:?uso: fetch-i18n.sh <sorgente dell app> <destinazione>}
repo=${I18N_REPO:-https://github.com/storytold/craft-i18n}

[ -d "$src" ] || fail "il sorgente dell'app $src non e' una cartella"
if [ ! -f "$src/craft-i18n.rev" ]; then
  # solo i build.rs dell'app (crates/, apps/): quelli delle dipendenze non stanno qui
  for dir in "$src/crates" "$src/apps"; do
    if [ -d "$dir" ] && grep -rqs --include=build.rs CRAFT_I18N_DIR "$dir"; then
      fail "l'app legge CRAFT_I18N_DIR ma non ha craft-i18n.rev: uscirebbe in inglese (fetch-i18n.sh va adeguato)"
    fi
  done
  echo "craft-i18n: l'app porta le traduzioni nel proprio sorgente (nessun craft-i18n.rev)"
  exit 0
fi

rev=$(tr -d ' \t\r\n' < "$src/craft-i18n.rev")
# solo un commit completo: niente rami, niente opzioni di git arrivate da un file
case "$rev" in
  *[!0-9a-f]* | "") fail "'$rev' non e' un commit (40 cifre esadecimali)" ;;
esac
[ "${#rev}" -eq 40 ] || fail "'$rev' non e' un commit (40 cifre esadecimali)"

# mai sopra una cartella che ha gia' qualcosa: qui non si cancella nulla
if [ -e "$dest" ] && [ -n "$(ls -A "$dest" 2>/dev/null)" ]; then
  fail "la destinazione $dest esiste gia' e non e' vuota"
fi

printf 'craft-i18n: %s da %s\n' "$rev" "$repo"
git init -q "$dest"
git -C "$dest" remote add origin "$repo"
git -C "$dest" fetch -q --depth 1 origin "$rev" || fail "non riesco a scaricare $rev da $repo: la rete non risponde (basta riprovare), oppure quel commit non e' in quel repository (va corretto craft-i18n.rev nel repository dell'app)"
# Solo file normali con nomi normali: la compilazione incorpora questi file con include_str!, che seguirebbe un
# collegamento fino a un qualunque file del container, e scrive i loro nomi nelle direttive di cargo. Con
# core.quotePath=false git mette fra virgolette solo i nomi con caratteri di controllo, virgolette o barre rovesciate.
tab=$(printf '\t')
odd=$(git -C "$dest" -c core.quotePath=false ls-tree -r FETCH_HEAD | grep -v -E "^100(644|755) blob [0-9a-f]+${tab}[^\"]" | head -n 3 || true)
[ -z "$odd" ] || fail "$rev contiene collegamenti, sottomoduli o nomi di file non ammessi: $odd"
git -C "$dest" -c core.symlinks=false checkout -q FETCH_HEAD
[ -d "$dest/locales" ] || fail "$rev non contiene la cartella locales"
echo "craft-i18n: scaricato"
