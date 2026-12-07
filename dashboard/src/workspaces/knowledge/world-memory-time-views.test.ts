import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it, vi } from 'vitest'
import type { WorldMemoryChronicleEvent, WorldMemoryChronology } from './world-memory-chronology-model'
import { WorldMemoryKeeperLanes, WorldMemoryTimeSlices, type WorldMemoryKeeperLanePosition, type WorldMemoryTimeSlicePosition } from './world-memory-time-views'

const from = Date.parse('2026-11-25T00:00:00Z') / 1000
const hour = 3600
const end = from + 24 * hour

function change(
  key: string,
  title: string,
  timestampSec: number | null,
  authorKeeper: string | null,
  currentClaimId: string | null,
): WorldMemoryChronicleEvent {
  return {
    key, kind: 'updated', timestampSec, authorKeeper, currentClaimId,
    claimLabel: title, previousClaimText: null, summary: null, seq: null, factId: null, category: null,
  }
}

const changes = {
  morning: change('morning', '검증 근거', from + 5 * hour, 'record-keeper', 'evidence'),
  near: change('near', '검증 절차', from + 5 * hour + 4, 'record-keeper', 'procedure'),
  latest: change('latest', '배포 보고서', end, 'record-keeper', 'deploy'),
  unknownKeeper: change('unknown-keeper', '작성자 미상 기록', from + hour, null, null),
  unknownTime: change('unknown-time', '과거 기록', null, 'record-keeper', null),
}
const chronology: WorldMemoryChronology = {
  rangeStartSec: from,
  rangeEndSec: end,
  events: [changes.latest, changes.near, changes.morning, changes.unknownKeeper, changes.unknownTime],
}

afterEach(cleanup)

describe('World Memory time views', () => {
  it('opens the actual changes behind a crowded dot and exposes actor and time unknown independently', () => {
    const select = vi.fn()
    render(html`<${WorldMemoryKeeperLanes} chronology=${chronology} window="24h"
      selectedEventKey=${null} selectedClaimId=${null} onSelectEvent=${select} />`)

    const lanes = screen.getByRole('region', { name: 'Keeper와 변경 시각' })
    expect(within(lanes).getByText('Keeper 미상')).toBeTruthy()
    const group = within(lanes).getByRole('button', { name: 'record-keeper, 인접 변경 2건' })
    fireEvent.click(group)
    expect(group.getAttribute('aria-pressed')).toBe('true')
    const evidence = screen.getByRole('region', { name: 'record-keeper 변경 기록' })
    expect(within(evidence).queryByText('배포 보고서')).toBeNull()
    fireEvent.click(within(evidence).getByRole('button', { name: /검증 근거/ }))
    expect(select).toHaveBeenCalledWith(changes.morning)

    const undated = screen.getByRole('region', { name: '시각 미상' })
    fireEvent.click(within(undated).getByRole('button', { name: /과거 기록/ }))
    expect(select).toHaveBeenLastCalledWith(changes.unknownTime)
    expect(undated.querySelector('time')).toBeNull()
  })

  it('reveals a selected Keeper from a later lane page when opening the view', () => {
    const events = Array.from({ length: 13 }, (_, index) => {
      const keeper = `keeper-${String(index).padStart(2, '0')}`
      return change(keeper, `변경 ${index}`, from, keeper, keeper)
    })
    render(html`<${WorldMemoryKeeperLanes} chronology=${{ ...chronology, events }} window="24h"
      selectedEventKey=${null} selectedClaimId="keeper-12" onSelectEvent=${vi.fn()} />`)

    const lanes = screen.getByRole('region', { name: 'Keeper와 변경 시각' })
    expect(within(lanes).getByText('keeper-12')).toBeTruthy()
    expect(within(lanes).queryByText('keeper-00')).toBeNull()
    const evidence = screen.getByRole('region', { name: 'keeper-12 변경 기록' })
    expect(within(evidence).getByRole('button', { name: /변경 12/ }).getAttribute('aria-pressed')).toBe('true')
  })

  it('reopens the manually browsed Keeper page and exact group after using another time view', () => {
    const position = { current: {} as WorldMemoryKeeperLanePosition }
    const otherKeepers = Array.from({ length: 12 }, (_, index) => {
      const keeper = `keeper-${String(index).padStart(2, '0')}`
      return change(keeper, `변경 ${index}`, from, keeper, keeper)
    })
    const events = [changes.latest, changes.near, changes.morning].map((event) => ({ ...event, authorKeeper: 'keeper-12' }))
    const data = { ...chronology, events: [...events, ...otherKeepers] }
    const select = vi.fn()
    const view = (claimId: string, window: '24h' | '7d' = '24h') => html`<${WorldMemoryKeeperLanes}
      chronology=${data} window=${window} selectedEventKey=${null} selectedClaimId=${claimId}
      position=${position} onSelectEvent=${select} />`
    const lanes = () => screen.getByRole('region', { name: 'Keeper와 변경 시각' })
    const group = () => within(lanes()).getByRole('button', { name: 'keeper-12, 인접 변경 2건' })
    const evidence = () => screen.getByRole('region', { name: 'keeper-12 변경 기록' })

    const rendered = render(view('keeper-00'))
    const pages = screen.getByRole('navigation', { name: 'Keeper 레인 페이지' })
    fireEvent.click(within(pages).getByRole('button', { name: '다음' }))
    fireEvent.click(group())
    rendered.rerender(html`<${WorldMemoryTimeSlices} chronology=${data} window="24h"
      selectedEventKey=${null} selectedClaimId="keeper-00" onSelectEvent=${select} />`)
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
    const otherKeepers = Array.from({ length: 24 }, (_, index) => {
      const keeper = `keeper-${String(index).padStart(2, '0')}`
      return change(keeper, `변경 ${index}`, from, keeper, keeper)
    })
    const first = { ...changes.near, key: 'updated:seq:2', seq: 2, authorKeeper: 'keeper-23' }
    const second = { ...changes.morning, key: 'updated:seq:1', seq: 1, authorKeeper: 'keeper-23' }
    const data = { ...chronology, events: [first, second, ...otherKeepers] }
    const refreshed = {
      ...chronology,
      events: [{ ...first }, { ...second, claimLabel: '보강된 근거' }, ...otherKeepers,
        change('new-keeper', '새 Keeper 변경', from, 'keeper-11a', 'new-keeper')],
    }
    const changed = {
      ...refreshed,
      events: [{ ...first }, { ...second, key: 'updated:seq:3', seq: 3 }, ...refreshed.events.slice(2)],
    }
    const select = vi.fn()
    const view = (snapshot: WorldMemoryChronology) => html`<${WorldMemoryKeeperLanes}
      chronology=${snapshot} window="24h" selectedEventKey=${null} selectedClaimId="keeper-00"
      position=${position} onSelectEvent=${select} />`
    const slices = (snapshot: WorldMemoryChronology) => html`<${WorldMemoryTimeSlices}
      chronology=${snapshot} window="24h" selectedEventKey=${null} selectedClaimId="keeper-00"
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

  it('does not restore a remembered group from an unrelated history snapshot with reused row keys', () => {
    const position = { current: {} as WorldMemoryKeeperLanePosition }
    const first = { ...changes.near, key: 'updated:row:0', authorKeeper: 'z-original' }
    const second = { ...changes.morning, key: 'updated:row:1', authorKeeper: 'z-original' }
    const control = change('updated:row:2', '독립 변경', from, 'a-control', null)
    const view = (events: readonly WorldMemoryChronicleEvent[]) => html`<${WorldMemoryKeeperLanes}
      chronology=${{ ...chronology, events }} window="24h" selectedEventKey=${null} selectedClaimId=${null}
      position=${position} onSelectEvent=${vi.fn()} />`
    const group = () => screen.getByRole('button', { name: 'z-original, 인접 변경 2건' })

    const rendered = render(view([first, second, control]))
    fireEvent.click(group())
    expect(group().getAttribute('aria-pressed')).toBe('true')
    rendered.rerender(html`<div />`)
    rendered.rerender(view([{ ...first, claimLabel: '새 기록 1' }, { ...second, claimLabel: '새 기록 2' }, control]))

    expect(group().getAttribute('aria-pressed')).toBe('false')
    expect(screen.getByRole('region', { name: 'a-control 변경 기록' })).toBeTruthy()
    expect(screen.queryByRole('region', { name: 'z-original 변경 기록' })).toBeNull()
  })

  it('restores the exact later-page Keeper group after refreshed history and keeps that page when choosing another group', () => {
    const position = { current: {} as WorldMemoryKeeperLanePosition }
    const otherKeepers = Array.from({ length: 12 }, (_, index) => {
      const keeper = `keeper-${String(index).padStart(2, '0')}`
      return change(keeper, `변경 ${index}`, from, keeper, keeper)
    })
    const groupEvents = [
      changes.latest,
      { ...changes.latest, timestampSec: end - 4, claimLabel: '배포 준비' },
      changes.near,
      changes.morning,
    ].map((event, index) => ({ ...event, key: `updated:seq:${4 - index}`, seq: 4 - index, authorKeeper: 'keeper-12' }))
    const events = [...groupEvents, ...otherKeepers]
    const view = (events: readonly WorldMemoryChronicleEvent[]) => html`<${WorldMemoryKeeperLanes}
      chronology=${{ ...chronology, events }} window="24h" selectedEventKey=${null} selectedClaimId=${null}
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

  it('clears an opened group and returns focus to the lane when refreshed history reuses row keys', () => {
    const control = change('updated:row:2', '독립 변경', from, 'a-control', null)
    const first = { ...changes.near, key: 'updated:row:0', authorKeeper: 'z-original' }
    const second = { ...changes.morning, key: 'updated:row:1', authorKeeper: 'z-original' }
    const view = (events: readonly WorldMemoryChronicleEvent[]) => html`<${WorldMemoryKeeperLanes}
      chronology=${{ ...chronology, events }} window="24h" selectedEventKey=${null} selectedClaimId=${null}
      onSelectEvent=${vi.fn()} />`
    const laneRegion = () => screen.getByRole('region', { name: 'Keeper와 변경 시각' })

    const rendered = render(view([first, second, control]))
    const original = within(laneRegion()).getByRole('button', { name: 'z-original, 인접 변경 2건' })
    original.focus()
    fireEvent.click(original)
    expect(original.getAttribute('aria-pressed')).toBe('true')
    expect(screen.getByRole('region', { name: 'z-original 변경 기록' })).toBeTruthy()

    rendered.rerender(view([
      { ...first, timestampSec: end, claimLabel: '새 기록 1' },
      { ...second, timestampSec: end - 1, claimLabel: '새 기록 2' },
      control,
    ]))
    const replacement = within(laneRegion()).getByRole('button', { name: 'z-original, 인접 변경 2건' })
    expect(replacement.getAttribute('aria-pressed')).toBe('false')
    expect(document.activeElement).toBe(laneRegion())
    expect(screen.getByRole('region', { name: 'a-control 변경 기록' })).toBeTruthy()
    expect(screen.queryByRole('region', { name: 'z-original 변경 기록' })).toBeNull()
    fireEvent.click(replacement)
    expect(replacement.getAttribute('aria-pressed')).toBe('true')
    expect(screen.getByRole('region', { name: 'z-original 변경 기록' })).toBeTruthy()
  })

  it('keeps an opened group across refresh while the same stored revisions belong to it', () => {
    const first = { ...changes.near, key: 'updated:seq:2', seq: 2 }
    const second = { ...changes.morning, key: 'updated:seq:1', seq: 1 }
    const view = (events: readonly WorldMemoryChronicleEvent[]) => html`<${WorldMemoryKeeperLanes}
      chronology=${{ ...chronology, events }} window="24h" selectedEventKey=${null} selectedClaimId=${null}
      onSelectEvent=${vi.fn()} />`
    const group = (count: number) => screen.getByRole('button', { name: `record-keeper, 인접 변경 ${count}건` })
    const rendered = render(view([first, second]))
    group(2).focus()
    fireEvent.click(group(2))

    rendered.rerender(view([{ ...first }, { ...second, claimLabel: '보강된 근거' }]))
    expect(group(2).getAttribute('aria-pressed')).toBe('true')
    expect(document.activeElement).toBe(group(2))
    expect(screen.getByText('보강된 근거')).toBeTruthy()

    const third = { ...changes.morning, key: 'updated:seq:3', seq: 3, timestampSec: from + 5 * hour - 1 }
    rendered.rerender(view([{ ...first }, { ...second }, third]))
    expect(group(3).getAttribute('aria-pressed')).toBe('false')
  })

  it('opens the slice containing the selected claim and includes the exact end of the requested range', () => {
    const select = vi.fn()
    render(html`<${WorldMemoryTimeSlices} chronology=${chronology} window="24h"
      selectedEventKey=${null} selectedClaimId="evidence" onSelectEvent=${select} />`)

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

    const undated = screen.getByRole('region', { name: '시각 미상' })
    expect(within(undated).getByRole('button', { name: /과거 기록/ })).toBeTruthy()
  })

  it('restores a browsed slice without moving the selected recorded revision', () => {
    const later = { ...changes.latest, currentClaimId: changes.morning.currentClaimId }
    const sameClaim = { ...chronology, events: [later, changes.morning, changes.unknownTime] }
    const position = { current: {} as WorldMemoryTimeSlicePosition }
    const select = vi.fn()
    const view = (selectedEventKey: string, data = sameClaim) => html`<${WorldMemoryTimeSlices}
      chronology=${data} window="24h" selectedEventKey=${selectedEventKey}
      selectedClaimId=${changes.morning.currentClaimId} position=${position} onSelectEvent=${select} />`
    const periodButtons = () => within(screen.getByRole('group', { name: '단면 시간 구간' })).getAllByRole('button')
    const pin = () => document.querySelector('.wt-slice-pin')?.getAttribute('data-slice-index')

    const firstView = render(view(changes.morning.key))
    expect(pin()).toBe('0')
    fireEvent.click(periodButtons().at(-1)!)
    expect(pin()).toBe('0')
    firstView.unmount()
    const secondView = render(view(changes.morning.key))
    expect(periodButtons().at(-1)?.getAttribute('aria-pressed')).toBe('true')
    expect(pin()).toBe('0')

    fireEvent.click(periodButtons()[2]!)
    secondView.rerender(view(changes.morning.key, { ...sameClaim, rangeEndSec: end + 24 * hour }))
    expect(periodButtons()[1]?.getAttribute('aria-pressed')).toBe('true')
    expect(pin()).toBe('0')

    secondView.rerender(view(later.key))
    expect(pin()).toBe('3')
    expect(within(screen.getByRole('region', { name: '선택한 단면의 변경' }))
      .getByRole('button', { name: /배포 보고서/ }).getAttribute('aria-pressed')).toBe('true')
    secondView.rerender(view(changes.unknownTime.key))
    expect(pin()).toBeUndefined()
  })
})
