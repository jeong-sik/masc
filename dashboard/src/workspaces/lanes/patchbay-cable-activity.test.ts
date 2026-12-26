// @vitest-environment happy-dom
import { act, cleanup, renderHook } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cablesWithActivity, recordSavedPatch, useCableActivity } from './patchbay-cable-activity'
import { createEmptyPatch, formatCableWorkKo, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'
import { PULSE_HOP_DURATION_MS, traceCablePulse, type SignalWave } from './patchbay-signal-flow'

const direct: PatchbayCable = {
  id: 'work.git', fromJack: 'addon:ops/source.out.git_watch', toJack: 'keeper:a.in.inbox',
  wake: 'NOW', whenFilter: 'any', excludeActor: false, gate: null, lastFiredAt: null,
}
const wildcard = { ...direct, id: 'work_git', fromJack: 'addon:ops/source.out.all', toJack: 'keeper:b.in.inbox' }
const next = { ...direct, id: 'reply', fromJack: 'keeper:a.out.turn_closed', toJack: 'keeper:c.in.inbox' }
const saved = (...cables: PatchbayCable[]): PatchbayPatch => ({ ...createEmptyPatch('live'), enabled: true, cables })

function watch(initial: PatchbayPatch) {
  interface View {
    patch: PatchbayPatch | null
    visible?: readonly PatchbayCable[]
    epoch?: number
    preview?: SignalWave
  }
  const { rerender, result, unmount } = renderHook<ReturnType<typeof useCableActivity>, View>(
    ({ patch, visible, epoch, preview }: View) => useCableActivity(
      patch, visible ?? patch?.cables ?? [], epoch ?? 0, preview ?? null,
    ),
    { initialProps: { patch: initial } },
  )
  return { read: (view: View) => rerender(view), activity: () => result.current, unmount }
}

describe('a cable at work', () => {
  it('names each Keeper whose running turn took its row, and for how long', () => {
    expect(formatCableWorkKo({}, 1_000)).toBeNull()
    expect(formatCableWorkKo({ turns: [] }, 1_000)).toBeNull()
    expect(formatCableWorkKo({ turns: null }, 1_000)).toBeNull()
    expect(formatCableWorkKo({
      turns: [{ keeperName: 'builder', startedAt: 1_000 - 12 * 60 }, { keeperName: 'reviewer', startedAt: 1_002 }],
    }, 1_000)).toBe('지금 작업 중: builder(12분째), reviewer(0초째)')
  })

  it('takes the turns from the read of the same route', () => {
    const turns = [{ keeperName: 'a', startedAt: 10 }]
    const rerouted = { ...direct, toJack: 'keeper:b.in.inbox' }
    expect(cablesWithActivity([{ ...direct, turns }], [{ ...direct, turns: [] }])[0]?.turns).toEqual([])
    expect(cablesWithActivity([direct], [{ ...direct, turns }])[0]?.turns).toEqual(turns)
    expect(cablesWithActivity([{ ...rerouted, turns }], [{ ...direct, turns }])[0]?.turns).toBeUndefined()
  })
})

describe('observed Patchbay activity', () => {
  beforeEach(() => { vi.useFakeTimers() })
  afterEach(() => { cleanup(); vi.useRealTimers() })

  it('tracks concurrent dispatches independently and never infers the wildcard or a Keeper response', () => {
    const { read, activity } = watch(saved(direct, wildcard, next))
    expect(activity().byCable.size).toBe(0)
    const first = { ...direct, lastFiredAt: 0 }
    read({ patch: saved(first, wildcard, next) })
    expect([...activity().observedIds]).toEqual([direct.id])
    expect([...activity().reachedModules]).toEqual(['addon:ops/source', 'keeper:a'])
    const key = activity().byCable.get(direct.id)?.[0]?.key
    act(() => { vi.advanceTimersByTime(PULSE_HOP_DURATION_MS / 2) })
    const all = { ...wildcard, lastFiredAt: 1 }
    read({ patch: saved({ ...first }, all, next) })
    expect(activity().byCable.get(direct.id)?.[0]?.key).toBe(key)
    expect(activity().observedIds).toEqual(new Set([direct.id, wildcard.id]))
    act(() => { vi.advanceTimersByTime(PULSE_HOP_DURATION_MS / 2) })
    expect([...activity().observedIds]).toEqual([wildcard.id])
    read({ patch: saved({ ...first, lastFiredAt: 2 }, { ...all, lastFiredAt: 2 }, next) })
    expect(activity().observedIds).toEqual(new Set([direct.id, wildcard.id]))
    act(() => { vi.advanceTimersByTime(PULSE_HOP_DURATION_MS) })
    expect(activity().byCable.size).toBe(0)
  })

  it('keeps a replacement packet intact until its own animation expires', () => {
    const { read, activity } = watch(saved(direct))
    read({ patch: saved({ ...direct, lastFiredAt: 1 }) })
    act(() => { vi.advanceTimersByTime(PULSE_HOP_DURATION_MS / 2) })
    read({ patch: saved({ ...direct, lastFiredAt: 2 }) })
    const replacement = activity().byCable.get(direct.id)
    expect(replacement?.[0]?.kind).toBe('observed')
    act(() => { vi.advanceTimersByTime(PULSE_HOP_DURATION_MS / 2) })
    expect(activity().byCable.get(direct.id)).toBe(replacement)
    act(() => { vi.advanceTimersByTime(PULSE_HOP_DURATION_MS / 2) })
    expect(activity().byCable.size).toBe(0)
  })

  it('observes tied dispatches, without painting a missed delivery, a newest delivery that moved back or a quiet period', () => {
    const { read, activity, unmount } = watch(saved(direct))
    const missed = { ...direct, undelivered: [{ reason: 'keeper_absent' as const, lastAt: 11 }] }
    read({ patch: saved(missed) })
    expect(activity().byCable.size).toBe(0)
    const keys = new Set<string>()
    for (const [at, subject] of [[12, 'k'], [12, 'q']] as const) {
      const patch = saved({ ...direct, lastFiredAt: at, lastSubjectKey: subject })
      read({ patch })
      const pulse = activity().byCable.get(direct.id)?.[0]
      expect(pulse?.kind).toBe('observed')
      keys.add(pulse!.key)
    }
    expect(keys.size).toBe(2)
    act(() => { vi.advanceTimersByTime(PULSE_HOP_DURATION_MS) })
    for (const [at, subject] of [[12, 'k'], [10, 'q']] as const) {
      read({ patch: saved({ ...direct, lastFiredAt: at, lastSubjectKey: subject }) })
      expect(activity().byCable.size).toBe(0)
    }
    unmount()
    expect(vi.getTimerCount()).toBe(0)
  })

  it('seeds on new routes and clears on rewiring, hidden routes, switches, disabled patches and invalid reads', () => {
    const first = { ...direct, lastFiredAt: 1 }
    const { read, activity } = watch(saved(first))
    const advanced = saved({ ...first, lastFiredAt: 2 })
    for (const view of [
      { patch: advanced, visible: [{ ...first, gate: 'group_has_idle:operators' }] },
      { patch: advanced, visible: [{ ...first, toJack: 'keeper:b.in.inbox' }] },
      { patch: advanced, visible: [] },
      { patch: { ...advanced, id: 'other' } },
      { patch: { ...advanced, enabled: false } },
      { patch: advanced, epoch: 1 },
      { patch: null },
      { patch: saved() },
    ]) {
      read({ patch: advanced })
      expect(activity().observedIds.has(first.id)).toBe(true)
      read(view)
      expect(activity().byCable.size).toBe(0)
      read({ patch: saved(first) })
      expect(activity().byCable.size).toBe(0)
    }
    read({ patch: saved({ ...direct, lastFiredAt: NaN }) })
    expect(activity().byCable.size).toBe(0)
  })

  it('preserves a newer snapshot through a late save, without mutating the draft or carrying history onto a new target', () => {
    const stale = { ...direct, lastFiredAt: 1, undelivered: null }
    const latest = {
      ...direct, lastFiredAt: 2, lastSubjectKey: 'key', undelivered: [], waiting: { rowCount: 1, oldestAt: 2 },
    }
    const draft = saved(stale)
    const stored = saved(latest)
    expect(cablesWithActivity(draft.cables, stored.cables)).toEqual([latest])
    expect(draft.cables).toEqual([stale])
    const { read, activity } = watch(stored)
    const receipt = { ...draft, name: 'renamed' }
    const updated = recordSavedPatch([stored], receipt)[0]!
    expect(updated.name).toBe('renamed')
    expect(updated.cables).toEqual([latest])
    read({ patch: updated })
    expect(activity().byCable.size).toBe(0)
    read({ patch: stored })
    expect(activity().byCable.size).toBe(0)
    const changed = { ...stale, toJack: 'keeper:b.in.inbox' }
    const rewire = recordSavedPatch([stored], saved(changed))[0]!
    expect(rewire.cables[0]).toMatchObject({ lastFiredAt: null, lastSubjectKey: null, undelivered: undefined })
    read({ patch: rewire })
    expect(activity().byCable.size).toBe(0)
  })

  it('keeps simulated downstream hops separate when an actual input arrives during preview', () => {
    const patch = saved(direct, next)
    const { read, activity } = watch(patch)
    const preview = traceCablePulse(direct.id, patch.cables, [])
    read({ patch, preview })
    expect(activity().observedIds.size).toBe(0)
    expect(activity().byCable.get(next.id)?.[0]?.kind).toBe('preview')
    const after = saved({ ...direct, lastFiredAt: 1 }, next)
    read({ patch: after, preview })
    expect(activity().byCable.get(direct.id)?.map((packet) => packet.kind)).toEqual(['observed', 'preview'])
    expect(activity().byCable.get(next.id)?.[0]?.kind).toBe('preview')
    const key = activity().byCable.get(direct.id)?.[1]?.key
    act(() => { vi.advanceTimersByTime(PULSE_HOP_DURATION_MS) })
    expect(activity().byCable.get(direct.id)?.[0]?.key).toBe(key)
    read({ patch: after })
    expect(activity().byCable.size).toBe(0)
    expect(activity().reachedModules.has('keeper:c')).toBe(false)
  })
})
