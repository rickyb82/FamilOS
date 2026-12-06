// @vitest-environment jsdom
import React from 'react'
import { it,expect,vi } from 'vitest'
import { render,screen,fireEvent,cleanup } from '@testing-library/react'
import AppWindowBoundary from '../src/components/AppWindowBoundary'
it('contains an app failure without losing another window draft',()=>{
 const log=vi.spyOn(console,'error').mockImplementation(()=>{})
 const Broken=()=>{throw new Error('synthetic app failure')}
 try{
  const {rerender}=render(<><input aria-label="Bozza altra app"/><AppWindowBoundary route="/good"><p>App pronta</p></AppWindowBoundary></>)
  const draft=screen.getByLabelText('Bozza altra app') as HTMLInputElement
  fireEvent.change(draft,{target:{value:'Da conservare'}})
  rerender(<><input aria-label="Bozza altra app"/><AppWindowBoundary route="/bad"><Broken/></AppWindowBoundary></>)
  expect(screen.getByText('Questa finestra non si è caricata')).toBeTruthy()
  expect(screen.getByLabelText('Bozza altra app')).toBe(draft)
  expect(draft.value).toBe('Da conservare')
 }finally{cleanup();log.mockRestore()}
})
it('does not remount a healthy app when its route changes',()=>{
 const {rerender}=render(<AppWindowBoundary route="/editor?new=1"><input aria-label="Documento"/></AppWindowBoundary>)
 const input=screen.getByLabelText('Documento') as HTMLInputElement
 fireEvent.change(input,{target:{value:'Prima bozza'}})
 rerender(<AppWindowBoundary route="/editor"><input aria-label="Documento"/></AppWindowBoundary>)
 expect(screen.getByLabelText('Documento')).toBe(input)
 expect(input.value).toBe('Prima bozza')
 cleanup()
})
