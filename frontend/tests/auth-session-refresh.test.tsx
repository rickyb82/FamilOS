// @vitest-environment jsdom
import React from 'react'
import {it,expect,vi} from 'vitest'
import {render,screen,fireEvent,waitFor,cleanup} from '@testing-library/react'
import {AuthProvider,useAuth} from '../src/lib/auth'
import {get} from '../src/lib/api'
vi.mock('../src/lib/api',()=>({get:vi.fn(),post:vi.fn()}))
it('refreshes cross-tab lock state without reloading open app drafts',async()=>{
 vi.mocked(get).mockResolvedValue({user:{id:'test',role:'adult',display_name:'Test'},session_locked:false})
 function Probe(){const {me}=useAuth();return <>{me&&<input aria-label="Bozza aperta"/>}</>}
 const view=render(<AuthProvider><Probe/></AuthProvider>)
 try{
  const draft=await screen.findByLabelText('Bozza aperta') as HTMLInputElement
  fireEvent.change(draft,{target:{value:'Da non perdere'}})
  const before=vi.mocked(get).mock.calls.length
  fireEvent(window,new StorageEvent('storage',{key:'familos:session',newValue:'123'}))
  await waitFor(()=>expect(vi.mocked(get).mock.calls.length).toBe(before+1))
  expect(screen.getByLabelText('Bozza aperta')).toBe(draft)
  expect(draft.value).toBe('Da non perdere')
 }finally{view.unmount();cleanup()}
})
