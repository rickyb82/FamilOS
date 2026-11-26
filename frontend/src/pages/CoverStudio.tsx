import { useEffect, useRef, useState } from 'react'
import { del, get, post } from '../lib/api'
import './CoverStudio.css'

type Artwork = { id: string; title: string; prompt: string; style: string; created: number; provider?: string; fallback_reason?: string }
type Job = { id: string; status: string; image_id?: string; error?: string }
type Device = { id: string; name: string; created: number }
const root = '/cover/v1'
const content = (id: string, thumb = false) => `/api${root}/images/${encodeURIComponent(id)}/content${thumb ? '?thumbnail=true' : ''}`
const styles = [['illustration', 'Illustrazione'], ['photo', 'Fotografia'], ['minimal', 'Minimal']] as const

export default function CoverStudio() {
  const [images, setImages] = useState<Artwork[]>([]), [devices, setDevices] = useState<Device[]>([])
  const [selected, setSelected] = useState(''), [prompt, setPrompt] = useState(''), [style, setStyle] = useState('illustration')
  const [provider, setProvider] = useState('auto')
  const [referenceId, setReferenceId] = useState(''), [referenceName, setReferenceName] = useState(''), [uploading, setUploading] = useState(false)
  const [job, setJob] = useState<Job | null>(null), [busy, setBusy] = useState(false), [error, setError] = useState('')
  const [pair, setPair] = useState<{ qr_png_data_url: string; expires_at: number } | null>(null)
  const [pairExpired, setPairExpired] = useState(false), [view, setView] = useState<'studio' | 'devices'>('studio')
  const poll = useRef<ReturnType<typeof setTimeout>>()
  const alive = useRef(true)
  async function refresh() {
    const [gallery, phones] = await Promise.all([get<Artwork[]>(`${root}/images`), get<Device[]>(`${root}/devices`)])
    if (alive.current) { setImages(gallery); setDevices(phones) }
  }
  useEffect(() => {
    alive.current = true
    refresh().catch(e => setError(e.message))
    return () => { alive.current = false; clearTimeout(poll.current) }
  }, [])
  useEffect(() => {
    if (!pair) return
    setPairExpired(false)
    const timer = setTimeout(() => setPairExpired(true), Math.max(0, pair.expires_at * 1000 - Date.now()))
    return () => clearTimeout(timer)
  }, [pair])
  async function track(id: string) {
    try {
      const next = await get<Job>(`${root}/jobs/${id}`)
      if (!alive.current) return
      setJob(next)
      if (next.status === 'completed') { setBusy(false); await refresh(); setSelected(next.image_id || '') }
      else if (next.status === 'failed') { setBusy(false); setError(next.error || 'Generazione non riuscita') }
      else poll.current = setTimeout(() => track(id), 2500)
    } catch (e: any) { if (alive.current) { setError(e.message); setBusy(false) } }
  }
  async function generate() {
    setBusy(true); setError('')
    try {
      const next = await post<Job>(`${root}/generate`, { request_id: crypto.randomUUID(), prompt: prompt.trim(), style, provider, ...(referenceId ? { reference_file_id: referenceId } : {}) })
      if (!alive.current) return
      setJob(next); track(next.id)
    } catch (e: any) { setError(e.message); setBusy(false) }
  }
  async function uploadReference(file?: File) {
    if (!file) return
    setUploading(true); setError('')
    try {
      const form = new FormData(); form.append('file', file)
      const next = await post<{ file_id: string }>(`${root}/references`, form)
      setReferenceId(next.file_id); setReferenceName(file.name); setStyle('photo')
    } catch (e: any) { setError(e.message) } finally { setUploading(false) }
  }
  async function pairPhone() {
    setError('')
    try { setPair(await post(`${root}/devices/pair`)) } catch (e: any) { setError(e.message) }
  }
  const artwork = images.find(i => i.id === selected) || images[0]
  return <main className="cover-studio">
    <header className="cover-header"><div><span className="cover-eyebrow">FAMILOS · E-INK</span><h1>Cover Studio<span>●</span></h1></div>
      <button className="cover-device-toggle" onClick={() => { setView(view === 'studio' ? 'devices' : 'studio'); refresh().catch(e => setError(e.message)) }}>{view === 'studio' ? `iPhone · ${devices.length} collegat${devices.length === 1 ? 'o' : 'i'}` : '← Torna allo studio'}</button></header>
    {error && <div className="cover-error" role="alert">{error}<button onClick={() => setError('')} aria-label="Chiudi errore">×</button></div>}
    {view === 'devices' ? <section className="cover-pair-layout"><div className="cover-card"><span className="cover-eyebrow">PORTA LE TUE IMMAGINI CON TE</span><h2>Dal tuo studio alla cover.</h2><p>Apri Cover Studio sull’iPhone, entra in Impostazioni e scegli «Scansiona QR FamilOS».</p>
      <button className="cover-primary" onClick={pairPhone}>Crea QR di associazione</button>
      {pair && !pairExpired && <div className="cover-qr"><img src={pair.qr_png_data_url} alt="QR per associare Cover Studio" /><p>Valido 5 minuti, utilizzabile una sola volta.</p></div>}
      {pairExpired && <p>QR scaduto. Crea un nuovo codice per continuare.</p>}</div>
      <div className="cover-card"><h2>I tuoi dispositivi</h2>{!devices.length && <p>Nessun iPhone ancora associato.</p>}{devices.map(d => <div className="cover-device" key={d.id}><div><strong>{d.name}</strong><small>Associato il {new Date(d.created * 1000).toLocaleDateString('it-IT')}</small></div><button onClick={async () => { try { await del(`${root}/devices/${d.id}`); await refresh() } catch (e: any) { setError(e.message) } }}>Revoca</button></div>)}</div></section> : <>
      <div className="cover-workspace"><section className="cover-hero" aria-label="Anteprima circolare"><span className="cover-eyebrow">LA TUA PROSSIMA COVER</span>
        <div className="cover-orbit"><div className="cover-disc">{artwork ? <img src={content(artwork.id)} alt={artwork.title} /> : <div className="cover-empty-mark">✳<small>Una nuova idea.<br />Un nuovo lato di te.</small></div>}</div><span className="cover-orbit-dot" /></div>
        <div className="cover-hero-caption"><strong>{artwork ? artwork.title : 'Fatta per essere tua.'}</strong><span>{artwork ? new Date(artwork.created * 1000).toLocaleString('it-IT') : 'Crea la prima immagine con Emily.'}</span>{artwork?.provider && <span>{artwork.provider === 'comfyui' ? 'Creata con FLUX locale' : artwork.fallback_reason ? 'Creata con OpenAI · FLUX non disponibile' : 'Creata con OpenAI'}</span>}</div>
      </section><section className="cover-create cover-card"><span className="cover-eyebrow">DALL’IDEA ALL’IMMAGINE</span><h2>Cosa vuoi portare<br />sulla tua cover?</h2><p>Descrivi un’idea. Al resto pensa l’AI di FamilOS.</p>
        <label htmlFor="cover-reference">Oppure parti da una tua foto</label><input id="cover-reference" type="file" accept="image/jpeg,image/png,image/webp" disabled={busy || uploading} onChange={e => uploadReference(e.target.files?.[0])} />
        {uploading && <p role="status">Caricamento della foto su FamilOS…</p>}
        {referenceId && <p className="cover-reference-note">{referenceName} · foto di riferimento <button onClick={() => { setReferenceId(''); setReferenceName('') }} disabled={busy}>Rimuovi foto</button></p>}
        <label htmlFor="cover-prompt">{referenceId ? 'Cosa cambiare e quale resa desideri?' : 'La tua idea'}</label><textarea id="cover-prompt" maxLength={2000} value={prompt} onChange={e => setPrompt(e.target.value)} placeholder={referenceId ? 'Mantieni il soggetto, cambia lo sfondo con un bosco autunnale. Resa cinematografica, luce calda…' : 'Un astronauta che pesca stelle, un paesaggio lunare, il mio animale preferito…'} />
        <label htmlFor="cover-provider">Generatore</label><select id="cover-provider" value={provider} onChange={e => setProvider(e.target.value)}><option value="auto">Predefinito di FamilOS</option><option value="comfyui">FLUX · ComfyUI locale</option><option value="openai">OpenAI</option></select>
        <div className="cover-styles" aria-label="Stile dell’immagine">{styles.map(([id, label]) => <button key={id} aria-pressed={style === id} onClick={() => setStyle(id)}>{label}</button>)}</div>
        <button className="cover-primary" disabled={busy || uploading || prompt.trim().length < 3} onClick={generate}>{busy ? 'Creazione in corso…' : referenceId ? '✦ Modifica con FamilOS' : '✦ Genera con FamilOS'}<span>↗</span></button>
        <p className="cover-note">{busy ? 'Puoi continuare a usare il telefono: l’immagine viene creata sul server.' : 'FLUX ha la priorità. OpenAI solo su scelta manuale o se FLUX non è disponibile.'}</p>
        {job?.status === 'completed' && <p className="cover-success" role="status">Pronta nella galleria. Aprila sull’iPhone e premi «Invia alla cover».</p>}
      </section></div>
      <section className="cover-library"><header><div><span className="cover-eyebrow">LE TUE CREAZIONI</span><h2>Una galleria tutta tua.</h2></div><button onClick={() => refresh().catch(e => setError(e.message))}>Aggiorna ↻</button></header>
        {!images.length ? <div className="cover-library-empty">La tua prima idea parte da qui. Descrivila nello studio.</div> : <div className="cover-gallery">{images.map(i => <button className={`cover-artwork ${artwork?.id === i.id ? 'selected' : ''}`} key={i.id} onClick={() => setSelected(i.id)} aria-pressed={artwork?.id === i.id}><img src={content(i.id, true)} loading="lazy" alt={i.title} /><strong>{i.title}</strong><small>{new Date(i.created * 1000).toLocaleDateString('it-IT')}</small></button>)}</div>}
      </section>
    </>}
  </main>
}
