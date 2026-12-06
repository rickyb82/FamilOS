import { useEffect, useRef, useState } from 'react'
import { get, type Conversation, type FileOut, type Me } from '../lib/api'
import { useBranding } from '../lib/branding'
import { WindowActivity } from '../lib/desktop'
import type { HomeWidgetView, WidgetDefinition } from '../lib/homeWidgets'
import type { WidgetSize } from '../lib/home'
import CloseIcon from './CloseIcon'

export function HomeWidgetContent({ widget, me, files, conversations, chatsUnavailable, recentError, open, openFile, active }: {
  widget: HomeWidgetView; me: Me; files: FileOut[]; conversations: Conversation[]; chatsUnavailable?: boolean; recentError: string
  open: (path:string)=>void; openFile:(file:FileOut)=>void; active:boolean
}) {
  const d=widget.definition;const {brand}=useBranding();const OS_NAME=brand.name
  if(widget.app==='chat') return <section className="os-welcome"><p className="os-eyebrow">L’ASSISTENTE</p><h2>Chiedi a Emily.</h2><p>Documenti, immagini, ricerche sul web e gli strumenti della tua famiglia, in una chat.</p><button onClick={()=>open('/')}>Parla con Emily <span>↗</span></button></section>
  if(widget.app==='files') return <section className="os-widget os-recents"><div className="os-widget-heading"><h2>I tuoi file</h2><button onClick={()=>open('/documents')}>Apri Documenti ↗</button></div>{recentError&&<p className="os-empty">{recentError}</p>}{!recentError&&!files.length&&<p className="os-empty">I tuoi documenti recenti compariranno qui.</p>}{files.slice(0,widget.size==='small'?2:4).map(f=><button className="os-recent-file" key={f.id} onClick={()=>openFile(f)}><span>▤</span><span><b>{f.filename}</b><small>{new Date(f.created_at).toLocaleDateString('it-IT',{day:'numeric',month:'short'})}</small></span><span>↗</span></button>)}</section>
  if(widget.app==='history') return <section className="os-widget os-continue"><div className="os-widget-heading"><h2>Riprendi da qui</h2><button onClick={()=>open('/chats')}>Tutte le chat ↗</button></div>{[...conversations].sort((a,b)=>b.updated_at.localeCompare(a.updated_at)).slice(0,widget.size==='small'?2:3).map(c=><button key={c.id} onClick={()=>open('/c/'+c.id)}><span>{c.shared?'🔗':'✳'}</span><span>{c.title}</span><span>→</span></button>)}{chatsUnavailable && <button onClick={()=>window.dispatchEvent(new Event('familai:conversations'))}>Impossibile aggiornare le chat · Riprova</button>}{!chatsUnavailable&&!conversations.length&&<p className="os-empty">Le tue conversazioni con Emily compariranno qui.</p>}</section>
  if(widget.app==='guide')return <section className="os-widget os-home-guide"><button onClick={()=>open('/guide')}><strong>Guida {OS_NAME}</strong><span>Scopri le funzioni del tuo spazio ↗</span></button></section>
  return null
}

export function HomeWidgetPicker({definitions,selected,filter,onAdd,onClose}:{definitions:WidgetDefinition[];selected:{app:string;kind:string}[];filter?:string;onAdd:(d:WidgetDefinition,size:WidgetSize)=>void;onClose:()=>void}){
  const [search,setSearch]=useState(''),[sizes,setSizes]=useState<Record<string,WidgetSize>>({})
  const dialog=useRef<HTMLElement>(null)
  useEffect(()=>{
    const previous=document.activeElement as HTMLElement|null
    const trap=(e:KeyboardEvent)=>{if(e.key!=='Tab')return;const controls=Array.from(dialog.current?.querySelectorAll<HTMLElement>('button:not(:disabled),input,select,a[href]')||[]);const first=controls[0],last=controls[controls.length-1];if(e.shiftKey&&document.activeElement===first){e.preventDefault();last?.focus()}else if(!e.shiftKey&&document.activeElement===last){e.preventDefault();first?.focus()}}
    window.addEventListener('keydown',trap);return()=>{window.removeEventListener('keydown',trap);previous?.focus()}
  },[])
  useEffect(()=>{const key=(e:KeyboardEvent)=>{if(e.key==='Escape')onClose()};window.addEventListener('keydown',key);return()=>window.removeEventListener('keydown',key)},[onClose])
  const shown=definitions.filter(d=>(!filter||d.app===filter)&&`${d.title} ${d.description} ${d.app_name || d.app}`.toLowerCase().includes(search.toLowerCase()))
  return <div className="os-widget-picker-overlay" onClick={onClose}><section ref={dialog} className="os-widget-picker" role="dialog" aria-modal="true" aria-label="Aggiungi widget alla Home" onClick={e=>e.stopPropagation()}><header><div><p className="os-eyebrow">LA TUA HOME</p><h2>Scegli i tuoi widget</h2></div><button aria-label="Chiudi catalogo widget" onClick={onClose}><CloseIcon size={20} /></button></header><p>Solo quelli che vuoi. Puoi spostarli e ridimensionarli insieme alle app.</p><input autoFocus aria-label="Cerca widget" placeholder="Cerca un’app o un widget…" value={search} onChange={e=>setSearch(e.target.value)} /><div className="os-widget-catalogue">{shown.map(d=>{const key=d.app+':'+d.kind,already=selected.some(w=>w.app===d.app&&w.kind===d.kind);return <article key={key}><span className="os-widget-catalogue-app">{d.app_name || ({chat:'Emily',files:'Documenti',history:'Chat',guide:'Guida',semaforo:'Semaforo'} as any)[d.app] || d.app}</span><h3>{d.title}</h3><p>{d.description}</p><footer><select aria-label={`Dimensione di ${d.title}`} value={sizes[key]||d.default_size} onChange={e=>setSizes({...sizes,[key]:e.target.value as WidgetSize})}><option value="small">Piccolo</option><option value="medium">Medio</option><option value="large">Grande</option></select><button disabled={already||selected.length>=24} onClick={()=>onAdd(d,sizes[key]||d.default_size)}>{already?'Già nella Home':'＋ Aggiungi'}</button></footer></article>})}{!shown.length&&<p>Nessun widget disponibile per questa selezione. Le app di Studio APP possono offrirne tramite il proprio progetto.</p>}</div></section></div>
}
