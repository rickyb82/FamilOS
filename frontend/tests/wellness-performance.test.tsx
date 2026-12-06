// @vitest-environment jsdom
import React from 'react'
import { afterEach, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import Wellness from '../src/pages/Wellness'
import { LinePlot, MiniHeart, plotScale } from '../src/pages/WellnessCharts'
import * as model from '../src/lib/wellness'

vi.mock('../src/lib/auth', () => ({ useAuth: () => ({ me: { user: { id: 'synthetic-adult', role: 'adult', display_name: 'Ada' } } }) }))
afterEach(() => { cleanup(); vi.useRealTimers(); vi.restoreAllMocks() })

it('bounds dense plotting and preserves real extrema, timestamps and the full export', () => {
  // More points than Math.min(...values) can safely accept on common engines.
  const points = Array.from({ length: 200000 }, (_, i) => ({ t: i, v: 90 + i % 7 }))
  points[50321].v = 210; points[50322].v = 40
  const chart = model.chartEnvelope(points, 0, 199999)
  expect(chart.points.length).toBeLessThanOrEqual(640)
  expect(chart.min).toBe(40); expect(chart.max).toBe(210)
  expect(chart.points).toContain(points[50321]); expect(chart.points).toContain(points[50322])
  expect(chart.points[0]).toBe(points[0]); expect(chart.points.at(-1)).toBe(points.at(-1))
  expect(chart.segments).toHaveLength(1) // Decimation is not a signal dropout.
  expect(chart.points.every(p => points[p.t] === p)).toBe(true)
  expect(points).toHaveLength(200000)
  const analysis = { ...model.demoAnalysis(200000), heart_rate: points }
  expect(model.analysisCsv(analysis).split('\n').some(row => row.split(',')[1] === 'heart_rate' && row.split(',')[2] === '210')).toBe(true)
  const { container } = render(<LinePlot points={points} start={0} end={199999} color="green" kind="heart" label="Synthetic dense signal" />)
  expect(container.querySelectorAll('circle').length).toBeLessThanOrEqual(640)
  expect(container.querySelectorAll('polyline')).toHaveLength(1)
})

it('never connects over original gaps or warning boundaries, including gaps within one bucket', () => {
  const points = [{ t: 0, v: 90 }, { t: 1, v: 91 }, { t: 12, v: 200 }, { t: 13, v: 201 },
    { t: 14, v: 50, warnings: ['contact'] }, { t: 15, v: 70 }, { t: 16, v: 71 }]
  const chart = model.chartEnvelope(points, 0, 100, 1)
  for (const segment of chart.segments) {
    for (let i = 1; i < segment.length; i++) {
      const first = points.indexOf(segment[i - 1]), last = points.indexOf(segment[i])
      const original = model.chartSegments(points.slice(first, last + 1))
      expect(original).toHaveLength(1)
    }
  }
  expect(chart.points).toContain(points[3]); expect(chart.points).toContain(points[4])
  expect(chart.segments.every(segment => segment.length === 1)).toBe(true)
  const unordered = [...points].reverse()
  expect(model.chartEnvelope(unordered, 0, 100, 1)).toEqual(chart)
  expect(unordered[0]).toBe(points[6])
})

it('keeps archived chart calculations out of the one-second live refresh', async () => {
  vi.useFakeTimers()
  const analysis = model.demoAnalysis(Date.now() / 1000)
  vi.spyOn(model.wellness, 'analysis').mockResolvedValue(analysis)
  vi.spyOn(model.wellness, 'state').mockImplementation(async () => model.demoState(Date.now() / 1000))
  const envelope = vi.spyOn(model, 'chartEnvelope')
  render(<Wellness />)
  await act(async () => { await vi.advanceTimersByTimeAsync(0) })
  const initial = envelope.mock.calls.length
  expect(initial).toBeGreaterThan(0)
  await act(async () => { await vi.advanceTimersByTimeAsync(3000) })
  expect(model.wellness.state).toHaveBeenCalledTimes(4)
  expect(envelope).toHaveBeenCalledTimes(initial)
})

it('fetches history only on the dashboard and resumes live requests after visibility returns', async () => {
  vi.useFakeTimers()
  const analysis = vi.spyOn(model.wellness, 'analysis').mockResolvedValue(model.demoAnalysis(Date.now() / 1000))
  const state = vi.spyOn(model.wellness, 'state').mockImplementation(async () => model.demoState(Date.now() / 1000))
  render(<Wellness />)
  await act(async () => { await vi.advanceTimersByTimeAsync(0) })
  expect(analysis).toHaveBeenCalledTimes(1)
  fireEvent.click(screen.getByRole('tab', { name: 'Profilo' }))
  await act(async () => { await vi.advanceTimersByTimeAsync(15000) })
  expect(analysis).toHaveBeenCalledTimes(1)
  fireEvent.click(screen.getByRole('tab', { name: 'Panoramica' }))
  await act(async () => { await vi.advanceTimersByTimeAsync(0) })
  expect(analysis).toHaveBeenCalledTimes(2)
  vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('hidden')
  fireEvent(document, new Event('visibilitychange'))
  const stateCount = state.mock.calls.length
  await act(async () => { await vi.advanceTimersByTimeAsync(15000) })
  expect(state).toHaveBeenCalledTimes(stateCount)
  expect(analysis).toHaveBeenCalledTimes(2)
  vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
  fireEvent(document, new Event('visibilitychange'))
  await act(async () => { await vi.advanceTimersByTimeAsync(0) })
  expect(state).toHaveBeenCalledTimes(stateCount + 1)
  expect(analysis).toHaveBeenCalledTimes(3)
})

it('shows numeric scales aligned with plotted values and units in point details', () => {
  const points = [{t:0,v:60},{t:1,v:90},{t:2,v:120}]
  const {container} = render(<LinePlot points={points} start={0} end={2} kind="heart" color="green" unit="BPM" label="Battito sintetico" />)
  const labels = [...container.querySelectorAll('.wl-y-axis-left span')].map(node => node.textContent)
  const rightLabels = [...container.querySelectorAll('.wl-y-axis-right span')].map(node => node.textContent)
  expect(labels).toEqual(['150','100','50'])
  expect(rightLabels).toEqual(labels)
  const circles = [...container.querySelectorAll('circle')]
  expect(Number(circles[1].getAttribute('cy'))).toBeCloseTo(64)
  expect(circles[1].querySelector('title')?.textContent).toContain('90 BPM')
  fireEvent.click(circles[1])
  expect(container.querySelector('output')?.textContent).toContain('90 BPM')
  expect(points.map(point => point.v)).toEqual([60,90,120])
})

it('does not invent numeric scale labels for an empty metric', () => {
  const {container} = render(<LinePlot points={[]} start={0} end={10} kind="dots" color="green" unit="%" label="SpO₂" />)
  expect(container.querySelectorAll('.wl-y-axis span')).toHaveLength(0)
  expect(screen.getByText('Nessuna rilevazione in questo periodo')).toBeTruthy()
})


it('uses readable ticks without a saturation scale above100%', () => {
  const oxygen=plotScale(93,100,'dots','%')
  expect(oxygen.ticks).toEqual([100,95,90])
  for (const [min,max,kind] of [[52,146,'heart'],[28.3,36.7,'dots'],[0,30,'bars']] as const) {
    const scale=plotScale(min,max,kind)
    expect(scale.low).toBeLessThanOrEqual(min);expect(scale.high).toBeGreaterThanOrEqual(max)
    expect(scale.ticks.length).toBeLessThanOrEqual(5)
  }
})

it('states the exact dated five-minute interval and times under the heart plot', () => {
  const now=Date.UTC(2026,10,26,16,45)/1000
  render(<MiniHeart points={[{t:now-60,v:93}]} now={now} />)
  expect(screen.getByText('Ultimi 5 minuti')).toBeTruthy()
  expect(screen.getByText('26 nov 2026 · 17:40 → 26 nov 2026 · 17:45 · Roma')).toBeTruthy()
  const axis=screen.getByLabelText('Orari di acquisizione, Roma')
  expect(axis.textContent).toContain('17:40');expect(axis.textContent).toContain('17:45')
})


it('shows real central samples and a range instead of same-time vertical strokes', () => {
  const points=[{t:0,v:60,source:'oura-ordinary-history'},{t:0,v:100,source:'oura-ordinary-history'},{t:300,v:80,source:'oura-ordinary-history'},{t:600,v:90,source:'oura-ordinary-history'},{t:1800,v:70,source:'oura-ordinary-history'}]
  const result=model.heartTrend(points,0,1800,100)
  expect(result.every(cell=>points.includes(cell.point))).toBe(true)
  expect(result[0].low).toBe(60);expect(result[0].high).toBe(100);expect(result[0].count).toBe(2)
  expect(result.map(cell=>cell.segment)).toEqual([0,0,0,1])
  const {container}=render(<LinePlot points={points} start={0} end={1800} kind="heart" color="green" unit="BPM" label="Battito sintetico" />)
  expect(container.querySelectorAll('polyline')).toHaveLength(1)
  expect(container.querySelector('polyline')?.getAttribute('stroke-dasharray')).toBe('5 4')
  expect(screen.getByText(/Fascia chiara/)).toBeTruthy()
  expect(points).toHaveLength(5)
})


it('connects regular metric readings without bridging missing periods or changing their values', () => {
  const points=[0,300,600,900,1200,6000].map((t,i)=>({t,v:95+i%4,source:'synthetic-oxygen'}))
  const trend=model.metricTrend(points,0,6000)
  expect(trend.map(p=>p.segment)).toEqual([0,0,0,0,0,1])
  expect(trend.every(p=>points.includes(p.point))).toBe(true)
  const warned=[...points.slice(0,4),{...points[4],warnings:['contact']},points[5]]
  expect(new Set(model.metricTrend(warned,0,6000).map(p=>p.segment)).size).toBe(3)
  expect(model.metricTrend([{t:0,v:1},{t:3600,v:2}],0,3600).map(p=>p.segment)).toEqual([0,1])
})

it.each([['%','dots'],['°C','dots'],['resp/min','dots'],['s / record','bars'],['passi / record','bars']] as const)('uses the same readable trend, extrema and selection for %s', (unit,kind) => {
  const points=[0,60,120,180,240,1000].map((t,i)=>({t,v:i+10,source:'synthetic'}))
  const {container}=render(<LinePlot points={points} start={0} end={1000} color="teal" kind={kind} unit={unit} label="Metrica sintetica" />)
  expect(container.querySelectorAll('polyline')).toHaveLength(1)
  expect(container.querySelectorAll('.wl-y-axis-left span').length).toBeGreaterThan(1)
  expect(container.querySelector('.wl-y-axis-left')?.textContent).toBe(container.querySelector('.wl-y-axis-right')?.textContent)
  expect(container.querySelector('.wl-heart-legend')?.textContent).toContain(unit)
  const dots=container.querySelectorAll('circle');fireEvent.click(dots[2])
  expect(container.querySelector('output')?.textContent).toContain(`12 ${unit}`)
  expect(points.map(p=>p.v)).toEqual([10,11,12,13,14,15])
})
