import { useEffect, useMemo, useRef, useState, type ReactNode, type PointerEvent as ReactPointerEvent } from 'react'
import { arrangeHome, cellsOf, cellFromPointer, columnsFor, screenForWidth, GRID_GAP, GRID_ROW, type Cell } from '../lib/homeGeometry'
import { widgetSpan, type HomeWidgetView } from '../lib/homeWidgets'
import type { HomeWidget, WidgetSize } from '../lib/home'
import AppIcon from './AppIcon'
import type { Me } from '../lib/api'
import { appTitle, type AppEntry } from '../lib/desktop'
import { addToHome, dissolveFolder, dropOnto, homeTiles, materialize, moveOutOfFolder, moveTile, removeFromHome, renameFolder, type HomeLayout, type HomeTile } from '../lib/home'
import CloseIcon, { MinusIcon } from './CloseIcon'

type Drag = { cell?: Cell | null; key: string; x: number; y: number; width: number; over: { key: string; mode: 'combine' | 'before' | 'after' } | null }
type Menu = { x: number; y: number; tile: HomeTile }
const HOLD_MS = 380
const MOVE_PX = 8

/**
 * «Le tue app» nella Home: icone e cartelle come sulla schermata Home di un telefono. Trascina un'icona sopra un'altra
 * per fare una cartella, sopra una cartella per metterla dentro, tra le altre per cambiare ordine (sul telefono: tieni
 * premuto, poi trascina). «Modifica» mostra i comandi per togliere un'app dalla Home (resta nell'area App) e per
 * rinominare o sciogliere una cartella; il tasto destro apre lo stesso menu. La disposizione è salvata nel profilo.
 */
export default function HomeGrid({ me, apps, layout, onChange, launch, editing, setEditing, phone, widgets = [], renderWidget, onAddWidgets }: {
  me: Me; apps: AppEntry[]; layout: HomeLayout; onChange: (next: HomeLayout) => void
  launch: (app: AppEntry, fresh?: boolean) => void; editing: boolean; setEditing: (value: boolean) => void; phone: boolean
  widgets?: HomeWidgetView[]; renderWidget?: (widget: HomeWidgetView) => ReactNode; onAddWidgets?: () => void
}) {
  const spatial=!!renderWidget
  const [width,setWidth]=useState(1000)
  const screen=screenForWidth(width),columns=columnsFor(screen)
  const tiles = homeTiles(layout, apps)
  const entries=useMemo(()=>[...widgets.map(w=>({key:'widget:'+w.id,...widgetSpan(w)})),...tiles.map(t=>({key:t.key,w:1,h:1}))],[layout,apps,widgets])
  const rects=useMemo(()=>spatial?arrangeHome(entries,columns,layout.positions?.[screen]):{},[entries,columns,layout.positions,screen,spatial])
  const [drag, setDrag] = useState<Drag | null>(null)
  const [openFolder, setOpenFolder] = useState<string | null>(null)
  const [menu, setMenu] = useState<Menu | null>(null)
  const [renaming, setRenaming] = useState('')
  const grid = useRef<HTMLDivElement>(null)
  const dragged = useRef(false)
  const cancelGesture=useRef<(()=>void)|null>(null)
  useEffect(()=>()=>cancelGesture.current?.(),[])
  const dragRef = useRef<Drag | null>(null)
  const current = useRef({ layout, tiles, entries, rects, screen, columns, widgets })
  current.current = { layout, tiles, entries, rects, screen, columns, widgets }
  const folder = tiles.find((t): t is Extract<HomeTile, { kind: 'folder' }> => t.kind === 'folder' && t.id === openFolder) || null
  const change = (next: HomeLayout) => onChange(next)
  const specs=():HomeWidget[]=>current.current.layout.widgets ?? current.current.widgets.map(({definition,...w})=>w)
  const explicit = () => ({...materialize(current.current.layout, apps),...(spatial?{widgets:specs()}: {})})
  useEffect(()=>{
    if(!spatial||!grid.current)return
    if(typeof ResizeObserver==='undefined')return
    setWidth(grid.current.clientWidth)
    const observer=new ResizeObserver(records=>setWidth(records[0].contentRect.width))
    observer.observe(grid.current)
    return ()=>observer.disconnect()
  },[spatial])
  const cell=(x:number,y:number):Cell|null=>{
    if(!spatial||!grid.current)return null
    const bounds=grid.current.getBoundingClientRect()
    return x<bounds.left-8||x>bounds.right+8||y<bounds.top-8?null:cellFromPointer(x,y,bounds,current.current.columns)
  }
  function place(key:string,point:Cell){
    const c=current.current
    const saved={...cellsOf(c.rects),[key]:point}
    const next=cellsOf(arrangeHome(c.entries,c.columns,saved,key))
    change({...explicit(),positions:{...c.layout.positions,[c.screen]:next}})
  }
  function arrows(e:React.KeyboardEvent,key:string){
    if(!editing||!spatial||!['ArrowLeft','ArrowRight','ArrowUp','ArrowDown'].includes(e.key))return
    e.preventDefault()
    const at=current.current.rects[key];if(!at)return
    place(key,{x:at.x+(e.key==='ArrowRight'?1:e.key==='ArrowLeft'?-1:0),y:at.y+(e.key==='ArrowDown'?1:e.key==='ArrowUp'?-1:0)})
  }
  function resizeWidget(widget:HomeWidgetView,size:WidgetSize){
    const c=current.current,key='widget:'+widget.id
    const entries=c.entries.map(e=>e.key===key?{key,...widgetSpan({...widget,size})}:e)
    const next=cellsOf(arrangeHome(entries,c.columns,cellsOf(c.rects),key))
    change({...explicit(),widgets:specs().map(w=>w.id===widget.id?{...w,size}:w),positions:{...c.layout.positions,[c.screen]:next}})
  }

  useEffect(() => {
    if (!menu) return
    const close = () => setMenu(null)
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') setMenu(null) }
    window.addEventListener('pointerdown', close); window.addEventListener('keydown', key); window.addEventListener('resize', close)
    return () => { window.removeEventListener('pointerdown', close); window.removeEventListener('keydown', key); window.removeEventListener('resize', close) }
  }, [menu])
  useEffect(() => { if (openFolder && !folder) setOpenFolder(null) }, [openFolder, folder])

  /** Where the pointer is over the grid: a tile to combine with, or a gap before/after a tile. */
  function target(x: number, y: number, key: string): Drag['over'] {
    const element = document.elementFromPoint(x, y)?.closest<HTMLElement>('[data-key]')
    if (!element || element.dataset.key === key || !grid.current?.contains(element)) return null
    const rect = element.getBoundingClientRect()
    // on the icon itself: group (an app onto an app makes a folder, onto a folder enters it); beside it: reorder
    const icon = element.querySelector('.os-icon')?.getBoundingClientRect()
    const onIcon = !!icon && x >= icon.left - 4 && x <= icon.right + 4 && y >= icon.top - 4 && y <= icon.bottom + 4
    if (key.startsWith('app:') && onIcon) return { key: element.dataset.key!, mode: 'combine' }
    return { key: element.dataset.key!, mode: x < rect.left + rect.width / 2 ? 'before' : 'after' }
  }
  function drop(d: Drag) {
    const { tiles: list } = current.current
    const base = explicit()
    if(spatial && d.over?.mode!=='combine'){if(d.cell)place(d.key,d.cell);return}
    if (!d.over) return
    if (d.over.mode === 'combine') {
      const next=dropOnto(base,d.key.slice(4),d.over.key)
      if(spatial){
        const folder=homeTiles(next,apps).find(t=>t.kind==='folder'&&t.apps.some(a=>a.id===d.key.slice(4)))
        const at=current.current.rects[d.over.key]
        if(folder&&at)next.positions={...next.positions,[screen]:{...cellsOf(current.current.rects),[folder.key]:{x:at.x,y:at.y}}}
      }
      change(next);return
    }
    const index = list.findIndex(t => t.key === d.over!.key)
    const before = d.over.mode === 'before' ? d.over.key : (list[index + 1]?.key ?? null)
    change(moveTile(base, d.key, before))
  }
  function press(e: ReactPointerEvent<HTMLElement>, tile: {key:string}) {
    if (e.button !== 0 || menu) return
    cancelGesture.current?.()
    const element = e.currentTarget
    const pointerId=e.pointerId
    const startX = e.clientX, startY = e.clientY
    const rect = element.getBoundingClientRect()
    const touch = e.pointerType === 'touch'
    if(!touch){try{element.setPointerCapture(e.pointerId)}catch{/* pointer ended */}}
    let active = false, moved = false, timer = 0
    const begin = () => {
      window.clearTimeout(timer)
      active = true; dragged.current = true
      setEditing(true)
      try { element.setPointerCapture(e.pointerId) } catch { /* the pointer is gone */ }
      dragRef.current = { key: tile.key, x: startX - rect.width / 2, y: startY - rect.height / 2, width: rect.width, over: null, cell:null }
      setDrag(dragRef.current)
    }
    timer = window.setTimeout(begin, HOLD_MS)
    const move = (ev: PointerEvent) => {
      if(ev.pointerId!==pointerId)return
      if(!ev.buttons){end();return}
      const dx = ev.clientX - startX, dy = ev.clientY - startY
      if (!active) {
        if (Math.hypot(dx, dy) < MOVE_PX) return
        if (touch) { window.clearTimeout(timer); end(); return }   // the finger is scrolling, not holding
        begin()
      }
      if(Math.hypot(dx,dy)>=MOVE_PX)moved=true
      ev.preventDefault()
      if (!dragRef.current) return
      dragRef.current = { ...dragRef.current, x: ev.clientX - rect.width / 2, y: ev.clientY - rect.height / 2, over: target(ev.clientX, ev.clientY, tile.key), cell:cell(ev.clientX,ev.clientY) }
      setDrag(dragRef.current)
      if(spatial){const scroller=grid.current?.closest<HTMLElement>('.os-home');if(scroller){const r=scroller.getBoundingClientRect();if(ev.clientY>r.bottom-45)scroller.scrollTop+=20;else if(ev.clientY<r.top+45)scroller.scrollTop-=20}}
    }
    const end = (ev?: PointerEvent) => {
      if(ev&&ev.pointerId!==pointerId)return
      window.clearTimeout(timer)
      window.removeEventListener('pointermove',move);window.removeEventListener('pointerup',end);window.removeEventListener('pointercancel',end);window.removeEventListener('blur',blur);window.removeEventListener('keydown',escape)
      element.removeEventListener('lostpointercapture',lost)
      cancelGesture.current=null
      try{if(element.hasPointerCapture(pointerId))element.releasePointerCapture(pointerId)}catch{/* element removed */}
      if (!active) return
      active=false
      const d = dragRef.current
      dragRef.current = null; setDrag(null)
      if (d && moved && ev?.type === 'pointerup') drop({ ...d, over: target(ev.clientX, ev.clientY, tile.key), cell:cell(ev.clientX,ev.clientY) })
      window.setTimeout(() => { dragged.current = false }, 0)
    }
    const blur=()=>end(),lost=()=>end(),escape=(ev:KeyboardEvent)=>{if(ev.key==='Escape')end()}
    cancelGesture.current=()=>end()
    window.addEventListener('pointermove',move,{passive:false});window.addEventListener('pointerup',end);window.addEventListener('pointercancel',end);window.addEventListener('blur',blur);window.addEventListener('keydown',escape)
    element.addEventListener('lostpointercapture',lost)
  }
  function click(e: React.MouseEvent, tile: HomeTile) {
    if (dragged.current) { e.preventDefault(); return }
    if (tile.kind === 'folder') { setOpenFolder(tile.id); setRenaming(''); return }
    if (editing) return
    launch(tile.app, e.shiftKey)
  }
  function context(e: React.MouseEvent, tile: HomeTile) {
    e.preventDefault()
    const x = Math.min(e.clientX, window.innerWidth - 230), y = Math.min(e.clientY, window.innerHeight - 190)
    window.setTimeout(() => setMenu({ x, y, tile }), 0)
  }
  const dragTile = drag ? tiles.find(t => t.key === drag.key) : null
  const label = (tile: HomeTile) => tile.kind === 'app' ? appTitle(tile.app, me) : tile.name

  return <>
    <div className="os-section-heading"><h2>{spatial?'La tua Home':'Le tue app'}</h2><span>{editing ? 'Trascina per spostare o raggruppare · frecce per posizionare · − toglie dalla Home' : `${tiles.length} ${tiles.length === 1 ? 'voce' : 'voci'} · ${phone ? 'tieni premuto per spostare' : 'trascina per spostare o raggruppare · Maiusc+clic apre una nuova finestra'}`}</span>
      {editing && onAddWidgets && <button className="os-edit-toggle" onClick={onAddWidgets}>＋ Widget</button>}
      {editing && spatial && <button className="os-edit-toggle" onClick={()=>change({...explicit(),positions:{...layout.positions,[screen]:{}}})}>Riorganizza</button>}
      <button className={`os-edit-toggle ${editing ? 'selected' : ''}`} onClick={() => { setEditing(!editing); setMenu(null) }}>{editing ? 'Fine' : 'Modifica'}</button></div>
    <div className={`os-app-grid ${editing ? 'is-editing' : ''} ${drag ? 'is-dragging' : ''} ${spatial?'os-home-canvas':''}`} ref={grid} style={spatial?{gridTemplateColumns:`repeat(${columns},minmax(0,1fr))`,gridAutoRows:GRID_ROW,gap:GRID_GAP}:undefined}>
      {widgets.map(widget=>{const r=rects['widget:'+widget.id];if(!r)return null;return <div key={'widget:'+widget.id} data-key={'widget:'+widget.id} className={`os-canvas-widget ${drag?.key==='widget:'+widget.id?'is-lifted':''}`} style={{gridColumn:`${r.x+1} / span ${r.w}`,gridRow:`${r.y+1} / span ${r.h}`}} onPointerDown={e=>{if(!(e.target as HTMLElement).closest('button,a,input,select,textarea,iframe'))press(e,{key:'widget:'+widget.id})}}>
        {editing && <div className="os-widget-edit-bar"><button aria-label={`Sposta widget ${widget.definition.title}`} title="Trascina o usa le frecce" onPointerDown={e=>{e.stopPropagation();press(e,{key:'widget:'+widget.id})}} onKeyDown={e=>arrows(e,'widget:'+widget.id)}>⠿ {widget.definition.title}</button><select aria-label={`Dimensione widget ${widget.definition.title}`} value={widget.size} onChange={e=>resizeWidget(widget,e.target.value as WidgetSize)}><option value="small">Piccolo</option><option value="medium">Medio</option><option value="large">Grande</option></select><button aria-label={`Togli widget ${widget.definition.title}`} onClick={()=>change({...explicit(),widgets:specs().filter(w=>w.id!==widget.id)})}><MinusIcon size={11} width={7} /></button></div>}
        <div className="os-canvas-widget-body">{renderWidget?.(widget)}</div>
      </div>})}
      {tiles.map(tile => {
        const over = drag?.over?.key === tile.key ? drag.over.mode : null
        return <div key={tile.key} data-key={tile.key} style={spatial&&rects[tile.key]?{gridColumn:rects[tile.key].x+1,gridRow:rects[tile.key].y+1}:undefined} className={`os-tile ${tile.kind === 'folder' ? 'os-tile-folder' : ''} ${drag?.key === tile.key ? 'is-lifted' : ''} ${over ? 'os-drop-' + over : ''}`}>
          <button className="os-tile-main" title={tile.kind === 'app' ? tile.app.description : `${tile.apps.length} app`} aria-haspopup={tile.kind === 'folder' ? 'dialog' : undefined} aria-label={tile.kind === 'folder' ? `Cartella ${tile.name}, ${tile.apps.length} app` : undefined}
            onKeyDown={e=>arrows(e,tile.key)} onPointerDown={e => press(e, tile)} onClick={e => click(e, tile)} onContextMenu={e => context(e, tile)}>
            {tile.kind === 'app' ? <AppIcon app={tile.app} /> : <span className="os-icon os-folder-icon" aria-hidden="true"><span className="os-folder-mini">{tile.apps.slice(0, 4).map(a => <AppIcon key={a.id} app={a} />)}</span></span>}
            <span>{label(tile)}</span>
          </button>
          {editing && tile.kind === 'app' && <button className="os-tile-badge" aria-label={`Togli ${label(tile)} dalla Home`} title="Togli dalla Home (resta in App)" onClick={() => change(removeFromHome(explicit(), tile.app.id))}><MinusIcon size={20} square /></button>}
          {editing && tile.kind === 'folder' && <button className="os-tile-badge os-tile-badge-edit" aria-label={`Modifica la cartella ${tile.name}`} title="Rinomina o sciogli" onClick={() => { setOpenFolder(tile.id); setRenaming(tile.name) }}>✎</button>}
        </div>
      })}
      {spatial && drag?.cell && (()=>{const entry=entries.find(e=>e.key===drag.key);if(!entry)return null;return <div className="os-home-drop-cell" aria-hidden="true" style={{gridColumn:`${Math.min(columns-entry.w,drag.cell.x)+1} / span ${entry.w}`,gridRow:`${Math.min(80-entry.h,drag.cell.y)+1} / span ${entry.h}`}}/>})()}
      {!tiles.length && !widgets.length && <p className="os-empty os-home-empty">Nessuna app nella Home: aprile da App nel dock e aggiungile con «+ Home».</p>}
    </div>
    {drag && dragTile && <div className="os-tile-ghost" style={{ left: drag.x, top: drag.y, width: drag.width }} aria-hidden="true">
      {dragTile.kind === 'app' ? <AppIcon app={dragTile.app} /> : <span className="os-icon os-folder-icon"><span className="os-folder-mini">{dragTile.apps.slice(0, 4).map(a => <AppIcon key={a.id} app={a} />)}</span></span>}<span>{label(dragTile)}</span></div>}
    {drag && !dragTile && <div className="os-tile-ghost os-widget-ghost" style={{left:drag.x,top:drag.y,width:drag.width}} aria-hidden="true">{widgets.find(w=>'widget:'+w.id===drag.key)?.definition.title || 'Widget'}</div>}
    {menu && <div className="os-context-menu" role="menu" style={{ left: menu.x, top: menu.y }} onPointerDown={e => e.stopPropagation()}>
      {menu.tile.kind === 'app' ? (({ app }) => <>
        <button role="menuitem" onClick={() => { setMenu(null); launch(app) }}>Apri</button>
        <button role="menuitem" onClick={() => { setMenu(null); launch(app, true) }}>Apri in una nuova finestra</button>
        <button role="menuitem" onClick={() => { setMenu(null); change(removeFromHome(explicit(), app.id)) }}>Togli dalla Home</button>
      </>)(menu.tile) : (({ id, name }) => <>
        <button role="menuitem" onClick={() => { setMenu(null); setOpenFolder(id); setRenaming('') }}>Apri</button>
        <button role="menuitem" onClick={() => { setMenu(null); setOpenFolder(id); setRenaming(name) }}>Rinomina</button>
        <button role="menuitem" onClick={() => { setMenu(null); change(dissolveFolder(explicit(), id)) }}>Sciogli cartella</button>
      </>)(menu.tile)}
    </div>}
    {folder && <div className="os-folder-overlay" onClick={() => setOpenFolder(null)}>
      <section className="os-folder" role="dialog" aria-modal="true" aria-label={`Cartella ${folder.name}`} onClick={e => e.stopPropagation()}>
        <header>
          {renaming !== '' || editing ? <form onSubmit={e => { e.preventDefault(); change(renameFolder(explicit(), folder.id, renaming || folder.name)); setRenaming('') }}>
            <input value={renaming || ''} placeholder={folder.name} maxLength={30} autoFocus aria-label="Nome della cartella" onChange={e => setRenaming(e.target.value)} onFocus={e => { if (!renaming) setRenaming(folder.name); e.target.select() }} />
            <button type="submit" className="primary">Salva nome</button>
          </form> : <h3>{folder.name}</h3>}
          <button className="os-folder-close" onClick={() => setOpenFolder(null)} aria-label="Chiudi cartella"><CloseIcon size={16} square /></button>
        </header>
        <div className="os-folder-grid">{folder.apps.map(app => <div className="os-tile" key={app.id}>
          <button className="os-tile-main" title={app.description} onClick={e => { if (!editing) { setOpenFolder(null); launch(app, e.shiftKey) } }}><AppIcon app={app} /><span>{appTitle(app, me)}</span></button>
          {editing && <button className="os-tile-badge" aria-label={`Togli ${appTitle(app, me)} dalla Home`} title="Togli dalla Home (resta in App)" onClick={() => change(removeFromHome(explicit(), app.id))}><MinusIcon size={20} square /></button>}
          {editing && <button className="os-tile-out" onClick={() => change(moveOutOfFolder(explicit(), folder.id, app.id))}>⇡ Fuori dalla cartella</button>}
        </div>)}</div>
        <footer>
          <button onClick={() => setEditing(!editing)}>{editing ? 'Fine' : 'Modifica'}</button>
          {editing && <button onClick={() => { change(dissolveFolder(explicit(), folder.id)); setOpenFolder(null) }}>Sciogli cartella</button>}
          <span>{editing ? 'Le app tolte restano nell’area App del dock.' : 'Clic su un’app per aprirla.'}</span>
        </footer>
      </section>
    </div>}
  </>
}

/** The «+ Home» badge of the launcher and the catalog: adds an app to the Home or takes it away. */
export function toggleHome(layout: HomeLayout, apps: AppEntry[], appId: string, present: boolean): HomeLayout {
  const base = materialize(layout, apps)
  return present ? removeFromHome(base, appId) : addToHome(base, appId)
}
