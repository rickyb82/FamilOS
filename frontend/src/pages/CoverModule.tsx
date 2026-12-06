import { useEffect, useState } from 'react'
import { get, put } from '../lib/api'

export default function CoverModule() {
  const [enabled, setEnabled] = useState<boolean | null>(null), [busy, setBusy] = useState(false), [error, setError] = useState('')
  useEffect(() => { get('/admin/cover-module').then(v => setEnabled(v.enabled)).catch(e => setError(e.message)) }, [])
  async function toggle() {
    setBusy(true); setError('')
    try { await put('/admin/cover-module', { enabled: !enabled, confirm_maintenance: true }); window.location.reload() }
    catch (e: any) { setError(e.message); setBusy(false) }
  }
  return <section className="card stack" aria-label="Installazione Cover Studio"><h3>Cover Studio</h3><p>Generazione immagini con l’AI di FamilOS, galleria personale e app iPhone per la cover e-ink.</p><button disabled={enabled === null || busy} onClick={toggle}>{enabled ? 'Disattiva conservando galleria e associazioni' : 'Installa Cover Studio'}</button><p className="muted small">Modulo opzionale. L’associazione dell’iPhone si gestisce dentro Cover Studio.</p>{error && <p role="alert">{error}</p>}</section>
}
