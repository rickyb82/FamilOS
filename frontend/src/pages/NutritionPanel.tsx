import { useEffect, useRef, useState } from 'react'
import { api } from '../lib/api'
import { useDictation } from '../lib/dictation'
import './NutritionPanel.css'

const fields = ['kcal', 'protein_g', 'carbs_g', 'fat_g', 'fiber_g'] as const
type Nutrient = typeof fields[number]
type Item = { name: string; quantity: string } & Record<Nutrient, number | null>
type Entry = { id: string; date: string; meal: string; text: string; items: Item[]; estimated: boolean; assumptions: string; revision: number }
type Plan = { revision: number; monthly_loss_kg: number; maintenance_kcal: number | null } & Record<Exclude<Nutrient, 'kcal'>, number | null>
type Report = { date: string; entries: Entry[]; totals: Record<Nutrient, number>; unknown_items: Record<Nutrient, number>; targets: Record<Nutrient, number | null>; remaining: Record<Nutrient, number | null>; complete: boolean; plan: Plan; notes: string[]; target_is_provisional: boolean; planned_deficit_kcal_day: number; energy: { total_kcal?: number; active_kcal?: number; coverage_fraction?: number } }
const labels = { kcal: 'Calorie', protein_g: 'Proteine', carbs_g: 'Carboidrati', fat_g: 'Grassi', fiber_g: 'Fibre' }
const today = () => new Intl.DateTimeFormat('sv-SE', { timeZone: 'Europe/Rome' }).format(new Date())
const blankItem = (): Item => ({ name: '', quantity: '', kcal: null, protein_g: null, carbs_g: null, fat_g: null, fiber_g: null })
const display = (n: number | null | undefined) => n == null ? '—' : Math.round(n).toLocaleString('it-IT')
const root = '/wellness/v1/nutrition'

export default function NutritionPanel({ demo = false }: { demo?: boolean }) {
  const [day, setDay] = useState(today), [data, setData] = useState<Report | null>(null)
  const [draft, setDraft] = useState<Entry | null>(null), [text, setText] = useState(''), [meal, setMeal] = useState('pranzo')
  const [plan, setPlan] = useState<Plan | null>(null), [days, setDays] = useState<string[]>([])
  const [busy, setBusy] = useState(false), [error, setError] = useState(''), [notice, setNotice] = useState('')
  const request = useRef(0)
  const speech = useDictation('nutrition', !demo, false, value => setText(current => `${current} ${value}`.trim()))
  async function load(date = day) {
    const token = ++request.current
    const value = await api<Report>(`${root}/day?date=${date}`)
    if (token === request.current) { setData(value); setPlan(value.plan) }
    const reports = await api<Report[]>(`${root}/reports?limit=31`)
    if (token === request.current) setDays(reports.map(r => r.date))
  }
  useEffect(() => {
    setData(null); setError('')
    if (!demo) load(day).catch(e => setError(e.message))
    return () => { request.current++ }
  }, [day, demo])
  async function action(run: () => Promise<void>) {
    setBusy(true); setError(''); setNotice('')
    try { await run() } catch (e) { setError(e instanceof Error ? e.message : 'Operazione non riuscita') } finally { setBusy(false) }
  }
  function edit(entry: Entry) { setDraft(structuredClone(entry)); setText(entry.text); setMeal(entry.meal) }
  function manual() { setDraft({ id: crypto.randomUUID(), date: day, meal, text, items: [blankItem()], estimated: false, assumptions: '', revision: 0 }) }
  function updateItem(index: number, patch: Partial<Item>) { setDraft(current => current && ({ ...current, items: current.items.map((item, at) => at === index ? { ...item, ...patch } : item) })) }
  async function estimate() {
    const capturedText = text, capturedDay = draft?.date || day
    const value = await api<{ items: Item[]; assumptions: string; questions: string[] }>(`${root}/estimate`, { method: 'POST', body: JSON.stringify({ text: capturedText }) })
    setDraft({ id: draft?.id || crypto.randomUUID(), revision: draft?.revision || 0, date: capturedDay, text: capturedText, meal, estimated: true, items: value.items, assumptions: value.assumptions })
    setNotice(value.questions.join(' '))
  }
  async function save() {
    if (!draft) return
    await api(`${root}/entries/${draft.id}`, { method: 'PUT', body: JSON.stringify({ ...draft, text, meal }) })
    setDraft(null); setText(''); await load(); setNotice('Pasto salvato su FamilOS.')
  }
  return <section className="nutrition-panel" aria-label="Diario alimentare">
    <header className="wl-page-title"><div><span className="wl-eyebrow">ALIMENTAZIONE & ATTIVITÀ</span><h1>Ogni giorno, il tuo equilibrio.</h1><p>Detta o scrivi cosa hai mangiato. Rivedi le quantità, poi conferma.</p></div><label>Giornata<input aria-label="Data diario alimentare" type="date" max={today()} value={day} onChange={e => setDay(e.target.value)} disabled={busy || !!draft} /></label></header>
    {demo && <p>Il diario alimentare personale è disponibile uscendo dalla demo.</p>}
    {error && <p role="alert" className="wl-inline-error">{error}</p>}
    {notice && <p role="status">{notice}</p>}
    {data && <>
      <div className="nutrition-summary">
        <article className="wl-card nutrition-intake"><span className="wl-eyebrow">REGISTRATE IL {day.split('-').reverse().join('/')}</span><strong>{display(data.totals.kcal)} <small>kcal</small></strong><p>Budget {data.target_is_provisional ? 'iniziale, provvisorio' : 'del piano'}: {display(data.targets.kcal)} kcal</p><progress max={Math.max(1, data.targets.kcal || data.totals.kcal)} value={data.totals.kcal} /><p>{data.remaining.kcal == null ? 'Completa i valori per il confronto.' : data.remaining.kcal >= 0 ? `${display(data.remaining.kcal)} kcal rispetto al budget` : `${display(-data.remaining.kcal)} kcal oltre il budget`}{data.unknown_items.kcal > 0 && ' · Totale parziale'}</p></article>
        <article className="wl-card"><span className="wl-eyebrow">CONSUMO DELL’ANELLO</span><h2>{display(data.energy.total_kcal)} kcal</h2><p>Di cui attività: {display(data.energy.active_kcal)} kcal</p><p>Copertura attività: {display(data.energy.coverage_fraction == null ? null : data.energy.coverage_fraction * 100)}%</p><p>Base + attività acquisite. I periodi mancanti restano sconosciuti.</p></article>
      </div>
      <div className="nutrition-macros">{fields.slice(1).map(key => <article className="wl-card" key={key}><h3>{labels[key]}</h3><strong>{display(data.totals[key])} <small>g</small></strong><p>Piano: {display(data.targets[key])} g</p><progress max={Math.max(1, data.targets[key] || data.totals[key])} value={data.totals[key]} /><small>{data.unknown_items[key] ? 'Valori incompleti' : data.remaining[key] == null ? 'Obiettivo da impostare' : data.remaining[key]! >= 0 ? `${display(data.remaining[key])} g al riferimento` : `${display(-data.remaining[key]!)} g oltre il riferimento`}</small></article>)}</div>
    </>}
    {!demo && <article className="wl-card nutrition-composer"><h2>{draft?.revision ? 'Modifica pasto' : 'Aggiungi un pasto'}</h2><p>Puoi registrare anche i giorni precedenti scegliendo la data. Il microfono usa il servizio di dettatura del browser.</p>
      <label>Cosa hai mangiato?<textarea maxLength={4000} value={text} onChange={e => setText(e.target.value)} placeholder="Ad esempio: 80 g di pasta pesata a crudo, 100 g di pomodoro e 10 g d’olio…" disabled={busy} /></label>
      <div className="nutrition-actions"><button className="wl-button" disabled={busy} onClick={speech.toggle}>{speech.listening ? 'Ferma dettatura' : '🎙 Detta'}</button><select aria-label="Tipo di pasto" value={meal} onChange={e => setMeal(e.target.value)} disabled={busy}>{['colazione', 'pranzo', 'cena', 'spuntino', 'altro'].map(m => <option key={m}>{m}</option>)}</select><button className="wl-button wl-primary" disabled={busy || text.trim().length < 2} onClick={() => action(estimate)}>{busy ? 'Attendi…' : 'Stima con AI'}</button><button className="wl-button" disabled={busy || !!draft} onClick={manual}>Valori manuali</button></div>
      {speech.interim && <p>{speech.interim}</p>}{speech.notice && <p role="status">{speech.notice}</p>}
      {draft && <div className="nutrition-review"><h3>Controlla prima di salvare</h3><label>Data del pasto<input type="date" max={today()} value={draft.date} onChange={e => setDraft({ ...draft, date: e.target.value })} /></label><p>{draft.assumptions}</p><div className="nutrition-table-scroll"><table><thead><tr><th>Alimento</th><th>Quantità</th>{fields.map(k => <th key={k}>{labels[k]} {k === 'kcal' ? '(kcal)' : '(g)'}</th>)}<th /></tr></thead><tbody>{draft.items.map((item, index) => <tr key={index}><td><input aria-label={`Alimento ${index + 1}`} value={item.name} onChange={e => updateItem(index, { name: e.target.value })} /></td><td><input aria-label={`Quantità ${index + 1}`} value={item.quantity} onChange={e => updateItem(index, { quantity: e.target.value })} /></td>{fields.map(k => <td key={k}><input type="number" min="0" step="0.1" aria-label={`${labels[k]} alimento ${index + 1}`} value={item[k] ?? ''} onChange={e => updateItem(index, { [k]: e.target.value === '' ? null : Number(e.target.value) })} /></td>)}<td><button aria-label={`Rimuovi alimento ${index + 1}`} onClick={() => setDraft({ ...draft, items: draft.items.filter((_, i) => i !== index) })}>×</button></td></tr>)}</tbody></table></div><p>I valori sono per la porzione intera. Cambiando la quantità, aggiorna i valori o chiedi una nuova stima.</p><div className="nutrition-actions"><button className="wl-button" onClick={() => setDraft({ ...draft, items: [...draft.items, blankItem()] })} disabled={busy || draft.items.length >= 40}>Aggiungi alimento</button><button className="wl-button wl-primary" disabled={busy || !draft.items.length || draft.items.some(i => !i.name.trim())} onClick={() => action(save)}>Conferma e salva</button><button className="wl-button" disabled={busy} onClick={() => { setDraft(null); setText('') }}>Annulla</button></div></div>}
    </article>}
    {data && <>
      <article className="wl-card"><h2>Il diario del giorno</h2>{data.entries.length === 0 && <p>Nessun pasto registrato per questa data.</p>}{data.entries.map(entry => <div className="nutrition-entry" key={entry.id}><div><strong>{entry.meal}</strong><p>{entry.text || entry.items.map(i => `${i.name} ${i.quantity}`).join(', ')}</p><small>{display(entry.items.reduce((sum, i) => sum + (i.kcal || 0), 0))} kcal · {entry.estimated ? 'stima confermata' : 'valori inseriti'}</small></div><button className="wl-button" disabled={busy || !!draft} onClick={() => edit(entry)}>Modifica</button><button className="wl-button" disabled={busy || !!draft} onClick={() => { if (window.confirm('Cancellare questo pasto dal diario e ricalcolare il giorno?')) action(async () => { await api(`${root}/entries/${entry.id}?revision=${entry.revision}`, { method: 'DELETE' }); await load() }) }}>Elimina</button></div>)}<label><input type="checkbox" checked={data.complete} disabled={busy} onChange={e => { const complete = e.target.checked; action(async () => { await api(`${root}/day/${day}/complete`, { method: 'PUT', body: JSON.stringify({ complete }) }); await load() }) }} /> Ho registrato tutti i pasti della giornata</label></article>
      <details className="wl-card"><summary>Obiettivi modificabili · {plan?.monthly_loss_kg} kg al mese</summary>{plan && <form onSubmit={e => { e.preventDefault(); action(async () => { await api(`${root}/plan`, { method: 'PUT', body: JSON.stringify(plan) }); await load(); setNotice('Obiettivi aggiornati.') }) }} className="nutrition-plan"><p>Riferimenti iniziali per il diario, da adattare con un professionista alle tue esigenze. Il budget automatico parte dal profilo e distingue le calorie acquisite da quelle non rilevate.</p><label>Obiettivo di calo · kg/mese<input type="number" min="0" max="2" step="0.1" value={plan.monthly_loss_kg} onChange={e => setPlan({ ...plan, monthly_loss_kg: Number(e.target.value) })} /></label>{(['maintenance_kcal', 'protein_g', 'carbs_g', 'fat_g', 'fiber_g'] as const).map(key => <label key={key}>{key === 'maintenance_kcal' ? 'Mantenimento totale · kcal/giorno (vuoto = automatico)' : `${labels[key as Nutrient]} · g/giorno (vuoto = riferimento iniziale)`}<input type="number" min="0" step="1" value={plan[key] ?? ''} onChange={e => setPlan({ ...plan, [key]: e.target.value === '' ? null : Number(e.target.value) })} /></label>)}<button className="wl-button wl-primary" disabled={busy}>Salva obiettivi</button></form>}</details>
      <details className="wl-card"><summary>Metodo e qualità delle stime</summary>{data.notes.map(note => <p key={note}>{note}</p>)}<p>Scostamento pianificato: circa {data.planned_deficit_kcal_day} kcal/giorno. Non è una previsione esatta del peso.</p><a href="https://www.niddk.nih.gov/health-information/weight-management/body-weight-planner" target="_blank" rel="noreferrer">Riferimento NIDDK</a></details>
      <article className="wl-card"><h2>Report salvati sul server</h2><div className="nutrition-actions">{days.map(date => <button className="wl-button" key={date} disabled={busy || !!draft} onClick={() => setDay(date)}>{date.split('-').reverse().join('/')}</button>)}</div><p>Le correzioni tardive ricalcolano anche il report del giorno interessato.</p></article>
    </>}
  </section>
}
