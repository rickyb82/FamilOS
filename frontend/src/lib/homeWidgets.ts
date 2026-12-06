import type { Me } from './api'
import type { AppEntry } from './desktop'
import type { HomeLayout, HomeWidget, WidgetSize } from './home'

export type WidgetDefinition = { app: string; kind: string; title: string; description: string; default_size: WidgetSize; native_app_id?: string; build_id?: string; app_name?: string }
export type HomeWidgetView = HomeWidget & { definition: WidgetDefinition }
export const BUILTIN_WIDGETS: WidgetDefinition[] = [
  {app:'chat',kind:'ask',title:'Chiedi a Emily',description:'Un accesso rapido alla tua assistente.',default_size:'large'},
  {app:'files',kind:'recent',title:'I tuoi file',description:'Gli ultimi documenti disponibili nel tuo archivio.',default_size:'large'},
  {app:'history',kind:'recent',title:'Riprendi da qui',description:'Le tue conversazioni recenti con Emily.',default_size:'medium'},
  {app:'guide',kind:'progress',title:'Impara FamilOS',description:'Il tuo avanzamento nella guida.',default_size:'small'},
]
export function widgetCatalogue(apps: AppEntry[], native: WidgetDefinition[]): WidgetDefinition[] {
  const allowed=new Set(apps.map(a=>a.id))
  return [...BUILTIN_WIDGETS,...native].filter(d=>allowed.has(d.app))
}
export function selectedWidgets(layout: HomeLayout, definitions: WidgetDefinition[]): HomeWidget[] {
  return layout.widgets ?? BUILTIN_WIDGETS.filter(d=>d.app!=='semaforo' && definitions.some(a=>a.app===d.app&&a.kind===d.kind)).map((d,i)=>({id:'default'+i,app:d.app,kind:d.kind,size:d.default_size}))
}
export function visibleWidgets(layout: HomeLayout, definitions: WidgetDefinition[]): HomeWidgetView[] {
  return selectedWidgets(layout,definitions).flatMap(w=>{const definition=definitions.find(d=>d.app===w.app&&d.kind===w.kind);return definition?[{...w,definition}]:[]})
}
export function widgetSpan(widget: HomeWidget): {w:number;h:number} {
  if(widget.app==='guide'&&widget.size==='small')return {w:4,h:1}
  return widget.size==='small'?{w:2,h:2}:widget.size==='large'?{w:4,h:3}:{w:4,h:2}
}
