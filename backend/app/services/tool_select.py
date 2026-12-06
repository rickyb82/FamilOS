"""Tool «a richiesta» per i modelli che non reggono centinaia di definizioni nel contesto (quelli locali in primo luogo).

Con TOOL_MODE=lazy_local (default: Ollama e Server LLM di casa) o lazy (tutti i provider) il modello parte con:
- il nucleo (artifact, documenti, memoria, ricerca web, immagini e i tool «scrivi un documento/foglio/PDF…»),
- i tool che la richiesta dell'utente fa pensare (parole chiave per app: «ferie» → PeopleCraft, «preventivo» → QuoteCraft…),
- i tool gia' usati in questa chat (cosi' un «e adesso approvala» continua a funzionare),
- `find_tools`: cerca fra TUTTI i tool consentiti e li rende disponibili dal passaggio successivo dello stesso turno.
Con TOOL_MODE=all si espongono tutti i tool consentiti finché rientrano nel limite del provider.
I permessi non cambiano: la ricerca gira solo sull'elenco gia' filtrato per policy e ruolo.
"""
from __future__ import annotations

import re

from ..providers.base import ToolSpec

FIND_TOOL = "find_tools"
MAX_PRESELECT = 24      # tool aggiunti per parole chiave al primo passaggio
MAX_FOUND = 20          # risultati di una ricerca
MAX_ACTIVE = 80         # oltre, i tool trovati per primi lasciano il posto ai nuovi

# gruppo (server MCP o prefisso) -> parole che nella richiesta lo fanno caricare subito. Si cercano come parti del testo:
# niente parole brevi che stanno dentro verbi comuni («dare» in «guardare», «avere» in «vorrei avere»).
HINTS: dict[str, tuple[str, ...]] = {
    "moneycraft": ("moneycraft", "teamsystem", "contabil", "mastrin", "fattur", "scadenz", "prima nota", "dare e avere", "dare/avere",
                   "in dare", "in avere", "fornitor", "incass", "pagament", "vies", "partita iva", "intracomunitari", "intra-ue"),
    "peoplecraft": ("ferie", "permess", "malattia", "assenz", "dipendent", "nota spese", "note spese", "scontrin", "rimbors",
                    "trasfert", "busta paga", "buste paga", "cedolin", "contratt", "scadenz", "personale", "inps", "104", "congedo"),
    "mailcraft": ("mail", "posta", "e-mail", "email", "messaggio di posta", "inbox", "allegat", "rispondi a"),
    "quotecraft": ("preventiv", "offerta", "listino", "prezz", "allegato a", "quotazion"),
    "netcraft": ("rete", "monitoragg", "allarm", "sensor", "sonda", "snmp", "ping", "router", "switch", "interfacc", "syslog", "wan", "lan"),
    "covercraft": ("copertura", "fibra", "ftth", "fttc", "fwa", "civico", "indirizzo", "vendibil", "ponte radio"),
    "remotecraft": ("assistenza", "rustdesk", "remoto", "intervent", "cliente", "pc del"),
    "connectcraft": ("dispositiv", "device", "apparat", "inventario"),
    "starlink": ("starlink", "satellit", "dishy"),
    "calendario": ("calendario", "appuntament", "agenda", "riunion", "invita", "impegni"),
    "semaforo": ("semaforo", "downdetector", "whatsapp", "instagram", "facebook", "tiktok", "microsoft 365", "office 365", "teams", "outlook",
                 "gmail", "google", "cloudflare", "paypal", "spid", "netflix", "dazn", "tim", "vodafone", "windtre", "wind tre", "iliad", "fastweb",
                 "è giù", "e' giu", "sono giù", "non va", "non funziona", "disservizio", "down", "servizi esterni", "cosa dico al cliente",
                 "mia vista"),
    # multi-word or marketing-only stems: «instagram» and «facebook» stay the Semaforo's, plain «post» would match «posta»
    "marketing": ("marketing", "piano editoriale", "calendario editoriale", "post social", "post di ", "prepariamo i post",
                  "newsletter", "volantin", "campagna a pagamento", "scheda marketing", "fascia di invio", "fascia di spedizione", "orario di invio", "orari di invio", "campagna email", "campagna mail",
                  "importa contatti", "importa i contatti", "importa un elenco", "importa l’elenco", "importare gli elenchi",
                  "elenco mail", "lista email", "lista mail", "elenco email", "importa gli iscritti", "prepara la campagna", "approva la campagna", "invia la campagna", "invia questa campagna", "programma la campagna", "mandami la prova", "mandarmi la prova", "aperture e clic"),
    "wordcraft": ("documento", "word", "docx", "lettera", "relazione", "verbale"),
    "gridcraft": ("excel", "foglio", "xlsx", "tabella", "calcol"),
    "pdfcraft": ("pdf",),
    "deckcraft": ("presentazion", "slide", "pptx"),
    "ideacraft": ("mappa mentale", "mind map", "mappa concettuale", "schema"),
    "photocraft": ("photocraft", "fotograf", "una foto", "la foto", "le foto", "questa foto", "ritocc", "psd", "photoshop"),
    "vectorcraft": ("vectorcraft", "vettorial", "il logo ", "un logo ", "logo aziendale", "loghi", "logotipo", "illustrator",
                    "illustrazion", "svg"),
    "cadcraft": ("cadcraft", "dxf", "dwg", "autocad", "planimetri", "disegno tecnico", "disegni tecnici"),
    "texturecraft": ("texturecraft", "tcraft", "3d", "mesh", "texture", "texturizz", "materiali pbr", "modellazione", "modelling", "modeling", "glb", "gltf"),
    "homeassistant": ("luce", "luci", "casa", "domotica", "termostat", "temperatura", "porta", "tapparell", "home assistant", "accendi", "spegni"),
    "intranet": ("intranet", "ticket", "cliente", "contratto"),
    "reseller": ("partner", "rivendit", "reseller"),
}

# tool nativi sempre presenti (oltre a quelli che dipendono dai servizi configurati, aggiunti dal chiamante)
CORE = {"studio_app", "create_artifact", "update_artifact", "list_artifacts", "delete_artifact", "search_documents", "read_document",
        "ask_model", "remember", "forget"}


def group_of(name: str) -> str:
    if name.startswith("mcp__"):
        parts = name.split("__", 2)
        return parts[1] if len(parts) >= 3 else "mcp"
    # un tool nativo di un'app (starlink_status, semaforo_status, semaforo_view) conta per le parole chiave della sua app
    from .apps import NATIVE_TOOL_APP
    return NATIVE_TOOL_APP.get(name, "emily")


STOP = {"una", "uno", "che", "per", "con", "del", "della", "dei", "delle", "gli", "nel", "nella", "sul", "sulla", "the", "and",
        "come", "cosa", "quanto", "quanti", "quante", "voglio", "vorrei", "puoi", "fare", "fai", "dimmi", "mio", "mia", "miei",
        "mie", "non", "sono", "tool", "tools", "strumento", "strumenti", "find", "cerca", "trova", "cercare", "trovare",
        "usare", "use", "get", "list", "run", "esegui", "chat", "emily"}


def _words(text: str) -> list[str]:
    return [w for w in re.findall(r"[a-zàèéìòù0-9_]+", (text or "").lower()) if len(w) > 2 and w not in STOP]


def _score(spec: ToolSpec, words: list[str], text: str) -> int:
    hay = f"{spec.name} {spec.description}".lower().replace("_", " ")
    bare = spec.name.split("__")[-1].lower().replace("_", " ")
    s = 0
    for w in words:
        if w in bare:
            s += 3
        elif w in hay:
            s += 1
    for g, hints in HINTS.items():
        if group_of(spec.name) == g and any(h in text for h in hints):
            s += 4
    return s


def preselect(text: str, candidates: list[ToolSpec]) -> list[ToolSpec]:
    """I tool che la richiesta fa pensare: gruppi con parola chiave nel testo piu' i nomi che combaciano."""
    low = (text or "").lower()
    words = _words(low)
    scored = sorted(((_score(t, words, low), t) for t in candidates), key=lambda x: -x[0])
    return [t for s, t in scored if s >= 4][:MAX_PRESELECT]


def search(query: str, candidates: list[ToolSpec]) -> list[ToolSpec]:
    low = (query or "").lower()
    words = _words(low)
    if not words:
        return []
    scored = sorted(((_score(t, words, low), t) for t in candidates), key=lambda x: -x[0])
    return [t for s, t in scored if s > 0][:MAX_FOUND]


def groups_summary(candidates: list[ToolSpec]) -> str:
    counts: dict[str, int] = {}
    for t in candidates:
        counts[group_of(t.name)] = counts.get(group_of(t.name), 0) + 1
    return ", ".join(f"{g} ({n})" for g, n in sorted(counts.items()))


GROUP_LABELS = {
    "peoplecraft": "personale: ferie, permessi, note spese, buste paga, scadenze", "mailcraft": "posta elettronica",
    "quotecraft": "preventivi e listino", "netcraft": "monitoraggio di rete, allarmi, sensori", "covercraft": "copertura a un indirizzo",
    "remotecraft": "assistenza remota (RustDesk) e interventi", "connectcraft": "dispositivi e sessioni RDP/SSH/VNC",
    "starlink": "terminali Starlink", "semaforo": "semaforo dei servizi esterni: cosa è giù fuori dalla nostra rete, cosa dire al cliente, la vista personale", "wordcraft": "documenti Word (modifiche fini)", "gridcraft": "fogli Excel (modifiche fini)",
    "pdfcraft": "PDF (modifiche fini)", "deckcraft": "presentazioni (modifiche fini)", "ideacraft": "mappe mentali",
    "photocraft": "foto e immagini (ritocco, livelli, PSD)", "vectorcraft": "grafica vettoriale: loghi, illustrazioni, SVG",
    "cadcraft": "disegni CAD (DXF, DWG)",
    "texturecraft": "modelli 3D, pittura su mesh, texture e materiali PBR",
    "homeassistant": "domotica: luci, clima, scene", "intranet": "intranet aziendale: clienti, contratti, ticket, fatture",
    "reseller": "partner e rivenditori: KPI, provvigioni, linee", "radiocraft": "antenne radio",
    "calendario": "appuntamenti, inviti, disponibilità e statistiche dei calendari autorizzati",
    "marketing": "marketing: piano di post, newsletter, volantini ed eventi, offerte al pubblico, campagne email, elenchi, prove personali e risultati",
}


def system_note(candidates: list[ToolSpec]) -> str:
    """Per il prompt di sistema (stabile): cosa esiste oltre agli strumenti elencati, cosi' il modello non li cerca sul web."""
    counts: dict[str, int] = {}
    for t in candidates:
        g = group_of(t.name)
        if g != "emily":
            counts[g] = counts.get(g, 0) + 1
    if not counts:
        return ""
    rows = [f"- {g} ({n} strumenti): {GROUP_LABELS.get(g, g)}" for g, n in sorted(counts.items())]
    return ("\n\n# Strumenti a richiesta\n"
            "Hai davanti solo gli strumenti di base piu' quelli utili alla richiesta. Gli altri si attivano con find_tools "
            "(scrivi cosa vuoi fare o il nome del gruppo) e si usano dal passaggio successivo. Gruppi:\n" + "\n".join(rows) +
            "\nRegole: non cercare sul web come funzionano Emily o i suoi strumenti (lo sai gia' da qui); non esistono "
            "strumenti per il filesystem o i percorsi del server, i file si passano per id; per un documento Word o PDF "
            "completo usa write_document in una sola chiamata (con source_file_id per partire da un modello, es. la carta "
            "intestata: ne nasce una copia, l'originale resta). Per aggiungere testo in fondo a un Word già allegato, "
            "usa write_document con source_file_id e content insieme e filename per la nuova copia; poi verifica il testo. "
            "Gli editor integrati sul server usano API documentali: per verificare usa get_text, read_range e inspect_document. "
            "Per modifiche Word puntuali risolvi gli identificativi con list_commands usando una sola parola chiave; "
            "per andare in fondo il comando è caret.docEnd e type_text inserisce il testo. "
            "Per un grafico usa run_code e salva il PNG nella cartella "
            "corrente, poi passa il file per id. Scrivi in italiano, anche i messaggi intermedi.")


def spec(candidates: list[ToolSpec]) -> ToolSpec:
    return ToolSpec(
        FIND_TOOL,
        "Cerca altri strumenti (tool) e rendili disponibili per i passaggi successivi. Usalo quando ti serve fare qualcosa "
        "che gli strumenti elencati non coprono: posta, preventivi, personale/ferie/note spese, rete, copertura, domotica, "
        "documenti Word/Excel/PDF/presentazioni e altro. Scrivi cosa vuoi fare in poche parole (es. «richiedere ferie», "
        "«inviare una mail», «stato della rete»). Gruppi disponibili: " + (groups_summary(candidates) or "nessuno") + ". "
        "Non esistono strumenti per il filesystem, i percorsi o le cartelle del server: i file si passano per id.",
        {"type": "object", "properties": {
            "query": {"type": "string", "description": "Cosa vuoi fare o il nome dello strumento (italiano o inglese)"},
            "group": {"type": "string", "description": "Opzionale: limita a un gruppo (es. peoplecraft, mailcraft)"}},
         "required": ["query"]})


NO_MATCH = ("Nessuno strumento corrisponde. Ricorda: non esistono strumenti per il filesystem, i percorsi o le cartelle del "
            "server (i file si indicano con il loro id, es. file_id), ne' per cercare sul web come funziona Emily. "
            "Prova con il nome dell'app o dell'azione (es. «peoplecraft», «inviare mail», «stato della rete»).")


def describe(found: list[ToolSpec]) -> str:
    if not found:
        return NO_MATCH
    lines = [f"- {t.name}: {(t.description or '').strip().splitlines()[0][:160] if t.description else ''}" for t in found]
    return ("Strumenti ora disponibili (chiamali per nome dal prossimo passaggio):\n" + "\n".join(lines))


class Lazy:
    """Lo stato dei tool di un turno: quelli attivi (passati al modello) e tutti i candidati consentiti."""

    def __init__(self, candidates: list[ToolSpec], core: set[str], text: str, used_before: set[str],
                 max_tools: int | None = None):
        self.candidates = candidates
        # Reserve a slot for find_tools itself on every provider request.
        self.limit = min(MAX_ACTIVE, max_tools - 1) if max_tools is not None else MAX_ACTIVE
        self.core = core
        self.active: dict[str, ToolSpec] = {}
        for group in ([t for t in candidates if t.name in core], preselect(text, candidates),
                      [t for t in candidates if t.name in used_before]):
            for tool in group:
                if len(self.active) >= self.limit:
                    break
                self.active.setdefault(tool.name, tool)
        self.discovery = spec(candidates)
        self.tools = [*self.active.values(), self.discovery]

    def find(self, query: str, group: str = "") -> str:
        pool = [t for t in self.candidates if not group or group_of(t.name) == group.strip().lower()]
        found = search(query, pool)
        wanted = {t.name for t in found}
        for t in found:
            if t.name in self.active:
                continue
            if len(self.active) >= self.limit:
                oldest = next((name for name in self.active if name not in self.core and name not in wanted), None)
                if oldest is None:
                    break
                del self.active[oldest]
            self.active[t.name] = t
        self.tools[:] = [*self.active.values(), self.discovery]
        return describe([t for t in found if t.name in self.active])
