// @vitest-environment jsdom
import React, { StrictMode } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { useLocation, useNavigate } from 'react-router-dom'
import Desktop from '../src/components/Desktop'
import { restoreWindows } from '../src/lib/desktop'

vi.mock('../src/lib/auth', () => ({ useAuth: () => ({ me: {
  user: { id: 'family-user', display_name: 'Anna', role: 'adult', avatar: 'A' },
  family_name: 'Famiglia', features: { apps: ['gridcraft', 'wordcraft'] },
}, logout: vi.fn() }) }))
vi.mock('../src/lib/api', () => ({ get: vi.fn(async () => []) }))
vi.mock('../src/lib/events', () => ({ useLiveEvents: vi.fn(), onReadRecovery:()=>()=>{} }))
vi.mock('../src/lib/native', () => ({ wireNative: vi.fn() }))
vi.mock('../src/components/Notifications', () => ({ default: () => null }))
vi.mock('../src/components/Approvals', () => ({ default: () => null }))
vi.mock('../src/pages/Guide', () => ({ default: () => null }))
vi.mock('../src/WorkspaceRoutes', () => ({ WorkspaceRoutes: () => {
  const location = useLocation()
  const navigate = useNavigate()
  return <div><p>{location.pathname}</p><input aria-label="Bozza della finestra" />
    <button onClick={() => navigate('/editor?file=new-grid&name=foglio.xlsx&app=gridcraft&new=1')}>Nuovo foglio di prova</button>
    <button onClick={() => navigate('/editor?file=saved-id&name=prova.docx')}>Apri documento di prova</button></div>
} }))

const dock = () => within(screen.getByRole('navigation', { name: 'Dock delle applicazioni' }))
const app = (name: string) => dock().getByRole('button', { name, exact: true })
const region = (name: string) => screen.queryByRole('region',{name:`${name}, finestra`}) || screen.getByRole('region', { name: `${name==='WordCraft'?'prova.docx':name==='GridCraft'?'foglio.xlsx':name}, finestra` })

beforeEach(() => {
  localStorage.clear()
  window.history.replaceState(null, '', '/app')
  Object.defineProperty(window, 'innerWidth', { value: 1280, writable: true, configurable: true })
})
afterEach(cleanup)

describe('window lifecycle', () => {
  it.each(['Chiudi', 'Riduci'])('%s affects only the selected window and focuses the remaining one', async action => {
    render(<Desktop />)
    await act(async () => {})
    fireEvent.click(app('Emily'))
    const draft = within(region('Emily')).getByLabelText('Bozza della finestra') as HTMLInputElement
    fireEvent.change(draft, { target: { value: 'Non perdere la bozza' } })
    fireEvent.click(app('File'))
    fireEvent.click(within(region('File')).getByRole('button', { name: `${action} File` }))
    expect(region('Emily').classList.contains('active')).toBe(true)
    expect(draft.value).toBe('Non perdere la bozza')
    expect(screen.queryByRole('region', { name: 'File, finestra' })).toBeNull()
    fireEvent.click(within(region('Emily')).getByRole('button', { name: 'Chiudi Emily' }))
    expect(screen.queryAllByRole('region', { name: /finestra$/ })).toHaveLength(0)
  })

  it('lands on the desktop after the child PIN login instead of opening a kids window', async () => {
    window.history.replaceState(null, '', '/kids')
    render(<Desktop />)
    await act(async () => {})
    expect(window.location.pathname).toBe('/app')
    expect(screen.queryAllByRole('region', { name: /finestra$/ })).toHaveLength(0)
  })
  it('preserves a draft through app switches, Home and minimization', async () => {
    render(<Desktop />)
    await act(async () => {})
    fireEvent.click(app('Emily'))
    const input = within(region('Emily')).getByLabelText('Bozza della finestra') as HTMLInputElement
    fireEvent.change(input, { target: { value: 'Una bozza da conservare' } })
    fireEvent.click(app('File'))
    fireEvent.click(screen.getByRole('button', { name: 'Home FamilOS' }))
    fireEvent.click(app('Emily'))
    expect(within(region('Emily')).getByLabelText('Bozza della finestra')).toBe(input)
    expect(input.value).toBe('Una bozza da conservare')
    fireEvent.click(within(region('Emily')).getByRole('button', { name: 'Riduci Emily' }))
    fireEvent.click(app('Emily'))
    expect(input.value).toBe('Una bozza da conservare')
  })

  it('opens an editor without replacing File or its current state', async () => {
    render(<Desktop />)
    await act(async () => {})
    fireEvent.click(app('File'))
    const input = within(region('File')).getByLabelText('Bozza della finestra') as HTMLInputElement
    fireEvent.change(input, { target: { value: 'cartella corrente' } })
    fireEvent.click(within(region('File')).getByText('Apri documento di prova'))
    expect(region('WordCraft')).toBeTruthy()
    expect(within(region('File')).getByLabelText('Bozza della finestra')).toBe(input)
    expect(input.value).toBe('cartella corrente')
  })

  it('shows one app on a phone while keeping other app drafts mounted', async () => {
    render(<Desktop />)
    await act(async () => {})
    fireEvent.click(app('File'))
    const input = within(region('File')).getByLabelText('Bozza della finestra')
    fireEvent.click(app('Emily'))
    act(() => { window.innerWidth = 390; window.dispatchEvent(new Event('resize')) })
    expect(input.closest('section')!.style.display).toBe('none')
    fireEvent.click(app('File'))
    expect(input.closest('section')!.style.display).not.toBe('none')
    expect(within(region('File')).getByLabelText('Bozza della finestra')).toBe(input)
  })

  it('opens a new GridCraft document in the same app window with one dock icon', async () => {
    render(<Desktop />)
    await act(async () => {})
    fireEvent.click(app('Applicazioni'))
    fireEvent.click(within(screen.getByRole('dialog', { name: 'Applicazioni' })).getByRole('button', { name: 'GridCraft', exact: true }))
    const initial = region('GridCraft')
    fireEvent.click(within(initial).getByText('Nuovo foglio di prova'))
    expect(screen.getAllByRole('region', { name: 'foglio.xlsx, finestra' })).toHaveLength(1)
    expect(region('GridCraft')).toBe(initial)
    expect(within(initial).getByText('/editor')).toBeTruthy()
    expect(dock().getAllByRole('button', { name: 'GridCraft', exact: true })).toHaveLength(1)
  })

  it('keeps apps off the desktop, opens the launcher, and closes it from outside or Escape', async () => {
    render(<Desktop />)
    await act(async () => {})
    expect(screen.queryByText('Le tue app')).toBeNull()
    fireEvent.click(app('Applicazioni'))
    const launcher = screen.getByRole('dialog', { name: 'Applicazioni' })
    expect(within(launcher).getByRole('button', { name: 'GridCraft' })).toBeTruthy()
    expect(within(launcher).queryByRole('button', { name: 'Installazione' })).toBeNull()
    fireEvent.click(screen.getByTestId('launchpad-backdrop'))
    expect(screen.queryByRole('dialog', { name: 'Applicazioni' })).toBeNull()
    fireEvent.click(app('Applicazioni'))
    fireEvent.keyDown(document, { key: 'Escape' })
    expect(screen.queryByRole('dialog', { name: 'Applicazioni' })).toBeNull()
  })

  it('does not open duplicate deep links during React StrictMode startup', async () => {
    window.history.replaceState(null, '', '/documents')
    render(<StrictMode><Desktop /></StrictMode>)
    await act(async () => {})
    expect(screen.getAllByRole('region', { name: 'File, finestra' })).toHaveLength(1)
  })
})

it('rejects corrupt layouts and does not restore an unsaved editor', () => {
  const base = { id: '1', path: '/documents', x: 20, y: 20, width: 600, height: 400, mode: 'float', minimized: false }
  localStorage.setItem('layout', JSON.stringify([base, { ...base, id: '2', path: '//other-host' },
    { ...base, id: '3', width: 'broken' }, { ...base, id: '4', path: '/editor?new=1&file=unsaved' }]))
  expect(restoreWindows('layout')).toEqual([base])
  localStorage.setItem('layout', '{broken')
  expect(restoreWindows('layout')).toEqual([])
})

it('uses native fullscreen until the user restores the previous window', async()=>{
  const request=vi.fn().mockResolvedValue(undefined)
  Object.defineProperty(document.documentElement,'requestFullscreen',{configurable:true,value:request})
  Object.defineProperty(document,'exitFullscreen',{configurable:true,value:vi.fn().mockResolvedValue(undefined)})
  render(<Desktop/>);await act(async()=>{})
  fireEvent.click(app('File'))
  const file=region('File');const before={left:file.style.left,top:file.style.top,width:file.style.width,height:file.style.height}
  fireEvent.click(within(file).getByRole('button',{name:'Schermo intero'}))
  expect(request).toHaveBeenCalledOnce()
  expect(file.className).toContain('os-window-fullscreen')
  fireEvent(window,new Event('resize'))
  expect(file.className).toContain('os-window-fullscreen')
  fireEvent.click(within(file).getByRole('button',{name:'Torna in finestra'}))
  expect(file.className).not.toContain('os-window-fullscreen')
  expect({left:file.style.left,top:file.style.top,width:file.style.width,height:file.style.height}).toEqual(before)
})

it('leaves fullscreen when the session is locked',async()=>{
  render(<Desktop/>);await act(async()=>{});fireEvent.click(app('File'))
  const file=region('File');fireEvent.click(within(file).getByRole('button',{name:'Schermo intero'}))
  fireEvent(window,new Event('familos:locked'))
  expect(file.className).not.toContain('os-window-fullscreen')
})


it('keeps restored Settings minimized when opening Emily until explicitly selected', async () => {
  localStorage.setItem('familos:desktop:v1:family-user', JSON.stringify([{ id: 'saved-settings', path: '/settings', x: 20, y: 20, width: 600, height: 400, mode: 'float', minimized: false }]))
  render(<Desktop />)
  await act(async () => {})
  fireEvent.click(app('Emily'))
  expect(region('Emily')).toBeTruthy()
  expect(screen.queryByRole('region', { name: 'Impostazioni, finestra' })).toBeNull()
  expect(screen.getAllByRole('region', { name: /finestra$/ })).toHaveLength(1)
  fireEvent.click(app('Impostazioni'))
  expect(region('Impostazioni')).toBeTruthy()
})

it('maximizes inside the desktop on double click and restores the exact floating frame',async()=>{
 render(<Desktop/>);await act(async()=>{});fireEvent.click(app('File'))
 const file=region('File'),bar=file.querySelector('header')!,original=file.style.width
 fireEvent.doubleClick(bar)
 expect(file.style.width).toBe('calc(100% - 16px)')
 expect(file.className).not.toContain('os-window-fullscreen')
 fireEvent.doubleClick(bar)
 expect(file.style.width).toBe(original)
})
it('tiles apps without remounting drafts and supports quarter positions',async()=>{
 render(<Desktop/>);await act(async()=>{});fireEvent.click(app('File'))
 const file=region('File'),input=within(file).getByLabelText('Bozza della finestra') as HTMLInputElement
 fireEvent.change(input,{target:{value:'preservata'}});fireEvent.click(app('Emily'))
 fireEvent.click(screen.getByRole('button',{name:'Disponi'}));fireEvent.click(screen.getByRole('button',{name:/Due zone/}))
 expect(file.style.width).toBe('calc(50% - 12px)')
 expect(region('Emily').style.left).toBe('calc(50% + 4px)')
 fireEvent.change(within(file).getByLabelText('Posizione finestra'),{target:{value:'bottom-right'}})
 expect(file.style.top).toBe('calc(50% + 4px)')
 expect(file.style.height).toBe('calc(50% - 12px)')
 fireEvent.doubleClick(file.querySelector('header')!)
 fireEvent.doubleClick(file.querySelector('header')!)
 expect(file.style.top).toBe('calc(50% + 4px)')
 expect(input.value).toBe('preservata')
})
it('keeps OS fullscreen when restoring an app fullscreen',async()=>{
 const request=vi.fn(async()=>{}),exit=vi.fn(async()=>{})
 Object.defineProperty(document.documentElement,'requestFullscreen',{value:request,configurable:true})
 Object.defineProperty(document,'exitFullscreen',{value:exit,configurable:true})
 render(<Desktop/>);await act(async()=>{})
 await act(async()=>fireEvent.click(screen.getByRole('button',{name:'OS a schermo intero'})))
 fireEvent.click(app('File'));const file=region('File')
 fireEvent.click(within(file).getByRole('button',{name:'Schermo intero'}))
 fireEvent.click(within(file).getByRole('button',{name:'Torna in finestra'}))
 expect(exit).not.toHaveBeenCalled()
 expect(screen.getByRole('button',{name:'Esci da schermo intero OS'})).toBeTruthy()
})

it('keeps window ancestors in creation order when focus changes, preserving iframe connections',async()=>{
 render(<Desktop/>);await act(async()=>{})
 fireEvent.click(app('Emily'));const first=region('Emily')
 fireEvent.click(app('File'));const second=region('File')
 const parent=first.parentElement!
 const order=()=>Array.from(parent.children).filter(x=>x===first||x===second)
 expect(order()).toEqual([first,second])
 fireEvent.click(app('Emily'))
 expect(order()).toEqual([first,second])
 expect(Number(first.style.zIndex)).toBeGreaterThan(Number(second.style.zIndex))
 fireEvent.click(app('Emily'))
 expect(first.style.display).toBe('none')
 fireEvent.click(app('Emily'))
 expect(first.style.display).not.toBe('none')
 expect(order()).toEqual([first,second])
})
