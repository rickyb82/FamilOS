/** Grid geometry shared by Home icons, folders and widgets. Coordinates are cells, never viewport pixels. */
export type HomeScreen = 'small' | 'medium' | 'large'
export type Cell = { x: number; y: number }
export type GridEntry = { key: string; w: number; h: number }
export type GridRect = Cell & { w: number; h: number }
export type HomePositions = Partial<Record<HomeScreen, Record<string, Cell>>>
export const HOME_ROWS = 80
export const GRID_GAP = 14
export const GRID_ROW = 92
export const screenForWidth = (width: number): HomeScreen => width >= 1050 ? 'large' : width >= 680 ? 'medium' : 'small'
export const columnsFor = (screen: HomeScreen) => screen === 'large' ? 12 : screen === 'medium' ? 8 : 4
export const overlaps = (a: GridRect, b: GridRect) => a.x < b.x + b.w && a.x + a.w > b.x && a.y < b.y + b.h && a.y + a.h > b.y

/** Preserve saved cells; place new entries in free cells. A moved/resized tile gets priority over collisions. */
export function arrangeHome(entries: GridEntry[], columns: number, saved: Record<string, Cell> = {}, priority?: string): Record<string, GridRect> {
  const result: Record<string, GridRect> = {}
  const ordered = [...entries].sort((a,b) => a.key === priority ? -1 : b.key === priority ? 1 : Number(!!saved[b.key]) - Number(!!saved[a.key]))
  for (const entry of ordered) {
    const w = Math.min(columns, Math.max(1, entry.w)), h = Math.min(4, Math.max(1, entry.h))
    const desired = saved[entry.key]
    const start = desired ? { x: Math.min(columns-w,Math.max(0,desired.x)), y: Math.min(HOME_ROWS-h,Math.max(0,desired.y)) } : null
    const free = (x: number,y: number) => !Object.values(result).some(r => overlaps({x,y,w,h},r))
    if (start && free(start.x,start.y)) { result[entry.key] = {...start,w,h}; continue }
    let best: GridRect | null = null, distance = Infinity
    for (let y=0;y<=HOME_ROWS-h;y++) for (let x=0;x<=columns-w;x++) {
      const d = start ? Math.abs(x-start.x)+Math.abs(y-start.y) : y*columns+x
      if (d >= distance || !free(x,y)) continue
      distance = d; best = {x,y,w,h}
    }
    if (best) result[entry.key]=best
  }
  return result
}

export function cellsOf(rects: Record<string,GridRect>): Record<string,Cell> {
  return Object.fromEntries(Object.entries(rects).map(([key,{x,y}]) => [key,{x,y}]))
}
export function cellFromPointer(x: number,y: number,rect: {left:number;top:number;width:number},columns:number): Cell {
  const step=(rect.width+GRID_GAP)/columns
  return {x:Math.min(columns-1,Math.max(0,Math.floor((x-rect.left)/step))),y:Math.min(HOME_ROWS-1,Math.max(0,Math.floor((y-rect.top)/(GRID_ROW+GRID_GAP))))}
}
