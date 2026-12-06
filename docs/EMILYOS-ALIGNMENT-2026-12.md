# Allineamento del sistema FamilOS a EmilyOS

Riferimento: `rickyb82/EmilyOS`, commit `529e0d2aeb5da7c6c06b96c4bf14cd4ea5bd954c`.
Il catalogo dei programmi di FamilOS e le integrazioni Home Pulse e Cover Studio restano specifici di FamilOS.

## Funzioni del sistema portate

- Home con icone, cartelle, ordinamento e widget; disposizione validata e salvata nel profilo, per dimensione dello schermo.
- Dock in basso, a sinistra o a destra; indicatori delle app aperte e clic per ridurre/riaprire la finestra attiva.
- Finestre mantenute nello stesso ordine nel DOM: il cambio di primo piano modifica il livello visivo senza spostare gli antenati degli iframe.
- Pulsanti delle finestre vettoriali, trascinamento dalla modalità ingrandita e controlli sopra il dock sui telefoni.
- Ripresa degli elenchi dopo sblocco o ritorno alla connessione.
- Blocco schermo esclusivamente manuale, anche per i profili con vecchie preferenze di blocco automatico.
- Accesso adulti e bambini nella stessa pagina; il PIN resta disponibile soltanto sui dispositivi approvati. `/kids` apre la stessa pagina con la sezione bambini selezionata.
- Selezione a richiesta degli strumenti per i modelli locali e quando il numero supera il limite del provider. La ricerca riguarda soltanto strumenti già consentiti al profilo.

## Collegamento degli editor

Il processo MCP di ciascun editor viene supervisionato e riconnesso dopo errori di avvio o riavvii del container. Le chiamate che modificano documenti usano sessioni distinte per membro e conversazione. Le sessioni non vengono scartate per sola inattività, perché potrebbero contenere lavoro non salvato; il numero di processi contemporanei è limitato a 32 e un esaurimento viene segnalato senza eliminare documenti.

I salvataggi del browser sono serializzati e ricevono la conferma Craft soltanto dopo l'accettazione del server. Restano i controlli FamilOS sulla revisione di partenza e sui permessi. Una modifica dell'assistente notifica l'editor aperto: il file si aggiorna automaticamente se non contiene modifiche locali; altrimenti viene segnalato il conflitto senza scartarle.

I fork richiesti sono già alle revisioni incluse in `craft/revisions.json` alla verifica del 6 dicembre 2026:

| Programma | Revisione |
| --- | --- |
| WordCraft | `2c4bda87af1247c599eb575e88a5f58dce4d0d6e` |
| GridCraft | `e70cacf26255d259715de412d0e73987c059c15c` |
| DeckCraft | `09d087bf7e8014c8924c30f0fc4e8908b91bce86` |
| PDFCraft | `131a83ee0c7dba937699ffdff04ed9a188e9c701` |

Le immagini installate vanno ricostruite da queste sorgenti per garantire la stessa versione, compresi i file delle lingue. La cartella scrivibile deve esistere anche dopo il montaggio di `/data`, prima dell'avvio della CLI confinata. Le cache di compilazione sono separate per programma e tipo di immagine.

Negli stack Orbita installati prima del passaggio ai sorgenti inclusi, verificare anche la configurazione Compose già presente: ciascuna build CLI/web deve ricevere `additional_contexts.craft_src` dalla propria cartella `craft/<app>` e la revisione fissata. La sola sostituzione del Dockerfile non migra quei servizi. Per ciascuna CLI servono inoltre `--automation-read-root /data` e `--automation-write-root /data/<app>`; la presenza di strumenti MCP non dimostra che l'editor possa leggere o salvare un file. La verifica di installazione deve creare un file sintetico, modificarlo, salvarlo di nuovo e controllare il contenuto persistito, prima della prova attraverso Emily. Queste verifiche non devono usare documenti personali.

L'allineamento riguarda le funzioni del sistema qui elencate; non importa i moduli aziendali di EmilyOS, né sostituisce le politiche familiari o i dati personali.
