import type { HomePositions } from './homeGeometry'
import type { Me } from './api'
import type { AppEntry } from './desktop'

/**
 * La disposizione della Home: icone, cartelle e widget nelle celle scelte dalla persona, come sulla schermata Home di un
 * telefono. Salvata nel profilo (prefs.home), quindi uguale su ogni dispositivo. Le app non nominate compaiono in coda
 * finché non vengono tolte (`hidden`): un'app nuova abilitata dall'amministratore si vede subito; chi la toglie dalla
 * Home la ritrova nell'area App.
 */
export type HomeFolder = { folder: string; name: string; apps: string[] }
export type HomeItem = { id: string } | HomeFolder
export type WidgetSize = 'small' | 'medium' | 'large'
export type HomeWidget = { id: string; app: string; kind: string; size: WidgetSize }
export type HomeLayout = { items: HomeItem[]; hidden: string[]; widgets?: HomeWidget[]; positions?: HomePositions }
export type HomeTile = { kind: 'app'; key: string; app: AppEntry } | { kind: 'folder'; key: string; id: string; name: string; apps: AppEntry[] }

export const isFolder = (item: HomeItem): item is HomeFolder => 'folder' in item
const LEGACY_DOCK_ONLY=['chat','files','messages','projects','history']
export const EMPTY_HOME: HomeLayout = { items: [], hidden: [...LEGACY_DOCK_ONLY] }
export const FOLDER_NAME = 'Cartella'
const ID = /^[a-z0-9_-]{1,40}$/
const MAX_ITEMS = 80

const cleanName = (name: unknown) => String(name ?? '').replace(/[\u0000-\u001f\u007f]/g, '').trim().slice(0, 30) || FOLDER_NAME

/** La disposizione salvata nel profilo, ripulita: tutto ciò che non torna viene ignorato. */
export function homeLayoutOf(me: Me | null | undefined): HomeLayout {
  const raw: any = me?.prefs?.home
  if (!raw || typeof raw !== 'object') return EMPTY_HOME
  const items: HomeItem[] = []
  const seen = new Set<string>()
  for (const item of Array.isArray(raw.items) ? raw.items.slice(0, MAX_ITEMS) : []) {
    if (!item || typeof item !== 'object') continue
    if (typeof item.folder === 'string' && ID.test(item.folder) && !seen.has('folder:' + item.folder)) {
      const apps = (Array.isArray(item.apps) ? item.apps : []).filter((a: unknown): a is string => typeof a === 'string' && ID.test(a) && !seen.has(a))
      apps.forEach((a: string) => seen.add(a)); seen.add('folder:' + item.folder)
      items.push({ folder: item.folder, name: cleanName(item.name), apps })
    } else if (typeof item.id === 'string' && ID.test(item.id) && !seen.has(item.id)) {
      seen.add(item.id); items.push({ id: item.id })
    }
  }
  const hidden = (Array.isArray(raw.hidden) ? raw.hidden : []).filter((a: unknown): a is string => typeof a === 'string' && ID.test(a) && !seen.has(a)).slice(0, MAX_ITEMS)
  // Before spatial layouts these apps existed only in the dock/launcher. Keep that default; + Home can add them.
  if(!Array.isArray(raw.widgets)) for(const id of LEGACY_DOCK_ONLY)if(!seen.has(id)&&!hidden.includes(id)&&hidden.length<MAX_ITEMS)hidden.push(id)
  const widgets = Array.isArray(raw.widgets) ? raw.widgets.slice(0,24).filter((w: any) => w && typeof w.id==='string' && typeof w.app==='string' && typeof w.kind==='string' && ID.test(w.id) && ID.test(w.app) && ID.test(w.kind) && ['small','medium','large'].includes(w.size)).map((w: HomeWidget) => ({id:w.id,app:w.app,kind:w.kind,size:w.size})) : undefined
  const positions: HomePositions = {}
  for (const screen of ['small','medium','large'] as const) {
    const cells: Record<string,{x:number;y:number}> = {}
    if (raw.positions?.[screen] && typeof raw.positions[screen] === 'object') for (const [key,point] of Object.entries(raw.positions[screen]).slice(0,120)) {
      const cell=point as any
      if (/^(app|folder|widget):[a-z0-9_-]{1,40}$/.test(key) && Number.isInteger(cell?.x) && Number.isInteger(cell?.y) && cell.x>=0 && cell.x<12 && cell.y>=0 && cell.y<80) cells[key]={x:cell.x,y:cell.y}
    }
    if (Object.keys(cells).length) positions[screen]=cells
  }
  return { items, hidden, ...(widgets !== undefined ? {widgets} : {}), ...(Object.keys(positions).length ? {positions} : {}) }
}

/** Le tessere della Home per queste app: quelle nominate nell'ordine salvato, poi le altre; le cartelle vuote spariscono. */
export function homeTiles(layout: HomeLayout, apps: AppEntry[]): HomeTile[] {
  const byId = new Map(apps.map(a => [a.id, a]))
  const placed = new Set<string>()
  const tiles: HomeTile[] = []
  for (const item of layout.items) {
    if (isFolder(item)) {
      const members = item.apps.map(id => byId.get(id)).filter((a): a is AppEntry => !!a)
      members.forEach(a => placed.add(a.id))
      if (members.length) tiles.push({ kind: 'folder', key: 'folder:' + item.folder, id: item.folder, name: item.name, apps: members })
    } else {
      const app = byId.get(item.id)
      if (app) { placed.add(app.id); tiles.push({ kind: 'app', key: 'app:' + app.id, app }) }
    }
  }
  for (const app of apps) if (!placed.has(app.id) && !layout.hidden.includes(app.id)) tiles.push({ kind: 'app', key: 'app:' + app.id, app })
  return tiles
}

/** Le app di queste tessere che stanno nella Home (sciolte o in una cartella). */
export const homeAppIds = (layout: HomeLayout, apps: AppEntry[]) => new Set(homeTiles(layout, apps).flatMap(t => t.kind === 'app' ? [t.app.id] : t.apps.map(a => a.id)))

/** Rende esplicito l'ordine attuale (le app in coda diventano voci), così le modifiche successive sono stabili. */
export function materialize(layout: HomeLayout, apps: AppEntry[]): HomeLayout {
  const items = homeTiles(layout, apps).map<HomeItem>(t => t.kind === 'app' ? { id: t.app.id } : { folder: t.id, name: t.name, apps: t.apps.map(a => a.id) })
  const present = new Set(items.flatMap(i => isFolder(i) ? i.apps : [i.id]))
  return { ...layout, items, hidden: layout.hidden.filter(id => !present.has(id)) }
}

const keyOf = (item: HomeItem) => isFolder(item) ? 'folder:' + item.folder : 'app:' + item.id
const without = (items: HomeItem[], appId: string): HomeItem[] => items.filter(i => !(!isFolder(i) && i.id === appId)).map(i => isFolder(i) ? { ...i, apps: i.apps.filter(a => a !== appId) } : i)
const newFolderId = (items: HomeItem[]) => { let n = 1; const used = new Set(items.filter(isFolder).map(f => f.folder)); while (used.has('f' + n)) n++; return 'f' + n }

/** Sposta una tessera prima di un'altra (`beforeKey`) o in coda (null). */
export function moveTile(layout: HomeLayout, key: string, beforeKey: string | null): HomeLayout {
  const moving = layout.items.find(i => keyOf(i) === key)
  if (!moving || key === beforeKey) return layout
  const rest = layout.items.filter(i => keyOf(i) !== key)
  const at = beforeKey ? rest.findIndex(i => keyOf(i) === beforeKey) : -1
  const items = at < 0 ? [...rest, moving] : [...rest.slice(0, at), moving, ...rest.slice(at)]
  return { ...layout, items }
}

/** Un'app lasciata sopra un'altra: una cartella nuova con tutte e due; sopra una cartella: entra nella cartella. */
export function dropOnto(layout: HomeLayout, appId: string, targetKey: string): HomeLayout {
  const source = layout.items.find(i => !isFolder(i) && i.id === appId)
  const target = layout.items.find(i => keyOf(i) === targetKey)
  if (!source || !target || keyOf(source) === targetKey) return layout
  const items = without(layout.items, appId)
  if (isFolder(target)) return { ...layout, items: items.map(i => i === target || (isFolder(i) && i.folder === target.folder) ? { ...target, apps: [...target.apps, appId] } : i) }
  const folder: HomeFolder = { folder: newFolderId(items), name: FOLDER_NAME, apps: [target.id, appId] }
  return { ...layout, items: items.map(i => !isFolder(i) && i.id === target.id ? folder : i) }
}

export function renameFolder(layout: HomeLayout, folderId: string, name: string): HomeLayout {
  return { ...layout, items: layout.items.map(i => isFolder(i) && i.folder === folderId ? { ...i, name: cleanName(name) } : i) }
}

/** Le app della cartella tornano sciolte al suo posto. */
export function dissolveFolder(layout: HomeLayout, folderId: string): HomeLayout {
  return { ...layout, items: layout.items.flatMap(i => isFolder(i) && i.folder === folderId ? i.apps.map(id => ({ id })) : [i]) }
}

/** Un'app esce dalla cartella e si mette subito dopo di essa. */
export function moveOutOfFolder(layout: HomeLayout, folderId: string, appId: string): HomeLayout {
  const items = layout.items.flatMap<HomeItem>(i => isFolder(i) && i.folder === folderId ? [{ ...i, apps: i.apps.filter(a => a !== appId) }, { id: appId }] : [i])
  return { ...layout, items: items.filter(i => !isFolder(i) || i.apps.length) }
}

/** Via dalla Home (resta nell'area App). */
export function removeFromHome(layout: HomeLayout, appId: string): HomeLayout {
  return { ...layout, items: without(layout.items, appId).filter(i => !isFolder(i) || i.apps.length), hidden: Array.from(new Set([...layout.hidden, appId])) }
}

/** Di nuovo nella Home, in coda. */
export function addToHome(layout: HomeLayout, appId: string): HomeLayout {
  const present = layout.items.some(i => isFolder(i) ? i.apps.includes(appId) : i.id === appId)
  return { ...layout, items: present ? layout.items : [...layout.items, { id: appId }], hidden: layout.hidden.filter(id => id !== appId) }
}


export function addHomeWidget(layout: HomeLayout, current: HomeWidget[], app: string, kind: string, size: WidgetSize): HomeLayout {
  if (current.some(w => w.app===app && w.kind===kind) || current.length>=24) return {...layout,widgets:current}
  let n=1; while (current.some(w => w.id==='w'+n)) n++
  return {...layout,widgets:[...current,{id:'w'+n,app,kind,size}]}
}
