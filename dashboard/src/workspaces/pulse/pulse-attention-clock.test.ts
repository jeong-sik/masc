// @vitest-environment happy-dom
import { act, cleanup, render } from '@testing-library/react'
import { h } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  ATTENTION_PREVIEW_ROWS,
  AttentionClock,
  attentionRowsHidden,
  attentionRowsShown,
  attentionTimesAt,
} from './pulse-attention-clock'

const NOW = 1_800_000_000

describe('workspaces/pulse attention clock', () => {
  it('reads the age and the time to expiry from the row instants', () => {
    expect(attentionTimesAt({ sinceSec: NOW - 120, expiresAtSec: NOW + 180 }, NOW)).toEqual({ ageSec: 120, expiresInSec: 180 })
    expect(attentionTimesAt({ sinceSec: NOW - 120, expiresAtSec: NOW + 180 }, NOW + 60)).toEqual({ ageSec: 180, expiresInSec: 120 })
  })

  it('lets an expiry pass', () => {
    expect(attentionTimesAt({ sinceSec: NOW - 120, expiresAtSec: NOW + 30 }, NOW + 60).expiresInSec).toBe(-30)
  })

  it('keeps a time the row does not carry as unknown', () => {
    expect(attentionTimesAt({ sinceSec: null, expiresAtSec: null }, NOW)).toEqual({ ageSec: null, expiresInSec: null })
  })

  it('gives whole seconds from a clock and instants that carry fractions', () => {
    expect(attentionTimesAt({ sinceSec: NOW - 12.2, expiresAtSec: NOW + 30 }, NOW + 0.53)).toEqual({ ageSec: 13, expiresInSec: 29 })
  })

  it('reads a row stamped later than the clock as just begun, however old the queue is', () => {
    // The server stamped the row one second ago; this browser clock is behind it.
    expect(attentionTimesAt({ sinceSec: NOW + 4, expiresAtSec: null }, NOW).ageSec).toBe(0)
  })

  it('shows the head of the queue until it is opened, then all of it', () => {
    const rows = Array.from({ length: ATTENTION_PREVIEW_ROWS + 3 }, (_, index) => index)
    expect(attentionRowsShown(rows, false)).toEqual(rows.slice(0, ATTENTION_PREVIEW_ROWS))
    expect(attentionRowsShown(rows, true)).toBe(rows)
    expect(attentionRowsHidden(rows.length)).toBe(3)
  })

  it('hides nothing when the queue fits', () => {
    expect(attentionRowsHidden(ATTENTION_PREVIEW_ROWS)).toBe(0)
    expect(attentionRowsHidden(0)).toBe(0)
  })
})

describe('AttentionClock', () => {
  const pill = (host: Element, name: 'age' | 'expiry'): HTMLElement | null =>
    host.querySelector(`[data-testid="pulse-attn-${name}"]`)
  const text = (el: HTMLElement | null): string | undefined => el?.textContent?.trim()

  beforeEach(() => {
    vi.useFakeTimers()
    // The shared clock reads fractional seconds; the pills must not print them.
    vi.setSystemTime(NOW * 1000 + 530)
  })

  afterEach(() => {
    cleanup()
    vi.useRealTimers()
  })

  it('prints whole seconds and keeps both pills current', () => {
    const view = render(h(AttentionClock, { item: { sinceSec: NOW - 12, expiresAtSec: NOW + 30 } }))
    expect(text(pill(view.container, 'age'))).toBe('13s')
    expect(text(pill(view.container, 'expiry'))).toBe('29초 후 만료')
    expect(pill(view.container, 'expiry')?.dataset.tone).toBe('warn')

    act(() => {
      vi.advanceTimersByTime(60_000)
    })
    expect(text(pill(view.container, 'age'))).toBe('1m')
    expect(text(pill(view.container, 'expiry'))).toBe('만료 시각 지남')
    expect(pill(view.container, 'expiry')?.dataset.tone).toBe('bad')
  })

  it('draws no expiry for a row with no timeout and says the age is unknown without a start', () => {
    const view = render(h(AttentionClock, { item: { sinceSec: null, expiresAtSec: null } }))
    expect(text(pill(view.container, 'age'))).toBe('없음')
    expect(pill(view.container, 'expiry')).toBeNull()
  })
})
