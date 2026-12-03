import { cleanup, fireEvent, render, screen, within } from '@testing-library/preact'
import { html } from 'htm/preact'
import { afterEach, expect, it, vi } from 'vitest'
import { WorldMemoryChronology } from './world-memory-chronology'
import type { WorldMemoryChronicleEvent, WorldMemoryChronology as ChronologyData } from './world-memory-chronology-model'

afterEach(cleanup)

it('pins the exact selected revision on the pooled time axis only while it is available', () => {
  const start = Date.parse('2026-12-02T00:00:00Z') / 1000
  const end = start + 24 * 60 * 60
  const selected: WorldMemoryChronicleEvent = {
    key: 'edge_added:seq:73', kind: 'edge_added', seq: 73, timestampSec: start + 18 * 60 * 60,
    factId: 'result', currentClaimId: 'result', claimLabel: '기록에 근거한 결정',
    previousClaimText: null, summary: null, authorKeeper: 'atlas', category: 'decision',
  }
  const nearby: WorldMemoryChronicleEvent = {
    ...selected, key: 'edge_added:seq:74', seq: 74, timestampSec: start + 18 * 60 * 60 + 1,
  }
  const updated: WorldMemoryChronicleEvent = {
    ...selected, key: 'updated:seq:88', kind: 'updated', seq: 88, timestampSec: end,
  }
  const chronology = { rangeStartSec: start, rangeEndSec: end, events: [updated, nearby, selected] }
  const view = (event: WorldMemoryChronicleEvent | null, data: ChronologyData = chronology) => html`
    <${WorldMemoryChronology} chronology=${data} diff=${null} window="24h" status="ready" view="list"
      onWindowChange=${vi.fn()} onOpenEventClaim=${vi.fn()} onViewChange=${vi.fn()} onSelectEvent=${vi.fn()}
      selectedChange=${event && { event, snapshot: null, origin: 'relation' }} selectedClaimId="result" />
  `
  const axis = () => screen.getByRole('figure', { name: '기록 시각 분포' })
  const marker = () => axis().querySelector<HTMLTimeElement>('.wc-axis-selection')
  const relationTicks = () => axis().querySelector('[data-kind="edge_added"] .wc-axis-marks')

  const rendered = render(view(null))
  expect(marker()).toBeNull()
  expect(relationTicks()?.getAttribute('d')).toBe('M748.5 3v10')

  rendered.rerender(view({ ...selected }))
  expect(marker()?.getAttribute('datetime')).toBe('2026-12-02T18:00:00.000Z')
  expect(marker()?.textContent).toContain('선택한 변경 시각')
  expect(marker()?.closest('[data-kind]')?.getAttribute('data-kind')).toBe('edge_added')
  expect(Number.parseFloat(marker()?.style.left ?? '')).toBeCloseTo(74.85)
  expect(relationTicks()?.getAttribute('d')).toBe('M748.5 3v10')

  const filter = screen.getByRole('combobox', { name: '변경 유형' })
  fireEvent.change(filter, { target: { value: 'updated' } })
  expect(within(axis()).getByText('수정')).toBeTruthy()
  expect(marker()).toBeNull()
  fireEvent.change(filter, { target: { value: '' } })
  expect(marker()).toBeTruthy()

  rendered.rerender(view(selected, { ...chronology, events: [updated, nearby] }))
  expect(relationTicks()?.getAttribute('d')).toBe('M748.5 3v10')
  expect(marker()).toBeNull()
})
