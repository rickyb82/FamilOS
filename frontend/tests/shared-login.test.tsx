// @vitest-environment jsdom
import React from 'react'
import { MemoryRouter } from 'react-router-dom'
import { beforeEach,afterEach,it,expect,vi } from 'vitest'
import { render,screen,fireEvent,waitFor,cleanup } from '@testing-library/react'
import Login from '../src/pages/Login'
import LockScreen from '../src/components/LockScreen'
import {get,post} from '../src/lib/api'
const refresh=vi.hoisted(()=>vi.fn())
vi.mock('../src/lib/auth',()=>({useAuth:()=>({me:{user:{id:'test',role:'adult',display_name:'Test'},prefs:{appearance:{lock_after_minutes:1}}},refresh,logout:vi.fn()})}))
vi.mock('../src/lib/api',()=>({get:vi.fn(),post:vi.fn()}))
vi.mock('../src/components/Brand',()=>({default:()=> <span>FamilOS</span>}))
beforeEach(()=>{vi.clearAllMocks();vi.mocked(get).mockImplementation(async path=>path==='/auth/features'?{passkeys:false}:{trusted:true,children:[{id:'kid-test',display_name:'Bambino di prova',avatar:'🐻'}]});vi.mocked(post).mockResolvedValue({});refresh.mockReset()})
afterEach(()=>{cleanup();vi.useRealTimers();vi.restoreAllMocks()})
it('uses the child PIN in the same login page and returns to adult sign-in',async()=>{
 render(<MemoryRouter><Login/></MemoryRouter>)
 await screen.findByText('Email e password')
 fireEvent.click(screen.getByRole('button',{name:'Bambini',exact:true}))
 fireEvent.click(await screen.findByRole('button',{name:/Bambino di prova/}))
 for(const n of ['1','2','3','4'])fireEvent.click(screen.getByRole('button',{name:n,exact:true}))
 fireEvent.click(screen.getByRole('button',{name:'OK',exact:true}))
 await waitFor(()=>expect(post).toHaveBeenCalledWith('/auth/pin-login',{user_id:'kid-test',pin:'1234'}))
 expect(refresh).toHaveBeenCalled()
 fireEvent.click(screen.getByRole('button',{name:'Accesso adulti',exact:true}))
 expect(screen.getByLabelText('Email')).toBeTruthy()
})
it('does not expose child choices on an unapproved device',async()=>{
 vi.mocked(get).mockImplementation(async path=>path==='/auth/features'?{passkeys:false}:{trusted:false,children:[]})
 render(<MemoryRouter initialEntries={['/login?access=child']}><Login/></MemoryRouter>)
 expect(await screen.findByText(/non è ancora stato approvato/)).toBeTruthy()
 expect(screen.queryByText('Bambino di prova')).toBeNull()
 expect(post).not.toHaveBeenCalled()
})
it('never auto-locks an existing profile even if its old preferences requested one minute',async()=>{
 vi.useFakeTimers()
 render(<LockScreen><div>Documento ancora aperto</div></LockScreen>)
 await vi.advanceTimersByTimeAsync(60*60*1000)
 expect(post).not.toHaveBeenCalledWith('/auth/lock',expect.anything())
 expect(screen.getByText('Documento ancora aperto')).toBeTruthy()
})
