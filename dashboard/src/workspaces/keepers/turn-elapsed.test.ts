import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, render } from '@testing-library/react'
import { observedValue } from '../../core/resource-cache'
import { h } from '../../lib/html'
import { KeeperTurnElapsed, keeperTurnsObservation } from './turn-elapsed'

describe('keeperTurnsObservation', () => {
  it('says whether a turn event has asked for the rows again since they were read', () => {
    expect(keeperTurnsObservation(observedValue({}, 1_000, true))).toEqual({ observedAt: 1_000, stale: true })
    expect(keeperTurnsObservation(observedValue({}, 1_000, false))).toEqual({ observedAt: 1_000, stale: false })
  })

  it('has no time to show without a value', () => {
    expect(keeperTurnsObservation({ kind: 'loading' })).toBeNull()
  })
})

describe('KeeperTurnElapsed', () => {
  afterEach(() => {
    vi.useRealTimers()
  })

  it('counts only while live, and holds the time it showed when it stops instead of going back to the read', () => {
    vi.useFakeTimers()
    const startedAt = 1_000_000
    const readAt = startedAt + 10_000
    vi.setSystemTime(startedAt + 20_000)
    const timer = (observedAt: number, live: boolean) => h(KeeperTurnElapsed, { startedAt, observedAt, live })
    const view = render(timer(readAt, true))
    const shown = () => view.container.textContent
    expect(shown()).toBe('20s')

    act(() => {
      vi.advanceTimersByTime(5_000)
    })
    view.rerender(timer(readAt, true))
    expect(shown()).toBe('25s')

    // A turn event asked for the rows again: the clock stops where it stood, not at the read 15s earlier.
    view.rerender(timer(readAt, false))
    expect(shown()).toBe('25s')
    act(() => {
      vi.advanceTimersByTime(30_000)
    })
    view.rerender(timer(readAt, false))
    expect(shown()).toBe('25s')

    // The re-read answered and the turn still runs: the clock counts on from now.
    view.rerender(timer(startedAt + 55_000, true))
    expect(shown()).toBe('55s')
    view.unmount()
  })

  it('drawn stopped, shows the time at the read', () => {
    vi.useFakeTimers()
    vi.setSystemTime(1_000_000 + 90_000)
    const view = render(h(KeeperTurnElapsed, { startedAt: 1_000_000, observedAt: 1_000_000 + 12_000, live: false }))
    expect(view.container.textContent).toBe('12s')
    view.unmount()
  })
})
