// @vitest-environment happy-dom
import { act, cleanup, render } from '@testing-library/react'
import { axe } from 'jest-axe'
import { expect, it, vi } from 'vitest'
import { h } from '../../lib/html'
import { TimeAgo } from './time-ago'

const instant = '2026-04-18T00:00:00.000Z'
const milliseconds = Date.parse(instant)

function renderTimes() {
  return render(h('p', null,
    h(TimeAgo, { timestamp: milliseconds / 1000 }),
    h(TimeAgo, { timestamp: milliseconds, mode: 'absolute' }),
    h(TimeAgo, { timestamp: instant, mode: 'both' }),
  ))
}

it('offers the same machine-readable instant for seconds, milliseconds and ISO input', async () => {
  const view = renderTimes()
  for (const time of view.getAllByRole('time')) {
    expect(time.getAttribute('datetime')).toBe(instant)
  }
  expect(await axe(view.container)).toHaveNoViolations()
})

it('refreshes the relative time and accessible label while the event time stays fixed', async () => {
  vi.useFakeTimers()
  vi.setSystemTime(milliseconds)
  try {
    const view = renderTimes()
    const read = () => {
      const [relative, absolute, both] = view.getAllByRole('time')
      if (!relative || !absolute || !both) throw new Error('A time display mode is missing')
      return { relative: relative.textContent, absolute: absolute.textContent, both: both.textContent }
    }
    const before = read()
    const fiveMinutes = 5 * 60_000
    await act(async () => { await vi.advanceTimersByTimeAsync(fiveMinutes) })
    const after = read()
    expect(before.relative).toBeTruthy()
    expect(after.relative).toBeTruthy()
    expect(after.relative).not.toBe(before.relative)
    expect(after.absolute).toBeTruthy()
    expect(after.absolute).toBe(before.absolute)
    expect(after.both).toContain(after.relative)
    expect(after.both).toContain(after.absolute)
    for (const time of view.getAllByRole('time')) {
      expect(time.getAttribute('datetime')).toBe(instant)
      expect(time.title).toContain(after.relative)
      expect(time.title).toContain(after.absolute)
      expect(time.getAttribute('aria-label')).toBe(time.title)
    }
  } finally {
    cleanup()
    vi.useRealTimers()
  }
})

it.each(['not-a-date', Number.NaN, Number.POSITIVE_INFINITY])('omits the machine time for invalid input %s', timestamp => {
  const view = render(h(TimeAgo, { timestamp }))
  const time = view.getByRole('time')
  expect(time.hasAttribute('datetime')).toBe(false)
  expect(time.textContent).toBeTruthy()
  expect(time.textContent).not.toContain(String(timestamp))
})
