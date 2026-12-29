import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, expect, it, vi } from 'vitest'
import { initUserPrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import { WorldMemoryChronology } from './world-memory-chronology'
import { WorldMemoryReading } from './world-memory-reading'
import type { WorldMemoryChronicleEvent, WorldMemoryChronology as ChronologyData } from './world-memory-chronology-model'

afterEach(cleanup)

const chronologyOf = (
  events: readonly WorldMemoryChronicleEvent[], rangeStartSec: number, rangeEndSec: number,
): ChronologyData => ({ events, rangeStartSec, rangeEndSec, missingEvidence: 0, retainedFromSeq: null })

it('updates dates for the same record in the reader and the chronology when the language changes', async () => {
  const previous = userPrefs.peek().language
  const disposePrefs = initUserPrefs()
  const date = new Date('2026-12-02T18:00:00.000Z')
  const timestampSec = date.getTime() / 1000
  const event: WorldMemoryChronicleEvent = {
    kind: 'added', seq: 1, timestampSec, factId: 'fact', revision: 1, currentClaimId: 'fact',
    claimLabel: 'Recorded evidence', previousClaimText: null, summary: null, authorKeeper: 'atlas', category: 'fact',
  }
  const chronology = chronologyOf([event], timestampSec, timestampSec)
  const label = (language: string) => new Intl.DateTimeFormat(language, { dateStyle: 'full' }).format(date)
  const readingLabel = (language: string) => new Intl.DateTimeFormat(language, { dateStyle: 'medium', timeStyle: 'short' }).format(date)
  try {
    updateUserPrefs({ language: 'ko' })
    const view = render(html`<${WorldMemoryChronology} chronology=${chronology} window="24h" status="ready" view="list"
      onOpenEventClaim=${vi.fn()} onViewChange=${vi.fn()} onSelectEvent=${vi.fn()}
      selectedChange=${null} selectedClaimId=${null} />`)
    const element = screen.getByLabelText(label('ko'))
    const day = element.getAttribute('datetime')
    const reading = render(html`<${WorldMemoryReading} chronology=${chronology} claims=${[]}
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
    kind: 'edge_added', seq: 73, timestampSec: start + 18 * 60 * 60,
    factId: 'result', revision: null, currentClaimId: 'result', claimLabel: '기록에 근거한 결정',
    previousClaimText: null, summary: null, authorKeeper: 'atlas', category: 'decision',
  }
  const nearby: WorldMemoryChronicleEvent = {
    ...selected, seq: 74, timestampSec: start + 18 * 60 * 60 + 1,
  }
  const updated: WorldMemoryChronicleEvent = {
    ...selected, kind: 'updated', seq: 88, timestampSec: end,
  }
  const chronology = chronologyOf([updated, nearby, selected], start, end)
  const view = (event: WorldMemoryChronicleEvent | null, data: ChronologyData = chronology) => html`
    <${WorldMemoryChronology} chronology=${data} window="24h" status="ready" view="list"
      onOpenEventClaim=${vi.fn()} onViewChange=${vi.fn()} onSelectEvent=${vi.fn()}
      selectedChange=${event && { seq: event.seq, state: { kind: 'held', event, refreshError: null }, origin: 'relation' }}
      selectedClaimId="result" />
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
  const recorded: WorldMemoryChronicleEvent = {
    kind: 'updated', seq: 42, timestampSec, factId: 'original', revision: 1, currentClaimId: 'original',
    claimLabel: 'Original evidence', previousClaimText: null, summary: null, authorKeeper: 'atlas', category: 'fact',
  }
  const view = (event: WorldMemoryChronicleEvent) => html`
    <${WorldMemoryChronology} chronology=${chronologyOf([event], timestampSec - 60, timestampSec + 60)}
      window="24h" status="ready" view=${mode} onOpenEventClaim=${vi.fn()} onViewChange=${vi.fn()} onSelectEvent=${vi.fn()}
      selectedChange=${null} selectedClaimId=${null} />
  `
  const action = (name: string) => mode === 'list'
    ? within(screen.getByRole('heading', { name }).closest('li')!).getByRole('button', { name: '현재 기억을 지도에서 보기' })
    : within(screen.getByRole('region', { name: 'atlas 변경 기록' })).getByRole('button', { name: new RegExp(name) })

  const rendered = render(view(recorded))
  const stable = action('Original evidence')
  stable.focus()
  rendered.rerender(view({ ...recorded, claimLabel: 'Original evidence, reread' }))
  expect(action('Original evidence, reread')).toBe(stable)
  expect(document.activeElement).toBe(stable)

  const heading = screen.getByRole('heading', { name: '기억의 연대기' })
  rendered.rerender(view({ ...recorded, currentClaimId: 'different-current-claim' }))
  expect(action('Original evidence')).toBe(stable)
  expect(document.activeElement).toBe(heading)

  stable.focus()
  rendered.rerender(view({
    ...recorded, seq: 43, factId: 'replacement', currentClaimId: 'replacement', claimLabel: 'Replacement evidence',
  }))
  expect(action('Replacement evidence')).toBeTruthy()
  expect(document.activeElement).toBe(heading)

  const kind = screen.getByRole('combobox', { name: '변경 유형' })
  kind.focus()
  rendered.rerender(view(recorded))
  expect(document.activeElement).toBe(kind)
})

it('starts another period unfiltered, also when the reader comes back to the first one', () => {
  const now = Date.parse('2026-12-02T12:00:00Z') / 1000
  const change = (kind: 'added' | 'updated', seq: number): WorldMemoryChronicleEvent => ({
    kind, seq, timestampSec: now - seq, factId: `fact-${seq}`, revision: 1, currentClaimId: null,
    claimLabel: `기억 ${seq}`, previousClaimText: null, summary: null, authorKeeper: 'atlas', category: 'decision',
  })
  const chronology = chronologyOf([change('added', 1), change('updated', 2)], now - 3600, now)
  const view = (window: '24h' | '7d') => html`
    <${WorldMemoryChronology} chronology=${chronology} window=${window} status="ready" view="list"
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

it('offers a 1-click filter reset when an active filter yields zero matches and returns focus to kind select', () => {
  const now = Date.parse('2026-12-02T12:00:00Z') / 1000
  const addedFact: WorldMemoryChronicleEvent = {
    kind: 'added', seq: 1, timestampSec: now, factId: 'fact-1', revision: 1, currentClaimId: null,
    claimLabel: '추가된 사실', previousClaimText: null, summary: null, authorKeeper: 'atlas', category: 'fact',
  }
  const updatedDecision: WorldMemoryChronicleEvent = {
    kind: 'updated', seq: 2, timestampSec: now - 60, factId: 'fact-2', revision: 1, currentClaimId: null,
    claimLabel: '수정된 결정', previousClaimText: null, summary: null, authorKeeper: 'atlas', category: 'decision',
  }
  const view = (events: readonly WorldMemoryChronicleEvent[]) => html`
    <${WorldMemoryChronology} chronology=${chronologyOf(events, now - 3600, now)} window="24h" status="ready" view="list"
      onOpenEventClaim=${vi.fn()} onViewChange=${vi.fn()} onSelectEvent=${vi.fn()} selectedChange=${null} selectedClaimId=${null} />
  `
  const rendered = render(view([addedFact, updatedDecision]))
  const kind = screen.getByRole<HTMLSelectElement>('combobox', { name: '변경 유형' })
  const category = screen.getByRole<HTMLSelectElement>('combobox', { name: '현재 기억의 카테고리' })
  fireEvent.change(kind, { target: { value: 'updated' } })
  fireEvent.change(category, { target: { value: 'fact' } })
  expect(screen.getByText('선택한 범위에서 확인할 수 있는 변경 기록이 없습니다.')).toBeTruthy()
  const resetBtn = screen.getByTestId('wc-chronology-filter-reset')
  expect(resetBtn.textContent?.trim()).toBe('필터 초기화')
  fireEvent.click(resetBtn)
  expect(kind.value).toBe('')
  expect(category.value).toBe('')
  expect(screen.getByText('추가된 사실')).toBeTruthy()
  expect(screen.getByText('수정된 결정')).toBeTruthy()
  expect(document.activeElement).toBe(kind)

  // Truly empty chronology without an active filter does not show the filter reset button
  rendered.rerender(view([]))
  expect(screen.getByText('이 기간에 기록된 변경이 없습니다.')).toBeTruthy()
  expect(screen.queryByTestId('wc-chronology-filter-reset')).toBeNull()
})
