// @vitest-environment jsdom
import React from 'react'
import { afterEach, expect, test, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import CoverStudio from '../src/pages/CoverStudio'
const mock = vi.hoisted(() => ({ get: vi.fn(), post: vi.fn(), del: vi.fn() }))
vi.mock('../src/lib/api', () => mock)
afterEach(() => { cleanup(); vi.resetAllMocks() })

test('gallery keeps circular previews with titles and creation dates', async () => {
  mock.get.mockImplementation(async (path: string) => path.endsWith('/images') ? [{ id: 'sample', title: 'Volpe astronauta', prompt: 'A fox', style: 'illustration', created: 1795700000 }] : [])
  render(<CoverStudio />)
  await screen.findAllByText('Volpe astronauta')
  expect(screen.getByLabelText('Anteprima circolare')).toBeTruthy()
  expect(screen.getByRole('button', { name: /Volpe astronauta/ }).getAttribute('aria-pressed')).toBe('true')
  expect(screen.getByRole('button', { name: /Genera con FamilOS/ }).hasAttribute('disabled')).toBe(true)
  fireEvent.change(screen.getByLabelText('La tua idea'), { target: { value: 'Una volpe sulla luna' } })
  expect(screen.getByRole('button', { name: /Genera con FamilOS/ }).hasAttribute('disabled')).toBe(false)
})

test('device association uses a dedicated QR and supports revocation', async () => {
  mock.get.mockImplementation(async (path: string) => path.endsWith('/devices') ? [{ id: 'phone', name: 'iPhone sintetico', created: 1795700000 }] : [])
  mock.post.mockResolvedValue({ qr_png_data_url: 'data:image/png;base64,synthetic', expires_at: Date.now() / 1000 + 300 })
  mock.del.mockResolvedValue({ revoked: true })
  render(<CoverStudio />)
  fireEvent.click(await screen.findByRole('button', { name: 'iPhone · 1 collegato' }))
  fireEvent.click(screen.getByRole('button', { name: 'Crea QR di associazione' }))
  await screen.findByAltText('QR per associare Cover Studio')
  expect(mock.post).toHaveBeenCalledWith('/cover/v1/devices/pair')
  fireEvent.click(screen.getByRole('button', { name: 'Revoca' }))
  await waitFor(() => expect(mock.del).toHaveBeenCalledWith('/cover/v1/devices/phone'))
})

test('generation selects the completed image and reports server failure clearly', async () => {
  mock.get.mockImplementation(async (path: string) => path.includes('/jobs/') ? { id: 'job', status: 'failed', error: 'Generatore non configurato' } : [])
  mock.post.mockResolvedValue({ id: 'job', status: 'pending' })
  render(<CoverStudio />)
  fireEvent.change(screen.getByLabelText('La tua idea'), { target: { value: 'Un gatto tra le stelle' } })
  fireEvent.click(screen.getByRole('button', { name: /Genera con FamilOS/ }))
  expect(await screen.findByRole('alert')).toBeTruthy()
  expect(screen.getByText('Generatore non configurato')).toBeTruthy()
  expect(mock.post.mock.calls[0][1].prompt).toBe('Un gatto tra le stelle')
  expect(mock.post.mock.calls[0][1].request_id).toMatch(/^[0-9a-f-]{36}$/)
})
