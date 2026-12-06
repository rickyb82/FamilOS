import { useCallback, useEffect, useMemo, useRef, useState, type PointerEvent } from 'react'
import { restoreWindowOnDrag, snapZone, zoneStyle, zones } from '../lib/windowLayout'
import AppIcon from './AppIcon'
import AppWindowBoundary from './AppWindowBoundary'
import { lockSession } from './LockScreen'
import DesktopCalls from './DesktopCalls'
import AppLauncher from './AppLauncher'
import WindowRouter from './WindowRouter'
import Notifications from './Notifications'
import Approvals from './Approvals'
import { onReadRecovery, useLiveEvents } from '../lib/events'
import { useAuth } from '../lib/auth'
import { get, post, put, type Conversation, type FileOut } from '../lib/api'
import { appForPath, appTitle, desktopApps, launchPath, restoreWindows, windowAppId, WindowActivity, WindowCommands, type AppEntry, type DesktopWindow, WindowBarSlot } from '../lib/desktop'
import { addHomeWidget, homeAppIds, homeLayoutOf, type HomeLayout } from '../lib/home'
import HomeGrid, { toggleHome } from './HomeGrid'
import { HomeWidgetContent, HomeWidgetPicker } from './HomeWidgets'
import { selectedWidgets, visibleWidgets, widgetCatalogue, type WidgetDefinition } from '../lib/homeWidgets'
import { appearanceOf, type Appearance } from '../lib/appearance'
import { canEdit, editorPath } from '../lib/artcraft'
import { useBranding } from '../lib/branding'
import { wireNative } from '../lib/native'
import { WorkspaceRoutes } from '../WorkspaceRoutes'
import '../desktop.css'
import CloseIcon, { CLOSE_PATH } from './CloseIcon'

const uid = () => crypto.randomUUID()
/** The access pages (login, passkey enrollment, password reset): once inside they lead to the Home, never to a window
 *  or a reload (a reload of /enroll right after the enrollment looped forever). */
const ACCESS_PATHS = ['/login', '/enroll', '/reset', '/forgot', '/kids']
const isAccessPath = (path: string) => ACCESS_PATHS.includes(path.split(/[?#]/)[0])
const initialPath = () => window.location.pathname + window.location.search + window.location.hash
/** Apps always in the dock (the others appear while they run). */
const PINNED = ['chat', 'files', 'messages', 'projects']

/**
 * La scrivania di FamilOS: barra in alto, home con i widget, finestre indipendenti (trascinamento, ridimensionamento,
 * affiancamento, schermo intero), dock, lancio delle app, ricerca (⌘K), selettore delle finestre, blocco schermo.
 * Ogni finestra ha la sua rotta (WindowRouter) e resta montata anche ridotta nel dock: le sessioni degli apparati e
 * gli editor non si chiudono passando a un'altra app. L'indirizzo del browser segue la finestra attiva.
 */
/** Le app il cui accesso non passa dal controllo del blocco sul server: Posta e Assistenza parlano con MailCraft e RemoteCraft
 *  con un token proprio, Dispositivi tiene aperte le sessioni RDP/SSH/VNC. Con lo schermo bloccato la loro finestra si smonta,
 *  cosi' token e sessioni non restano usabili con gli strumenti del browser; allo sblocco la pagina si riapre. Tutte le altre
 *  restano aperte con il lavoro in corso: editor, Copertura, Preventivi, Antenne, Monitoraggio, Personale e Intranet passano
 *  dai proxy di Emily (_frame_auth), che con lo schermo bloccato rispondono 423 a ogni richiesta. */
const HOLDS_TOKEN = new Set(['mail','mailcraft'])

/** Icons of the three window buttons, drawn so that their ink is centred on the middle of the 12x12 box
 *  (a text character is centred by its font box, not by its ink). */
const WINDOW_ICON_PATHS = {
  close: CLOSE_PATH,
  minimize: 'M3.2 6H8.8',
  fullscreen: 'M3 9 9 3M4.6 3H9V7.4',
} as const
const WindowIcon = ({ name }: { name: keyof typeof WINDOW_ICON_PATHS }) =>
  <svg viewBox="0 0 12 12" aria-hidden="true" focusable="false"><path d={WINDOW_ICON_PATHS[name]} fill="none" stroke="currentColor" strokeWidth="1.25" strokeLinecap="round" strokeLinejoin="round" /></svg>

export default function Desktop() {
  const { me, logout, refresh } = useAuth()
  const {brand}=useBranding();const LOGO=brand.logo_url,OS_NAME=brand.name
  const storageKey = `familos:desktop:v1:${me!.user.id}`
  const [windows, setWindows] = useState(() => restoreWindows(storageKey).map((w, mountOrder) => ({ ...w, minimized: true, mountOrder })))
  const nextMountOrder = useRef(windows.length)
  // Keep the DOM in creation order: moving an iframe's ancestor reloads it and drops its sockets.
  // The windows array still tracks stacking order for the dock, tiling and focus restoration.
  const windowLayers = useMemo(() => windows.map((w, index) => ({ w, zIndex: index + 1 }))
    .sort((a, b) => a.w.mountOrder - b.w.mountOrder), [windows])
  const [active, setActive] = useState<string | null>(null)
  const [showHome, setShowHome] = useState(true)
  const [launcherOpen, setLauncherOpen] = useState(false)
  const [search, setSearch] = useState('')
  const [searchOpen, setSearchOpen] = useState(false)
  const [switcher, setSwitcher] = useState(false)
  const [files, setFiles] = useState<FileOut[]>([])
  const [chatsUnavailable, setChatsUnavailable] = useState(false)
  const [conversations, setConversations] = useState<Conversation[]>([])
  const [recentError, setRecentError] = useState('')
  const [online, setOnline] = useState(navigator.onLine)
  const [now, setNow] = useState(new Date())
  const [viewport, setViewport] = useState({ width: window.innerWidth, height: window.innerHeight })
  const state = useRef(windows)
  state.current = windows
  const board = useRef<HTMLDivElement>(null)
  const cancelWindowDrag=useRef<(()=>void)|null>(null)
  useEffect(()=>()=>cancelWindowDrag.current?.(),[])
  const searchRef = useRef<HTMLInputElement>(null)
  const booted = useRef(false)
  const osFullscreen = useRef(false)
  const [osFull, setOsFull] = useState(false)
  const [layoutMenu, setLayoutMenu] = useState(false)
  const [snap, setSnap] = useState<DesktopWindow['mode'] | null>(null)
  const [fullscreenError, setFullscreenError] = useState('')
  const maximizedFrom = useRef(new Map<string, DesktopWindow['mode']>())
  const fullscreen = useRef<{ id: string; previous: DesktopWindow['mode'] } | null>(null)
  const [fullId, setFullId] = useState<string | null>(null)
  const [home, setHome] = useState<HomeLayout>(() => homeLayoutOf(me))
  const [editingHome, setEditingHome] = useState(false)
  const homeSaved = useRef(JSON.stringify(homeLayoutOf(me)))
  const homeProfile=useRef(homeSaved.current)
  const homeCurrent=useRef(home);homeCurrent.current=home
  const homeQueue=useRef(Promise.resolve())
  const [homeError, setHomeError] = useState('')
  const [widgetPicker,setWidgetPicker]=useState<string|null>(null)
  const [nativeWidgets,setNativeWidgets]=useState<WidgetDefinition[]>([])
  const [widgetError,setWidgetError]=useState('')
  const [dockMenu,setDockMenu]=useState(false)
  const [dockBusy,setDockBusy]=useState(false)
  const [boardSize,setBoardSize]=useState({width:window.innerWidth-24,height:window.innerHeight-156})
  const [installed,setInstalled]=useState<AppEntry[]>([])
  useEffect(()=>{let alive=true;const load=()=>get<Array<{id:string;name:string;enabled:boolean;description:string;icon:string}>>('/installed-apps').then(items=>{if(alive)setInstalled(items.filter(a=>a.enabled).map(a=>({id:'installed-'+a.id,title:a.name,icon:'▦',iconUrl:'data:image/png;base64,'+a.icon,color:'lavender',path:'/installed/'+a.id,description:a.description}))) }).catch(()=>{});load();const timer=setInterval(load,30000);return()=>{alive=false;clearInterval(timer)}},[])
  const apps = [...desktopApps(me!),...installed]
  const isChild = me!.user.role === 'child'
  const phone = viewport.width <= 720
  const definitions=widgetCatalogue(apps,nativeWidgets)
  const widgets=visibleWidgets(home,definitions)
  const needsFiles=(showHome&&widgets.some(w=>w.app==='files'))||searchOpen
  const needsChats=(showHome&&widgets.some(w=>w.app==='history'))||searchOpen
  const dockPosition=appearanceOf(me).dock
  async function moveDock(dock:Appearance['dock']){
    setDockBusy(true)
    try{await put('/auth/prefs',{appearance:{...appearanceOf(me),dock}});await refresh();setDockMenu(false);setHomeError('')}catch{setHomeError('Non riesco a salvare la posizione del dock. Riprova.')}finally{setDockBusy(false)}
  }
  useEffect(()=>{
    const surface=board.current;if(!surface)return
    if(typeof ResizeObserver==='undefined')return
    const observer=new ResizeObserver(()=>setBoardSize({width:surface.clientWidth,height:surface.clientHeight}))
    observer.observe(surface);return()=>observer.disconnect()
  },[])
  useEffect(()=>{
    const pick=(e:Event)=>{setShowHome(true);setWidgetPicker((e as CustomEvent).detail?.appId || '')}
    window.addEventListener('familos:home-widgets',pick);return()=>window.removeEventListener('familos:home-widgets',pick)
  },[])


  async function toggleOSFullscreen() {
    if (document.fullscreenElement) { osFullscreen.current = false; setOsFull(false); await document.exitFullscreen().catch(() => {}); return }
    try { await document.documentElement.requestFullscreen(); osFullscreen.current = true; setOsFull(true) } catch { setFullscreenError('Il browser non consente lo schermo intero. Usa il comando schermo intero del browser.') }
  }
  function maximize(w: DesktopWindow) {
    if (fullscreen.current?.id === w.id) return
    const mode = w.mode === 'full' ? (maximizedFrom.current.get(w.id) || 'float') : 'full'
    if (w.mode !== 'full') maximizedFrom.current.set(w.id, w.mode)
    arrange(w.id, mode)
  }
  function tile(count: 2 | 4) {
    if (fullscreen.current) leaveFullscreen()
    const visible = state.current.filter(w => !w.minimized).slice(-count)
    setWindows(ws => ws.map(w => { const i = visible.findIndex(v => v.id === w.id); return i < 0 ? w : { ...w, mode: count === 2 ? (i === 0 ? 'left' : 'right') : zones[i] } }))
    if (visible.length) { setShowHome(false); setActive(visible[visible.length - 1].id) }
    setLayoutMenu(false)
  }
  function leaveFullscreen() {
    const saved = fullscreen.current
    fullscreen.current = null; setFullId(null)
    if (saved) setWindows(ws => ws.map(w => w.id === saved.id ? { ...w, mode: saved.previous } : w))
    if (document.fullscreenElement && !osFullscreen.current) document.exitFullscreen().catch(() => {})
  }
  function toggleFullscreen(w: DesktopWindow) {
    if (fullscreen.current?.id === w.id) { leaveFullscreen(); return }
    const previous = fullscreen.current
    if (previous) setWindows(ws => ws.map(x => x.id === previous.id ? { ...x, mode: previous.previous } : x))
    fullscreen.current = { id: w.id, previous: w.mode }; setFullId(w.id)
    setWindows(ws => ws.map(x => x.id === w.id ? { ...x, mode: 'full', minimized: false } : x)); setActive(w.id); setShowHome(false)
    // Request from the click gesture; CSS fills the viewport if the browser declines.
    document.documentElement.requestFullscreen?.().catch(() => {})
  }
  useEffect(() => {
    const changed = () => { if (!document.fullscreenElement) { osFullscreen.current = false; setOsFull(false); if (fullscreen.current) leaveFullscreen() } }
    const escaped = (e: KeyboardEvent) => { if (e.key === 'Escape' && !document.fullscreenElement && fullscreen.current) leaveFullscreen() }
    const locked = () => { osFullscreen.current = false; setOsFull(false); leaveFullscreen() }
    document.addEventListener('fullscreenchange', changed); window.addEventListener('keydown', escaped); window.addEventListener('familos:locked', locked)
    return () => { document.removeEventListener('fullscreenchange', changed); window.removeEventListener('keydown', escaped); window.removeEventListener('familos:locked', locked); if (document.fullscreenElement) document.exitFullscreen().catch(() => {}) }
  }, [])
  useEffect(() => { if (me?.session_locked) { osFullscreen.current = false; setOsFull(false); leaveFullscreen() } }, [me?.session_locked])

  const focus = useCallback((id: string) => {
    setWindows(ws => {
      const target = ws.find(w => w.id === id)
      if (!target) return ws
      return [...ws.filter(w => w.id !== id), { ...target, minimized: false }]
    })
    setActive(id); setShowHome(false); setSwitcher(false); setLauncherOpen(false)
  }, [])

  /** Opens a path in its app's window (one per app, one per document); `fresh` forces a new window. */
  const open = useCallback((path: string, fresh = false) => {
    if (!path.startsWith('/') || path.startsWith('//') || path.startsWith('/\\')) return   // niente //host o /\host: resta su FamilOS
    if (path === '/app') { setShowHome(true); return }
    // Already inside: an access link (login, enrollment, reset) means «go to the Home».
    if (isAccessPath(path)) { setShowHome(true); window.history.replaceState(null, '', '/app'); return }
    setSearchOpen(false); setLauncherOpen(false)
    const app = appForPath(path)
    const existing = state.current.find(w => app.id === 'editor' ? w.path === path || (appForPath(w.path).id !== 'editor' && windowAppId(w.path) === windowAppId(path)) : windowAppId(w.path) === app.id)
    if (existing && !fresh) {
      if (path !== app.path || app.id === 'editor') setWindows(ws => ws.map(w => w.id === existing.id ? { ...w, path } : w))
      if (fullscreen.current && fullscreen.current.id !== existing.id) toggleFullscreen(existing)
      focus(existing.id); return
    }
    const offset = (state.current.length % 5) * 28
    const id = uid()
    const mountOrder = nextMountOrder.current++
    const previousFullscreen = fullscreen.current
    if (previousFullscreen) { fullscreen.current = { id, previous: 'float' }; setFullId(id) }
    // the tools are web apps in an iframe: they start large
    const wide = ['studio', 'studio-guide', 'guide', 'editor', 'mail', 'remote', 'cover', 'devices', 'radio', 'flowcraft', 'netcraft', 'people', 'intranet', 'reseller', 'quotes', 'starlink', 'messages', 'calendario'].includes(app.id)
    setWindows(ws => [...ws.map(w => previousFullscreen?.id === w.id ? { ...w, mode: previousFullscreen.previous } : w), { id, path, mountOrder, x: 36 + offset, y: 26 + offset,
      width: Math.min(wide ? 1320 : 1000, (board.current?.clientWidth || window.innerWidth) - 48), height: Math.min(wide ? 860 : 700, (board.current?.clientHeight || window.innerHeight) - 48), minimized: false, mode: previousFullscreen ? 'full' : wide && window.innerWidth < 1500 ? 'full' : 'float' }])
    setActive(id); setShowHome(false); setSwitcher(false); setLauncherOpen(false)
  }, [focus])

  /** Opens a launcher entry: a new PDF needs a blank file from the server first. */
  const launch = useCallback(async (app: AppEntry, fresh = false) => {
    open(launchPath(app), fresh)
  }, [open])

  const navigateWindow = useCallback((id: string, path: string) => {
    const current = state.current.find(w => w.id === id)
    if (!current) return
    if (path === '/app') { setShowHome(true); return }
    if (windowAppId(path) !== windowAppId(current.path)) { open(path); return }
    setWindows(ws => ws.map(w => w.id === id ? { ...w, path } : w))
  }, [open])

  useEffect(() => {
    try { localStorage.setItem(storageKey, JSON.stringify(windows)) } catch { /* private browsing / quota */ }
  }, [windows, storageKey])
  // The Home layout follows the profile (another device may have changed it) and is saved shortly after every change.
  useEffect(() => {
    const fromProfile = JSON.stringify(homeLayoutOf(me))
    if(fromProfile!==homeProfile.current){
      homeProfile.current=fromProfile
      if(JSON.stringify(homeCurrent.current)===homeSaved.current){homeSaved.current=fromProfile;setHome(homeLayoutOf(me))}
    }
  }, [me?.prefs?.home])
  useEffect(() => {
    const value = JSON.stringify(home)
    if (value === homeSaved.current) return
    const timer = window.setTimeout(() => {
      homeQueue.current=homeQueue.current.then(async()=>{
        try{await put('/auth/prefs',{home});homeSaved.current=value;setHomeError('')}
        catch{setHomeError('Non riesco a salvare la Home. Controlla la connessione e modificala di nuovo per riprovare.')}
      })
    }, 500)
    return () => clearTimeout(timer)
  }, [home])
  useEffect(() => {
    const path = initialPath()
    if (!booted.current) {
      booted.current = true
      if (isAccessPath(path)) window.history.replaceState(null, '', '/app')
      else if (!['/app', '/'].includes(path.split(/[?#]/)[0]) || path.startsWith('/?')) open(path)
      wireNative(open)
    }
    const pop = () => open(initialPath())
    window.addEventListener('popstate', pop)
    return () => window.removeEventListener('popstate', pop)
  }, [open])
  useEffect(() => {
    const path = showHome ? '/app' : windows.find(w => w.id === active)?.path || '/app'
    if (initialPath() !== path) window.history.replaceState(null, '', path)
    document.title = showHome ? `${OS_NAME} · Home` : `${appTitle(appForPath(path), me)} · ${OS_NAME}`
  }, [windows, active, showHome, me])
  useEffect(() => {
    const resize = () => setViewport({ width: window.innerWidth, height: window.innerHeight })
    const connectivity = () => setOnline(navigator.onLine)
    const help = () => open('/guide')
    window.addEventListener('resize', resize); window.addEventListener('online', connectivity); window.addEventListener('offline', connectivity)
    window.addEventListener('familai:guide', help)
    const timer = window.setInterval(() => setNow(new Date()), 30000)
    return () => { clearInterval(timer); window.removeEventListener('resize', resize); window.removeEventListener('online', connectivity); window.removeEventListener('offline', connectivity); window.removeEventListener('familai:guide', help) }
  }, [])
  // The Home's files and chats: read again on unlock (while locked every request answers 423, so a page opened or
  // reloaded on the lock screen would keep the Home empty until a reload).
  const screenLocked = !!me?.session_locked
  useEffect(() => {
    if (screenLocked || (!needsFiles && !needsChats)) return
    let sequence = 0
    const load = () => {
      const request = ++sequence
      if (!isChild && needsFiles) get<FileOut[]>('/files').then(f => {
        if (request === sequence) { setFiles(f); setRecentError('') }
      }).catch(() => { if (request === sequence) setRecentError('Non riesco a caricare i file. Riprova aprendo Documenti.') })
      if (needsChats) get<Conversation[]>('/chat/conversations').then(rows => {
        if (request === sequence) { setConversations(rows); setChatsUnavailable(false) }
      }).catch(() => { if (request === sequence) setChatsUnavailable(true) })
    }
    load()
    const unsubscribe = onReadRecovery(load)
    window.addEventListener('familai:conversations', load)
    return () => { sequence++; unsubscribe(); window.removeEventListener('familai:conversations', load) }
  }, [isChild, screenLocked, needsFiles, needsChats])
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') { e.preventDefault(); setSearchOpen(s => !s) }
      if (e.key === 'Escape') { setLayoutMenu(false); setDockMenu(false); setSearchOpen(false); setSwitcher(false); setLauncherOpen(false) }
    }
    const leaving = (e: BeforeUnloadEvent) => {
      if (state.current.some(w => appForPath(w.path).id === 'editor')) { e.preventDefault(); e.returnValue = '' }
    }
    window.addEventListener('keydown', key); window.addEventListener('beforeunload', leaving)
    return () => { window.removeEventListener('keydown', key); window.removeEventListener('beforeunload', leaving) }
  }, [])
  useEffect(() => { if (searchOpen) searchRef.current?.focus() }, [searchOpen])

  function close(w: DesktopWindow) {
    const app = appForPath(w.path)
    if (app.id === 'editor' && !confirm('Chiudere il documento? Verifica di avere salvato le modifiche.')) return
    if (app.id === 'devices' && !confirm('Chiudere Dispositivi? Le sessioni RDP, SSH e VNC aperte si chiudono.')) return
    if (fullscreen.current?.id === w.id) leaveFullscreen()
    setWindows(ws => ws.filter(x => x.id !== w.id))
    activateRemaining(w.id)
  }
  function activateRemaining(id: string) {
    if (active !== id) return
    const next = [...state.current].reverse().find(w => w.id !== id && !w.minimized)
    setActive(next?.id ?? null)
    setShowHome(!next)
  }
  function minimize(w: DesktopWindow) {
    if (fullscreen.current?.id === w.id) leaveFullscreen()
    setWindows(ws => ws.map(x => x.id === w.id ? { ...x, minimized: true } : x))
    activateRemaining(w.id)
  }
  function arrange(id: string, mode: DesktopWindow['mode']) { if (fullscreen.current?.id === id) leaveFullscreen(); setWindows(ws => ws.map(w => w.id === id ? { ...w, mode } : w)) }
  // Each window's title-bar spot (WindowBarSlot): one stable ref per window, so React never re-attaches it in a loop.
  const [barSlots, setBarSlots] = useState<Record<string, HTMLElement | null>>({})
  const barSlotRefs = useRef(new Map<string, (el: HTMLElement | null) => void>())
  function barSlot(id: string) {
    let ref = barSlotRefs.current.get(id)
    if (!ref) {
      ref = (el: HTMLElement | null) => setBarSlots(slots => (slots[id] === el ? slots : { ...slots, [id]: el }))
      barSlotRefs.current.set(id, ref)
    }
    return ref
  }

  function drag(e: PointerEvent<HTMLElement>, w: DesktopWindow, resize = false) {
    if (e.button !== 0 || (!resize && (e.target as HTMLElement).closest('button,select,input'))) return
    if (phone || fullscreen.current?.id === w.id || (resize && w.mode !== 'float')) return
    cancelWindowDrag.current?.()
    const surface=board.current
    if(!surface)return
    e.preventDefault()
    const target=e.currentTarget,pointerId=e.pointerId
    target.setPointerCapture(pointerId)
    const grabbed={x:e.clientX,y:e.clientY},bar=target.getBoundingClientRect()
    let origin=w,startX=e.clientX,startY=e.clientY,started=false,detached=w.mode==='float'
    let pending: DesktopWindow['mode'] | null = null
    const move = (ev: globalThis.PointerEvent) => {
      if(ev.pointerId!==pointerId)return
      if(!ev.buttons){end();return}
      if(!started){
        if(Math.hypot(ev.clientX-grabbed.x,ev.clientY-grabbed.y)<6)return
        started=true;surface.classList.add('os-dragging')
      }
      ev.preventDefault()
      if(!detached){
        origin={...w,...restoreWindowOnDrag(w,grabbed,{x:ev.clientX,y:ev.clientY},bar,surface.getBoundingClientRect()),mode:'float'}
        startX=ev.clientX;startY=ev.clientY;detached=true
        maximizedFrom.current.delete(w.id)
      }
      const dx=ev.clientX-startX,dy=ev.clientY-startY
      if(!resize){const rect=surface.getBoundingClientRect();pending=snapZone(ev.clientX-rect.left,ev.clientY-rect.top,rect.width,rect.height);setSnap(pending)}
      setWindows(ws=>ws.map(x=>x.id!==w.id?x:resize
        ? {...x,width:Math.max(360,Math.min(origin.width+dx,surface.clientWidth-origin.x)),height:Math.max(260,Math.min(origin.height+dy,surface.clientHeight-origin.y))}
        : {...x,mode:'float',width:origin.width,height:origin.height,x:Math.max(0,Math.min(origin.x+dx,surface.clientWidth-Math.min(origin.width,surface.clientWidth))),y:Math.max(0,Math.min(origin.y+dy,surface.clientHeight-100))}))
    }
    const end=(ev?:globalThis.PointerEvent)=>{
      if(ev&&ev.pointerId!==pointerId)return
      target.removeEventListener('pointermove',move);target.removeEventListener('pointerup',end);target.removeEventListener('pointercancel',end);target.removeEventListener('lostpointercapture',cancel)
      window.removeEventListener('blur',cancel);window.removeEventListener('keydown',escape)
      cancelWindowDrag.current=null
      try{if(target.hasPointerCapture(pointerId))target.releasePointerCapture(pointerId)}catch{/* window removed */}
      if(started&&pending&&ev?.type==='pointerup')arrange(w.id,pending)
      setSnap(null);surface.classList.remove('os-dragging')
    }
    const cancel=()=>end(),escape=(ev:KeyboardEvent)=>{if(ev.key==='Escape')end()}
    cancelWindowDrag.current=cancel
    target.addEventListener('pointermove',move);target.addEventListener('pointerup',end);target.addEventListener('pointercancel',end);target.addEventListener('lostpointercapture',cancel)
    window.addEventListener('blur',cancel);window.addEventListener('keydown',escape)
  }

  function openFile(f: FileOut) {
    if (canEdit(f.filename, me!.features)) open(editorPath(f.id, f.filename))
    else window.open(`/files/${f.id}`, '_blank', 'noopener,noreferrer')
  }

  useLiveEvents(e => {
    if ((e.kind === 'files' || e.kind === 'sync') && !isChild && needsFiles && !screenLocked) get<FileOut[]>('/files').then(setFiles).catch(() => {})
    // a chat shared with this person (or no longer shared): every list of chats reads it again
    if (e.kind === 'files' && e.resource_type === 'conversation') window.dispatchEvent(new Event('familai:conversations'))
  })
  const q = search.trim().toLocaleLowerCase()
  const matches = apps.filter(a => a.id !== 'apps' && (appTitle(a, me) + ' ' + (a.description || '')).toLocaleLowerCase().includes(q))
  const firstName = me!.user.display_name.split(' ')[0]
  const today = now.toLocaleDateString('it-IT', { weekday: 'long', day: 'numeric', month: 'long' })
  const pinned = apps.filter(a => PINNED.includes(a.id))
  const homeApps = apps.filter(a => a.id !== 'apps')
  const homeIds = homeAppIds(home, homeApps)
  const dockLabel = (w: DesktopWindow) => { const app = appForPath(w.path); return app.id === 'editor' ? new URLSearchParams(w.path.split('?')[1]).get('name') || app.title : appTitle(app, me) }
  /** The window the dock button of an app stands for: the most recent one of that app. */
  const dockWindow = (appId: string) => [...windows].reverse().find(w => windowAppId(w.path) === appId)
  const isShown = (w: DesktopWindow) => !w.minimized && !showHome && (!phone || active === w.id)
  /** A click in the dock on an app that is in front reduces it; otherwise it brings it in front. */
  function toggleWindow(w: DesktopWindow) {
    if (isShown(w) && active === w.id) minimize(w)
    else focus(w.id)
  }
  return <div className={`familos ${fullId ? 'os-fullscreen' : ''}`}>
    {me?.features?.messaggi && !isChild && <DesktopCalls userId={me.user.id} open={open} />}
    <header className="os-topbar">
      <button className="os-wordmark" onClick={() => setShowHome(true)} aria-label={`Home ${OS_NAME}`}><img src={LOGO} alt="" /> {OS_NAME}</button>
      <div className="os-arrange-menu"><button aria-expanded={layoutMenu} onClick={() => setLayoutMenu(!layoutMenu)}>Disponi</button>{layoutMenu && <div role="group" aria-label="Disponi finestre"><button onClick={() => tile(2)}>◫ Due zone</button><button onClick={() => tile(4)}>⊞ Quattro zone</button><button onClick={() => { setWindows(ws => ws.map(w => ({ ...w, mode: 'float' }))); setLayoutMenu(false) }}>▢ Finestre libere</button></div>}</div>
      <span className="os-household">{me!.family_name || 'La tua organizzazione'}</span>
      <div className="os-status"><button className="os-screen-button" onClick={toggleOSFullscreen} aria-label={osFull ? 'Esci da schermo intero OS' : 'OS a schermo intero'} title={osFull ? 'Esci da schermo intero' : 'Schermo intero'}>⛶</button><span className={`os-online ${online ? '' : 'offline'}`} title={online ? 'Connesso' : 'Connessione assente'} />
        <time>{now.toLocaleTimeString('it-IT', { hour: '2-digit', minute: '2-digit' })}</time>
        <WindowRouter path="/app" navigate={open}>{!isChild && <Approvals />}{!isChild && <Notifications />}</WindowRouter>
        <button className="os-lock-button" onClick={() => lockSession().catch((e) => alert(`Blocco non riuscito: ${e.message}`))} aria-label="Blocca schermo" title="Blocca schermo">▣</button>
        {!isChild && <button className="os-avatar" onClick={() => open('/settings')} title={`Profilo di ${me!.user.display_name}`}>{me!.user.avatar || firstName[0]}</button>}
        <button className="os-logout" onClick={() => { if (!state.current.some(w => appForPath(w.path).id === 'editor') || confirm('Uscire? Salva prima i documenti aperti.')) logout() }} title="Esci">↪</button>
      </div>
    </header>
    {fullscreenError && <div role="alert" className="os-offline">{fullscreenError} <button className="ghost" onClick={() => setFullscreenError('')}>Chiudi</button></div>}
    {!online && <div className="os-offline" role="status">Sei offline: lettura e salvataggi richiedono la connessione.</div>}
    <div className="os-board" ref={board}>
      <main className="os-home" style={{ visibility: showHome || !phone ? undefined : 'hidden' }} aria-hidden={phone && !showHome}>
        <div className="os-home-heading"><div><p className="os-eyebrow">{(me!.family_name || 'IL TUO SPAZIO DI LAVORO').toUpperCase()}</p><h1>Ciao, {firstName}<span>.</span></h1><p className="os-date">{today}</p></div>
          <button className="os-search-button" onClick={() => setSearchOpen(true)}>⌕ <span>Cerca in {OS_NAME}</span><kbd>⌘ K</kbd></button></div>
        <HomeGrid me={me!} apps={homeApps} layout={home} onChange={setHome} launch={launch} editing={editingHome} setEditing={setEditingHome} phone={phone} widgets={widgets} onAddWidgets={()=>setWidgetPicker('')} renderWidget={widget=><HomeWidgetContent widget={widget} me={me!} files={files} conversations={conversations} chatsUnavailable={chatsUnavailable} recentError={recentError} open={open} openFile={openFile} active={showHome&&!screenLocked} />} />
        {homeError && <p className="os-empty" role="alert">{homeError}</p>}
      </main>
      {snap && <div className="os-snap-preview" style={zoneStyle(snap)} aria-hidden="true" />}
      {windowLayers.map(({ w, zIndex }) => {
        const app = appForPath(w.path)
        const hidden = w.minimized || showHome || phone && active !== w.id
        const full = w.mode === 'full' || phone
        const tiled = w.mode !== 'float'
        const availableHeight = Math.max(180, boardSize.height)
        const top = Math.max(0, Math.min(w.y, availableHeight - Math.min(260,availableHeight)))
        const style = full ? zoneStyle('full') : tiled ? zoneStyle(w.mode)
          : { left: Math.max(0, Math.min(w.x, boardSize.width - Math.min(w.width, boardSize.width) - 8)), top, width: Math.min(w.width, boardSize.width), height: Math.min(w.height, availableHeight - top - 8) }
        return <section key={w.id} className={`os-window ${active === w.id ? 'active' : ''} ${fullId === w.id ? 'os-window-fullscreen' : ''}`} style={{ ...style, zIndex, display: hidden ? 'none' : undefined }} aria-label={`${dockLabel(w)}, finestra`} onPointerDownCapture={() => { if (active !== w.id) focus(w.id) }}>
          <header className="os-window-bar" onPointerDown={e => drag(e, w)} onDoubleClick={e => { if (!(e.target as HTMLElement).closest('button,select,input')) maximize(w) }}>
            <div className="os-window-controls"><button title="Chiudi finestra" aria-label={`Chiudi ${dockLabel(w)}`} onClick={() => close(w)}><WindowIcon name="close" /></button><button title="Riduci nel dock" aria-label={`Riduci ${dockLabel(w)}`} onClick={() => minimize(w)}><WindowIcon name="minimize" /></button><button title={fullId === w.id ? 'Torna in finestra' : 'Schermo intero'} aria-label={fullId === w.id ? 'Torna in finestra' : 'Schermo intero'} onClick={() => toggleFullscreen(w)}><WindowIcon name="fullscreen" /></button></div>
            <span className="os-window-title"><AppIcon app={app} /> {dockLabel(w)}<span className="os-window-extra" ref={barSlot(w.id)} /></span>
            <div className="os-window-layout"><select aria-label="Posizione finestra" value={w.mode} onChange={e => arrange(w.id, e.target.value as DesktopWindow['mode'])}><option value="float">Libera</option><option value="full">Ingrandita</option><option value="left">Metà sinistra</option><option value="right">Metà destra</option><option value="top-left">Alto sinistra</option><option value="top-right">Alto destra</option><option value="bottom-left">Basso sinistra</option><option value="bottom-right">Basso destra</option></select><button title="Affianca a sinistra" aria-label="Affianca a sinistra" onClick={() => arrange(w.id, 'left')}>▏</button><button title="Affianca a destra" aria-label="Affianca a destra" onClick={() => arrange(w.id, 'right')}>▕</button><button title="Finestra libera" aria-label="Finestra libera" onClick={() => arrange(w.id, 'float')}>▢</button></div>
          </header>
          <div className="os-window-body"><WindowCommands.Provider value={{ close: () => close(w) }}><WindowBarSlot.Provider value={barSlots[w.id] ?? null}><WindowActivity.Provider value={!hidden && active === w.id}>{me?.session_locked && app && HOLDS_TOKEN.has(app.id) ? <div className="editor-frame center muted">Si riapre allo sblocco.</div> : <WindowRouter path={w.path} navigate={path => navigateWindow(w.id, path)}><AppWindowBoundary route={w.path}><WorkspaceRoutes /></AppWindowBoundary></WindowRouter>}</WindowActivity.Provider></WindowBarSlot.Provider></WindowCommands.Provider></div>
          {!full && !tiled && <button className="os-resize" aria-label={`Ridimensiona ${dockLabel(w)}`} title="Trascina per ridimensionare" onPointerDown={e => drag(e, w, true)} onKeyDown={e => { const delta = e.shiftKey ? 80 : 20; if (['ArrowRight', 'ArrowLeft', 'ArrowUp', 'ArrowDown'].includes(e.key)) { e.preventDefault(); setWindows(ws => ws.map(x => x.id !== w.id ? x : { ...x, width: Math.max(360, x.width + (e.key === 'ArrowRight' ? delta : e.key === 'ArrowLeft' ? -delta : 0)), height: Math.max(260, x.height + (e.key === 'ArrowDown' ? delta : e.key === 'ArrowUp' ? -delta : 0)) })) } }}>◢</button>}
        </section>
      })}
    </div>
    <nav className="os-dock" aria-label="Dock delle applicazioni" onContextMenu={e=>{e.preventDefault();setDockMenu(true)}}><button className={showHome ? 'selected' : ''} onClick={() => setShowHome(true)} title="Home"><span className="os-dock-home">◈</span><small>Home</small></button><button className={launcherOpen ? 'selected' : ''} aria-label="Applicazioni" aria-expanded={launcherOpen} aria-haspopup="dialog" onClick={() => { setLauncherOpen(value => !value); setSearchOpen(false); setSwitcher(false) }}><span className="os-dock-apps" aria-hidden="true">▦</span><small>App</small></button><span className="os-dock-divider" />
      {pinned.map(app => { const w = dockWindow(app.id); return <button key={app.id} className={w && isShown(w) ? 'shown' : ''} onClick={e => e.shiftKey || !w ? launch(app, e.shiftKey) : toggleWindow(w)} title={`${appTitle(app, me)} · ${w && isShown(w) ? 'clic per ridurre' : 'Maiusc+clic per una nuova finestra'}`}><AppIcon app={app} /><small>{appTitle(app, me)}</small><i className={w ? 'running' : ''} /></button> })}
      {Array.from(new Map(windows.filter(w => !PINNED.includes(windowAppId(w.path))).map(w => [windowAppId(w.path), w])).values()).map(w => <button key={windowAppId(w.path)} className={isShown(w) ? 'shown' : ''} onClick={() => toggleWindow(w)} title={`${dockLabel(w)} · ${isShown(w) ? 'clic per ridurre' : 'clic per riaprire'}`}><AppIcon app={appForPath(w.path)} /><small>{appTitle(appForPath(w.path), me)}</small><i className="running" /></button>)}
      <span className="os-dock-divider" /><button onClick={() => setSwitcher(s => !s)} title="Finestre aperte"><span className="os-dock-switch">▣</span><small>Finestre</small><i className={windows.length ? 'running' : ''} /></button>
      <button aria-label="Posizione dock" title="Posizione dock" aria-expanded={dockMenu} onClick={()=>setDockMenu(!dockMenu)}><span className="os-dock-position">⋮</span><small>Posizione</small></button>
    </nav>
    {dockMenu && <div className="os-dock-menu" role="group" aria-label="Scegli posizione dock"><strong>Posizione del dock</strong>{([['bottom','In basso'],['left','A sinistra'],['right','A destra']] as const).map(([value,label])=><button key={value} disabled={dockBusy} aria-pressed={dockPosition===value} onClick={()=>moveDock(value)}>{label} {dockPosition===value?'✓':''}</button>)}<button onClick={()=>setDockMenu(false)}>Chiudi</button></div>}
    {widgetPicker!==null && <><HomeWidgetPicker definitions={definitions} selected={selectedWidgets(home,definitions)} filter={widgetPicker || undefined} onAdd={(d,size)=>setHome(h=>addHomeWidget(h,selectedWidgets(h,definitions),d.app,d.kind,size))} onClose={()=>setWidgetPicker(null)} />{widgetError&&<div className="os-widget-picker-error" role="alert">{widgetError}</div>}</>}
    <AppLauncher open={launcherOpen} apps={apps.map(a => ({ ...a, title: appTitle(a, me) }))} homeIds={homeIds} homeable={new Set(homeApps.map(a => a.id))} onToggleHome={id => setHome(h => toggleHome(h, homeApps, id, homeIds.has(id)))} onClose={() => setLauncherOpen(false)} onOpen={(path, fresh) => { setLauncherOpen(false); const app = apps.find(a => a.path === path); if (app) launch(app, fresh); else open(path, fresh) }} />
    {switcher && <div className="os-switcher" role="dialog" aria-label="Finestre aperte"><div className="os-widget-heading"><h2>Finestre aperte</h2><button onClick={() => setSwitcher(false)} aria-label="Chiudi selettore"><CloseIcon size={8} /></button></div>{!windows.length && <p>Nessuna finestra aperta.</p>}{windows.map(w => <div className="os-switch-row" key={w.id}><button onClick={() => focus(w.id)}><AppIcon app={appForPath(w.path)} /><span>{dockLabel(w)}<small>{w.minimized ? 'Nel dock' : 'Aperta'}</small></span></button><button onClick={() => close(w)} aria-label={`Chiudi ${dockLabel(w)}`}><CloseIcon size={13} /></button></div>)}</div>}
    {searchOpen && <div className="os-overlay" onClick={() => setSearchOpen(false)}><section className="os-spotlight" role="dialog" aria-modal="true" aria-label={`Cerca in ${OS_NAME}`} onClick={e => e.stopPropagation()}><div className="os-search-field"><span>⌕</span><input ref={searchRef} placeholder="Cerca app, file e conversazioni…" value={search} onChange={e => setSearch(e.target.value)} onKeyDown={e => { if (e.key === 'Enter' && matches[0]) launch(matches[0], e.shiftKey) }} /><button onClick={() => setSearchOpen(false)}>Esc</button></div><div className="os-search-results"><h3>App</h3>{matches.map(app => <button key={app.id} onClick={e => launch(app, e.shiftKey)}><AppIcon app={app} />{appTitle(app, me)}<span>↵</span></button>)}{q && <><h3>File</h3>{files.filter(f => f.filename.toLocaleLowerCase().includes(q)).slice(0, 8).map(f => <button key={f.id} onClick={() => openFile(f)}>▤ {f.filename}</button>)}<h3>Conversazioni</h3>{conversations.filter(c => c.title.toLocaleLowerCase().includes(q)).slice(0, 5).map(c => <button key={c.id} onClick={() => open(`/c/${c.id}`)}>✳ {c.title}</button>)}</>}</div></section></div>}
  </div>
}
