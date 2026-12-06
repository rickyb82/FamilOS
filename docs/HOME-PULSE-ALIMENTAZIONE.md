# Home Pulse: acquisizione ordinaria e diario alimentare

## Anello

La preferenza storica del cardio attività sempre acceso viene migrata una volta
alla raccolta ordinaria. La modalità DAYTIME_HR torna AUTO, con sottoscrizione live
spenta. Il firmware conserva i sensori e lo storico viene acquisito dal cursore
persistente, senza cancellazioni dell'archivio. Quando pubblicizzate dal Gen3,
REAL_STEPS ed EXERCISE_HR automatici sono distinti da EXERCISE_HR REQUESTED.

Inizia attiva il cardio richiesto; Pausa/Termina lo fermano. Il rilevamento della
palestra può avviare una sessione provvisoria e l'uscita termina quella automatica.
L'elaborazione dei lunghi allenamenti è divisa in segmenti di un'ora, usando
l'istante della richiesta, anche se il segnale non ha ancora prodotto BPM validi.
I vecchi contesti sovradimensionati sono archiviati senza eliminare le tracce.

Il ritorno in primo piano rende subito dovuta la sincronizzazione incrementale.
A coda esaurita: storico ogni minuto in primo piano, fino a 15 minuti in
background quando iOS concede esecuzione; lettura batteria ogni 15 minuti fuori
carica e ogni 15 secondi durante la carica. Durante il cardio dedicato lo storico
ha cadenza più frequente. Il dispositivo conserva i dati fra le sincronizzazioni.
I timer non garantiscono esecuzione esatta quando iOS sospende il processo.
Resta la restaurazione CoreBluetooth; i tentativi ripristinati ricevono un timeout.
La durata di sette giorni è un riferimento da misurare, non un risultato verificato.

Il sonno è selezionato fra intervalli sovrapposti, preferendo analisi native
complete alle finestre vuote. Non si uniscono o sommano fasi di intervalli diversi.
I riposi disgiunti dello stesso giorno restano separati. La selezione è di sola
lettura: conserva archivio grezzo e risultati precedenti.

## Battito ordinario

La raccolta AUTO pubblica lo storico tramite il callback nativo HR/HRV48.
Il processore richiede anche il callback legacy daytime registrato dopo init;
GENERAL_HR_OUTPUT da solo non supera la guardia iniziale. Il worker abilita le
feature native11 e24 (numeri diversi dalle capability BLE) e conserva UTC,
qualità0Good/1Average/2Bad, source e metadati. Il criterio originale è HR>0;
non si applica al cuore il filtro SpO₂ quality==1. Il display conserva il proprio
intervallo20–250BPM; gli altri output restano nel risultato nativo.

La revisione del contratto forza una rielaborazione dei record già archiviati,
senza riscaricarli dall’iPhone o cancellarli. La Home iPhone e la dashboard
mostrano l’ultima misura ordinaria con la sua data; i risultati storici non
vengono presentati come live. Errori specifici delle fasi sonno non eliminano
un’acquisizione cardio nativa altrimenti riuscita.

## Alimentazione

Home Pulse: Diario → Alimentazione. FamilOS: Allenamento → Alimentazione.
Il calendario usa Europe/Rome. Sono consentiti inserimenti, modifiche e
cancellazioni per oggi e giorni precedenti; anche spostare un pasto ricalcola
entrambi i giorni. La cancellazione usa la revisione del record; un invio vecchio
non può far riapparire un pasto cancellato.

La dettatura iPhone usa Speech sul dispositivo, se disponibile. L'audio non viene
caricato sul server. Il browser usa la propria dettatura, con relativo servizio;
restano disponibili testo e microfono della tastiera. L'AI FamilOS riceve la sola
descrizione del pasto, senza strumenti eseguibili né salvataggio automatico.
Le stime sono per la porzione intera; quantità assunte e domande restano visibili.
La conferma salva sul server. I valori manuali e le stime AI sono modificabili.

Sul telefono persistono solo una bozza non confermata e i pasti in attesa di ACK.
Identificativi stabili permettono ritentativi senza duplicati. I report vengono
letti dal server e non costituiscono un secondo archivio permanente sull'iPhone.
Le code sono isolate per associazione. La sincronizzazione riprende all'apertura,
nel diario e dopo gli ACK della connessione FamilOS.

Il database alimentare privato sul server è `wellness/nutrition.sqlite3`, con
proprietario in ogni chiave e query; adulti autorizzati al modulo, bearer revocabili
per l'iPhone e autenticazione/CSRF per il browser. I tool Emily sono consultabili
solo nella propria chat non condivisa: `alimentazione_diario` e
`alimentazione_report`. Nessun dato entra nella memoria della famiglia.

## Riferimenti iniziali modificabili

L'obiettivo iniziale è 1,5 kg/mese, modificabile entro 0–2 kg/mese. Lo scostamento
energetico usa 7700 kcal/kg / 30,4375 giorni come approssimazione di pianificazione,
non previsione del peso. Se non è specificato un mantenimento manuale, il
riferimento iniziale è max(basale × 1,4, basale + attività già acquisita). Non si
somma nuovamente l'attività a un fattore che la include già. Il budget resta
provvisorio e cambia con le attività acquisite. Mancando il basale o se il
risultato scende sotto 1500 kcal il budget automatico non viene proposto.

Proteine 20%, carboidrati 50%, grassi 30%, fibre 25 g sono riferimenti iniziali
del diario, non fabbisogni individuali misurati. Tutti sono modificabili. Quantità
mancanti restano null, non zero. Differenze dal piano non sono carenze cliniche.
Il diario aperto e il consumo parziale non dimostrano un deficit calorico reale.
Il piano va calibrato sul peso nel tempo e sulle necessità individuali con un
professionista; non è una prescrizione medica.

I report sono ricalcolati dopo conferma/correzione/cancellazione e alla lettura.
Ogni 15 minuti, quando il modulo server è attivo, vengono aggiornati anche i
report recenti con l'energia disponibile. La serie oraria dell'energia conserva
metodo e copertura, senza ricavare calorie dai soli BPM.

Fonti: https://www.niddk.nih.gov/health-information/weight-management/body-weight-planner
https://www.efsa.europa.eu/en/topics/topic/dietary-reference-values

### Stima AI e annullamento

La stima alimentare segue il catalogo personale dei modelli FamilOS, compreso
il modello predefinito o fissato per il proprietario. Un errore del provider
o una risposta troncata non diventano una stima vuota o un pasto salvato.
L’iPhone mostra l’avanzamento e permette di annullare la richiesta conservando
la descrizione. Una risposta arrivata dopo l’annullamento non sovrascrive
la bozza, né modifica una nuova richiesta.

La connessione iOS17+ abilita la riconnessione di sistema Core Bluetooth e
rispetta il callback isReconnecting: un ricollegamento già gestito da iOS non
viene annullato o duplicato dal watchdog dell’app. I controlli programmati sul
caricatore conservano il proprio percorso. La scadenza del polling storico
non costituisce una garanzia di risveglio periodico del processo in background.
