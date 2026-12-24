import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, expect, it, vi } from 'vitest'
import { initUserPrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import { decodeWorldDiff } from './types'
import { WorldMemoryChronology } from './world-memory-chronology'
import { WorldMemoryReading } from './world-memory-reading'
import type { WorldMemoryChronicleEvent, WorldMemoryChronology as ChronologyData } from './world-memory-chronology-model'

afterEach(cleanup)

it('updates dates for the same record in the reader and the chronology when the language changes', async () => {
  const previous = userPrefs.peek().language
  const disposePrefs = initUserPrefs()
  const date = new Date('2026-12-02T18:00:00.000Z')
  const timestampSec = date.getTime() / 1000
  const event: WorldMemoryChronicleEvent = {
    key: 'added:seq:1', kind: 'added', seq: 1, timestampSec, factId: 'fact', currentClaimId: 'fact',
    claimLabel: 'Recorded evidence', previousClaimText: null, summary: null, authorKeeper: 'atlas', category: 'fact',
  }
  const chronology = { events: [event], rangeStartSec: timestampSec, rangeEndSec: timestampSec }
  const label = (language: string) => new Intl.DateTimeFormat(language, { dateStyle: 'full' }).format(date)
  const readingLabel = (language: string) => new Intl.DateTimeFormat(language, { dateStyle: 'medium', timeStyle: 'short' }).format(date)
  try {
    updateUserPrefs({ language: 'ko' })
    const view = render(html`<${WorldMemoryChronology} chronology=${chronology} diff=${null} window="24h" status="ready" view="list"
      onOpenEventClaim=${vi.fn()} onViewChange=${vi.fn()} onSelectEvent=${vi.fn()}
      selectedChange=${null} selectedClaimId=${null} />`)
    const element = screen.getByLabelText(label('ko'))
    const day = element.getAttribute('datetime')
    const reading = render(html`<${WorldMemoryReading} chronology=${chronology} claims=${[]} diff=${null}
      historyStatus="ready" currentStatus="ready" window="24h" onDive=${vi.fn()} />`)
    const time = reading.container.querySelector('time')!
    expect(time.textContent).toBe(readingLabel('ko'))
    await act(() => { updateUserPrefs({ language: 'en' }) })
    expect(time.textContent).toBe(readingLabel('en'))
    expect(time.getAttribute('datetime')).toBe(date.toISOString())
    expect(screen.getByLabelText(label('en'))).toBe(element)
    expect(element.getAttribute('datetime')).toBe(day)
    expect(view.container.querySelector(`time[datetime="${date.toISOString()}"]`)).not.toBeNull()
  } finally {
    updateUserPrefs({ language: previous })
    disposePrefs()
  }
})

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
      onOpenEventClaim=${vi.fn()} onViewChange=${vi.fn()} onSelectEvent=${vi.fn()}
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

it.each(['list', 'lanes'] as const)('keeps keyboard focus attached to the same history record in %s', (mode) => {
  const timestampSec = Date.parse('2026-12-02T18:00:00Z') / 1_000
  const canonical: WorldMemoryChronicleEvent = {
    key: 'updated:seq:42', kind: 'updated', seq: 42, timestampSec,
    factId: 'original', currentClaimId: 'original', claimLabel: 'Sequenced row',
    previousClaimText: null, summary: null, authorKeeper: 'atlas', category: 'fact',
  }
  const row = { ...canonical, key: 'updated:row:0', seq: null, claimLabel: 'Original evidence' }
  const replacement = { ...row, factId: 'replacement', currentClaimId: 'replacement', claimLabel: 'Replacement evidence' }
  const view = (event: WorldMemoryChronicleEvent) => {
    const snapshot = decodeWorldDiff({ range: { window: '24h' } })
    if (!snapshot.ok) throw new Error(snapshot.error)
    const chronology = { rangeStartSec: timestampSec - 60, rangeEndSec: timestampSec + 60, events: [event] }
    return html`
      <${WorldMemoryChronology} chronology=${chronology} diff=${snapshot.value} window="24h" status="ready" view=${mode}
        onOpenEventClaim=${vi.fn()} onViewChange=${vi.fn()} onSelectEvent=${vi.fn()}
        selectedChange=${null} selectedClaimId=${null} />
    `
  }
  const action = (name: string) => mode === 'list'
    ? within(screen.getByRole('heading', { name }).closest('li')!).getByRole('button', { name: '현재 기억을 지도에서 보기' })
    : within(screen.getByRole('region', { name: 'atlas 변경 기록' })).getByRole('button', { name: new RegExp(name) })

  const rendered = render(view(canonical))
  const stable = action('Sequenced row')
  stable.focus()
  rendered.rerender(view({ ...canonical, claimLabel: 'Sequenced row with refreshed text' }))
  expect(action('Sequenced row with refreshed text')).toBe(stable)
  expect(document.activeElement).toBe(stable)

  const heading = screen.getByRole('heading', { name: '기억의 연대기' })
  rendered.rerender(view({ ...canonical, currentClaimId: 'different-current-claim' }))
  expect(action('Sequenced row')).toBe(stable)
  expect(document.activeElement).toBe(heading)

  stable.focus()
  rendered.rerender(view(row))
  expect(document.activeElement).toBe(heading)

  const original = action('Original evidence')
  original.focus()
  rendered.rerender(view(replacement))
  expect(action('Replacement evidence')).toBe(original)
  expect(document.activeElement).toBe(heading)

  const kind = screen.getByRole('combobox', { name: '변경 유형' })
  kind.focus()
  rendered.rerender(view(row))
  expect(document.activeElement).toBe(kind)
})

it('starts another period unfiltered, also when the reader comes back to the first one', () => {
  const now = Date.parse('2026-12-02T12:00:00Z') / 1000
  const change = (kind: 'added' | 'updated', seq: number): WorldMemoryChronicleEvent => ({
    key: `${kind}:seq:${seq}`, kind, seq, timestampSec: now - seq, factId: `fact-${seq}`, currentClaimId: null,
    claimLabel: `기억 ${seq}`, previousClaimText: null, summary: null, authorKeeper: 'atlas', category: 'decision',
  })
  const chronology = { rangeStartSec: now - 3600, rangeEndSec: now, events: [change('added', 1), change('updated', 2)] }
  const view = (window: '24h' | '7d') => html`
    <${WorldMemoryChronology} chronology=${chronology} diff=${null} window=${window} status="ready" view="list"
      onOpenEventClaim=${vi.fn()} onViewChange=${vi.fn()} onSelectEvent=${vi.fn()} selectedChange=${null} selectedClaimId=${null} />
  `
  const rendered = render(view('24h'))
  const kind = () => screen.getByRole<HTMLSelectElement>('combobox', { name: '변경 유형' })
  fireEvent.change(kind(), { target: { value: 'added' } })
  expect(kind().value).toBe('added')
  expect(screen.queryByText('기억 2')).toBeNull()
  rendered.rerender(view('7d'))
  expect(kind().value).toBe('')
  rendered.rerender(view('24h'))
  expect(kind().value).toBe('')
  expect(screen.getByText('기억 2')).toBeTruthy()
})
