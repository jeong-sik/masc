import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it, vi } from 'vitest'
import type { WorldMemoryChronicleEvent, WorldMemoryChronology } from './world-memory-chronology-model'
import { WorldMemoryKeeperLanes, WorldMemoryTimeSlices, type WorldMemoryKeeperLanePosition, type WorldMemoryTimeSlicePosition } from './world-memory-time-views'

const from = Date.parse('2026-11-25T00:00:00Z') / 1000
const hour = 3600
const end = from + 24 * hour

function change(
  seq: number,
  title: string,
  timestampSec: number,
  authorKeeper: string | null,
  currentClaimId: string | null,
): WorldMemoryChronicleEvent {
  return {
    seq, kind: 'updated', timestampSec, authorKeeper, currentClaimId, factId: currentClaimId ?? `fact-${seq}`,
    revision: 1, claimLabel: title, previousClaimText: null, summary: null, category: null,
  }
}

const changes = {
  unknownKeeper: change(1, '작성자 미상 기록', from + hour, null, null),
  morning: change(2, '검증 근거', from + 5 * hour, 'record-keeper', 'evidence'),
  near: change(3, '검증 절차', from + 5 * hour + 4, 'record-keeper', 'procedure'),
  latest: change(4, '배포 보고서', end, 'record-keeper', 'deploy'),
}
const chronology: WorldMemoryChronology = {
  rangeStartSec: from,
  rangeEndSec: end,
  missingEvidence: 0,
  retainedFromSeq: null,
  events: [changes.latest, changes.near, changes.morning, changes.unknownKeeper],
}

/** One change of each Keeper, `keeper-00` first, at the start of the period. */
const oneChangeEach = (count: number) => Array.from({ length: count }, (_, index) => {
  const keeper = `keeper-${String(index).padStart(2, '0')}`
  return change(100 + index, `변경 ${index}`, from, keeper, keeper)
})

afterEach(cleanup)

describe('World Memory time views', () => {
  it('opens the actual changes behind a crowded dot and names an unknown actor', () => {
    const select = vi.fn()
    render(html`<${WorldMemoryKeeperLanes} chronology=${chronology} window="24h"
      selectedSeq=${null} selectedClaimId=${null} onSelectEvent=${select} />`)

    const lanes = screen.getByRole('region', { name: 'Keeper와 변경 시각' })
    expect(within(lanes).getByText('Keeper 미상')).toBeTruthy()
    const group = within(lanes).getByRole('button', { name: 'record-keeper, 인접 변경 2건' })
    fireEvent.click(group)
    expect(group.getAttribute('aria-pressed')).toBe('true')
    const evidence = screen.getByRole('region', { name: 'record-keeper 변경 기록' })
    expect(within(evidence).queryByText('배포 보고서')).toBeNull()
    fireEvent.click(within(evidence).getByRole('button', { name: /검증 근거/ }))
    expect(select).toHaveBeenCalledWith(changes.morning)
  })

  it('reveals a selected Keeper from a later lane page when opening the view', () => {
    render(html`<${WorldMemoryKeeperLanes} chronology=${{ ...chronology, events: oneChangeEach(13) }} window="24h"
      selectedSeq=${null} selectedClaimId="keeper-12" onSelectEvent=${vi.fn()} />`)

    const lanes = screen.getByRole('region', { name: 'Keeper와 변경 시각' })
    expect(within(lanes).getByText('keeper-12')).toBeTruthy()
    expect(within(lanes).queryByText('keeper-00')).toBeNull()
    const evidence = screen.getByRole('region', { name: 'keeper-12 변경 기록' })
    expect(within(evidence).getByRole('button', { name: /변경 12/ }).getAttribute('aria-pressed')).toBe('true')
  })

  it('reopens the manually browsed Keeper page and exact group after using another time view', () => {
    const position = { current: {} as WorldMemoryKeeperLanePosition }
    const events = [changes.latest, changes.near, changes.morning].map((event) => ({ ...event, authorKeeper: 'keeper-12' }))
    const data = { ...chronology, events: [...events, ...oneChangeEach(12)] }
    const select = vi.fn()
    const view = (claimId: string, window: '24h' | '7d' = '24h') => html`<${WorldMemoryKeeperLanes}
      chronology=${data} window=${window} selectedSeq=${null} selectedClaimId=${claimId}
      position=${position} onSelectEvent=${select} />`
    const lanes = () => screen.getByRole('region', { name: 'Keeper와 변경 시각' })
    const group = () => within(lanes()).getByRole('button', { name: 'keeper-12, 인접 변경 2건' })
    const evidence = () => screen.getByRole('region', { name: 'keeper-12 변경 기록' })

    const rendered = render(view('keeper-00'))
    const pages = screen.getByRole('navigation', { name: 'Keeper 레인 페이지' })
    fireEvent.click(within(pages).getByRole('button', { name: '다음' }))
    fireEvent.click(group())
    rendered.rerender(html`<${WorldMemoryTimeSlices} chronology=${data} window="24h"
      selectedSeq=${null} selectedClaimId="keeper-00" onSelectEvent=${select} />`)
    rendered.rerender(view('keeper-00'))

    expect(within(lanes()).queryByText('keeper-00')).toBeNull()
    expect(group().getAttribute('aria-pressed')).toBe('true')
    expect(within(evidence()).queryByText('배포 보고서')).toBeNull()
    fireEvent.click(within(evidence()).getByRole('button', { name: /검증 근거/ }))
    expect(select).toHaveBeenCalledWith(events[2])

    rendered.rerender(view('keeper-00', '7d'))
    expect(within(lanes()).getByText('keeper-00')).toBeTruthy()
    expect(within(lanes()).queryByText('keeper-12')).toBeNull()
    rendered.rerender(view('keeper-01'))
    expect(within(lanes()).getByText('keeper-01')).toBeTruthy()
    expect(within(lanes()).queryByText('keeper-12')).toBeNull()
  })

  it('follows the same stored group to its new Keeper page after a refresh in another view', () => {
    const position = { current: {} as WorldMemoryKeeperLanePosition }
    const otherKeepers = oneChangeEach(24)
    const first = { ...changes.near, authorKeeper: 'keeper-23' }
    const second = { ...changes.morning, authorKeeper: 'keeper-23' }
    const data = { ...chronology, events: [first, second, ...otherKeepers] }
    const refreshed = {
      ...chronology,
      events: [{ ...first }, { ...second, claimLabel: '보강된 근거' }, ...otherKeepers,
        change(200, '새 Keeper 변경', from, 'keeper-11a', 'new-keeper')],
    }
    const changed = {
      ...refreshed,
      events: [{ ...first }, { ...second, seq: 201 }, ...refreshed.events.slice(2)],
    }
    const select = vi.fn()
    const view = (snapshot: WorldMemoryChronology) => html`<${WorldMemoryKeeperLanes}
      chronology=${snapshot} window="24h" selectedSeq=${null} selectedClaimId="keeper-00"
      position=${position} onSelectEvent=${select} />`
    const slices = (snapshot: WorldMemoryChronology) => html`<${WorldMemoryTimeSlices}
      chronology=${snapshot} window="24h" selectedSeq=${null} selectedClaimId="keeper-00"
      onSelectEvent=${select} />`
    const pages = () => screen.getByRole('navigation', { name: 'Keeper 레인 페이지' })
    const group = () => screen.getByRole('button', { name: 'keeper-23, 인접 변경 2건' })

    const rendered = render(view(data))
    fireEvent.click(within(pages()).getByRole('button', { name: '다음' }))
    expect(within(pages()).getByText('2 / 2')).toBeTruthy()
    fireEvent.click(group())
    rendered.rerender(slices(data))
    rendered.rerender(slices(refreshed))
    rendered.rerender(view(refreshed))

    expect(within(pages()).getByText('3 / 3')).toBeTruthy()
    expect(group().getAttribute('aria-pressed')).toBe('true')
    const evidence = screen.getByRole('region', { name: 'keeper-23 변경 기록' })
    expect(within(evidence).getByRole('button', { name: /보강된 근거/ })).toBeTruthy()
    expect(within(evidence).queryByRole('button', { name: /변경 23/ })).toBeNull()

    rendered.rerender(slices(changed))
    rendered.rerender(view(changed))

    expect(within(pages()).getByText('1 / 3')).toBeTruthy()
    expect(screen.getByRole('region', { name: 'keeper-00 변경 기록' })).toBeTruthy()
    expect(screen.queryByRole('region', { name: 'keeper-23 변경 기록' })).toBeNull()

    fireEvent.click(within(pages()).getByRole('button', { name: '다음' }))
    rendered.rerender(view({ ...changed, events: [...changed.events] }))
    expect(within(pages()).getByText('2 / 3')).toBeTruthy()
  })

  it('restores the exact later-page Keeper group after refreshed history and keeps that page when choosing another group', () => {
    const position = { current: {} as WorldMemoryKeeperLanePosition }
    const groupEvents = [
      changes.latest,
      { ...changes.latest, timestampSec: end - 4, claimLabel: '배포 준비' },
      changes.near,
      changes.morning,
    ].map((event, index) => ({ ...event, seq: 4 - index, authorKeeper: 'keeper-12' }))
    const events = [...groupEvents, ...oneChangeEach(12)]
    const view = (events: readonly WorldMemoryChronicleEvent[]) => html`<${WorldMemoryKeeperLanes}
      chronology=${{ ...chronology, events }} window="24h" selectedSeq=${null} selectedClaimId=${null}
      position=${position} onSelectEvent=${vi.fn()} />`
    const pages = () => screen.getByRole('navigation', { name: 'Keeper 레인 페이지' })
    const groups = () => screen.getAllByRole('button', { name: 'keeper-12, 인접 변경 2건' })
    const evidence = () => within(screen.getByRole('region', { name: 'keeper-12 변경 기록' }))

    const rendered = render(view(events))
    fireEvent.click(within(pages()).getByRole('button', { name: '다음' }))
    fireEvent.click(groups()[0]!)
    expect(evidence().getByText('검증 근거')).toBeTruthy()
    rendered.rerender(html`<div />`)
    rendered.rerender(view(events.map((event) => ({
      ...event,
      claimLabel: event.seq === 1 ? '보강된 검증 근거' : event.claimLabel,
    }))))

    expect(within(pages()).getByText('2 / 2')).toBeTruthy()
    expect(groups()[0]!.getAttribute('aria-pressed')).toBe('true')
    expect(evidence().getByText('보강된 검증 근거')).toBeTruthy()
    fireEvent.click(groups()[1]!)
    expect(within(pages()).getByText('2 / 2')).toBeTruthy()
    expect(groups()[1]!.getAttribute('aria-pressed')).toBe('true')
    expect(evidence().getByText('배포 준비')).toBeTruthy()
  })

  it('clears an opened group when a refresh puts other changes in its place', () => {
    const control = change(1, '독립 변경', from, 'a-control', null)
    const first = { ...changes.near, authorKeeper: 'z-original' }
    const second = { ...changes.morning, authorKeeper: 'z-original' }
    const view = (events: readonly WorldMemoryChronicleEvent[]) => html`<${WorldMemoryKeeperLanes}
      chronology=${{ ...chronology, events }} window="24h" selectedSeq=${null} selectedClaimId=${null}
      onSelectEvent=${vi.fn()} />`
    const laneRegion = () => screen.getByRole('region', { name: 'Keeper와 변경 시각' })

    const rendered = render(view([first, second, control]))
    const original = within(laneRegion()).getByRole('button', { name: 'z-original, 인접 변경 2건' })
    fireEvent.click(original)
    expect(original.getAttribute('aria-pressed')).toBe('true')
    expect(screen.getByRole('region', { name: 'z-original 변경 기록' })).toBeTruthy()

    rendered.rerender(view([
      { ...first, seq: 6, timestampSec: end, claimLabel: '새 기록 1' },
      { ...second, seq: 5, timestampSec: end - 1, claimLabel: '새 기록 2' },
      control,
    ]))
    const replacement = within(laneRegion()).getByRole('button', { name: 'z-original, 인접 변경 2건' })
    expect(replacement.getAttribute('aria-pressed')).toBe('false')
    expect(screen.getByRole('region', { name: 'a-control 변경 기록' })).toBeTruthy()
    expect(screen.queryByRole('region', { name: 'z-original 변경 기록' })).toBeNull()
    fireEvent.click(replacement)
    expect(replacement.getAttribute('aria-pressed')).toBe('true')
    expect(screen.getByRole('region', { name: 'z-original 변경 기록' })).toBeTruthy()
  })

  it('keeps an opened group across refresh while the same changes belong to it, and returns focus to the lane when another joins', () => {
    const { near: first, morning: second } = changes
    const view = (events: readonly WorldMemoryChronicleEvent[]) => html`<${WorldMemoryKeeperLanes}
      chronology=${{ ...chronology, events }} window="24h" selectedSeq=${null} selectedClaimId=${null}
      onSelectEvent=${vi.fn()} />`
    const group = (count: number) => screen.getByRole('button', { name: `record-keeper, 인접 변경 ${count}건` })
    const rendered = render(view([first, second]))
    group(2).focus()
    fireEvent.click(group(2))

    rendered.rerender(view([{ ...first }, { ...second, claimLabel: '보강된 근거' }]))
    expect(group(2).getAttribute('aria-pressed')).toBe('true')
    expect(document.activeElement).toBe(group(2))
    expect(screen.getByText('보강된 근거')).toBeTruthy()

    const third = { ...changes.morning, seq: 5, timestampSec: from + 5 * hour - 1 }
    rendered.rerender(view([{ ...first }, { ...second }, third]))
    expect(group(3).getAttribute('aria-pressed')).toBe('false')
    expect(document.activeElement).toBe(screen.getByRole('region', { name: 'Keeper와 변경 시각' }))
  })

  it('opens the slice containing the selected claim and includes the exact end of the requested range', () => {
    const select = vi.fn()
    render(html`<${WorldMemoryTimeSlices} chronology=${chronology} window="24h"
      selectedSeq=${null} selectedClaimId="evidence" onSelectEvent=${select} />`)

    const section = screen.getByRole('region', { name: '선택한 단면의 변경' })
    expect(within(section).getByRole('button', { name: /검증 근거/ }).getAttribute('aria-pressed')).toBe('true')
    expect(within(section).queryByText('배포 보고서')).toBeNull()
    const buckets = screen.getByRole('group', { name: '단면 시간 구간' })
    const options = within(buckets).getAllByRole('button')
    const last = options.at(-1)
    if (!last) throw new Error('Expected a final time slice')
    fireEvent.click(last)
    expect(last.getAttribute('aria-pressed')).toBe('true')
    fireEvent.click(within(screen.getByRole('region', { name: '선택한 단면의 변경' }))
      .getByRole('button', { name: /배포 보고서/ }))
    expect(select).toHaveBeenLastCalledWith(changes.latest)
  })

  it('restores a browsed slice without moving the selected recorded revision', () => {
    const later = { ...changes.latest, currentClaimId: changes.morning.currentClaimId }
    const sameClaim = { ...chronology, events: [later, changes.morning] }
    const position = { current: {} as WorldMemoryTimeSlicePosition }
    const select = vi.fn()
    const view = (selectedSeq: number, data = sameClaim) => html`<${WorldMemoryTimeSlices}
      chronology=${data} window="24h" selectedSeq=${selectedSeq}
      selectedClaimId=${changes.morning.currentClaimId} position=${position} onSelectEvent=${select} />`
    const periodButtons = () => within(screen.getByRole('group', { name: '단면 시간 구간' })).getAllByRole('button')
    const pin = () => document.querySelector('.wt-slice-pin')?.getAttribute('data-slice-index')

    const firstView = render(view(changes.morning.seq))
    expect(pin()).toBe('0')
    fireEvent.click(periodButtons().at(-1)!)
    expect(pin()).toBe('0')
    firstView.unmount()
    const secondView = render(view(changes.morning.seq))
    expect(periodButtons().at(-1)?.getAttribute('aria-pressed')).toBe('true')
    expect(pin()).toBe('0')

    fireEvent.click(periodButtons()[2]!)
    secondView.rerender(view(changes.morning.seq, { ...sameClaim, rangeEndSec: end + 24 * hour }))
    expect(periodButtons()[1]?.getAttribute('aria-pressed')).toBe('true')
    expect(pin()).toBe('0')

    secondView.rerender(view(later.seq))
    expect(pin()).toBe('3')
    expect(within(screen.getByRole('region', { name: '선택한 단면의 변경' }))
      .getByRole('button', { name: /배포 보고서/ }).getAttribute('aria-pressed')).toBe('true')
    // The selected change is of another period.
    secondView.rerender(view(changes.unknownKeeper.seq))
    expect(pin()).toBeUndefined()
  })
})
