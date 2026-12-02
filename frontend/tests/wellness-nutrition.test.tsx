// @vitest-environment jsdom
import React from 'react'
import { afterEach, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import NutritionPanel from '../src/pages/NutritionPanel'
import { api } from '../src/lib/api'
vi.mock('../src/lib/api', () => ({ api: vi.fn() }))
vi.mock('../src/lib/dictation', () => ({ useDictation: () => ({ listening: false, interim: '', notice: '', toggle: vi.fn() }) }))
const plan = { revision: 0, monthly_loss_kg: 1.5, maintenance_kcal: null, protein_g: null, carbs_g: null, fat_g: null, fiber_g: null }
function report(entries: any[] = []) { return { date: '2026-01-03', entries, totals: { kcal: entries.length ? 500 : 0, protein_g: 25, carbs_g: 60, fat_g: 16, fiber_g: 5 }, unknown_items: { kcal: 0, protein_g: 0, carbs_g: 0, fat_g: 0, fiber_g: 0 }, targets: { kcal: 2400, protein_g: 120, carbs_g: 300, fat_g: 80, fiber_g: 25 }, remaining: { kcal: 1900, protein_g: 95, carbs_g: 240, fat_g: 64, fiber_g: 20 }, complete: false, plan, notes: ['Consumo parziale: i periodi senza dati non valgono zero.'], target_is_provisional: true, planned_deficit_kcal_day: 379, energy: { total_kcal: 2500, active_kcal: 600, coverage_fraction: .75 } } }
afterEach(() => { cleanup(); vi.clearAllMocks(); vi.restoreAllMocks() })

it('AI estimates remain editable and are saved only after confirmation, on the selected earlier day', async () => {
  let entries: any[] = []
  vi.mocked(api).mockImplementation(async (path, init) => {
    if (path.includes('/estimate')) return { items: [{ name: 'Piatto sintetico', quantity: 'una porzione', kcal: 500, protein_g: 25, carbs_g: 60, fat_g: 16, fiber_g: 5 }], assumptions: 'Porzione dichiarata', questions: [] } as any
    if (path.includes('/entries/')) { entries = [JSON.parse(String(init?.body))]; return entries[0] }
    if (path.includes('/reports')) return [] as any
    return report(entries) as any
  })
  render(<NutritionPanel />)
  await screen.findByText('Il diario del giorno')
  fireEvent.change(screen.getByLabelText('Data diario alimentare'), { target: { value: '2026-01-03' } })
  await waitFor(() => expect(api).toHaveBeenCalledWith('/wellness/v1/nutrition/day?date=2026-01-03'))
  fireEvent.change(screen.getByLabelText('Cosa hai mangiato?'), { target: { value: 'Un pasto sintetico' } })
  fireEvent.click(screen.getByRole('button', { name: 'Stima con AI' }))
  await screen.findByText('Controlla prima di salvare')
  expect(entries).toHaveLength(0)
  fireEvent.change(screen.getByLabelText('Calorie alimento 1'), { target: { value: '550' } })
  fireEvent.click(screen.getByRole('button', { name: 'Conferma e salva' }))
  await waitFor(() => expect(entries).toHaveLength(1))
  expect(entries[0].date).toBe('2026-01-03')
  expect(entries[0].items[0].kcal).toBe(550)
  expect(screen.getByText(/Budget iniziale, provvisorio:/).textContent?.replaceAll('.', '')).toContain('2400 kcal')
})

it('deletion asks confirmation and sends the expected revision, then reloads the day', async () => {
  let entries = [{ id: 'a', date: '2026-01-03', meal: 'cena', text: 'Cena sintetica', estimated: true, revision: 3, items: [{ name: 'Test', quantity: '', kcal: 500 }] }]
  vi.spyOn(window, 'confirm').mockReturnValue(true)
  vi.mocked(api).mockImplementation(async (path, init) => {
    if (init?.method === 'DELETE') { expect(path).toBe('/wellness/v1/nutrition/entries/a?revision=3'); entries = []; return {} as any }
    if (path.includes('/reports')) return [] as any
    return report(entries) as any
  })
  render(<NutritionPanel />)
  await screen.findByText('Cena sintetica')
  fireEvent.click(screen.getByRole('button', { name: 'Elimina' }))
  await waitFor(() => expect(screen.queryByText('Cena sintetica')).toBeNull())
  expect(window.confirm).toHaveBeenCalledOnce()
})
