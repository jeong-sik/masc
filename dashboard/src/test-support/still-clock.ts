import { onTestFinished, vi } from 'vitest'

/** A clock that stands still until it is told how much time passes, for what takes a press only after a moment. */
export function stillClock(): { readonly pass: (ms: number) => void } {
  // A whole number: with a fraction, 500 ms added across a power of two can come out as 499.999.
  let now = Math.ceil(performance.now())
  const spy = vi.spyOn(performance, 'now').mockImplementation(() => now)
  onTestFinished(() => { spy.mockRestore() })
  return { pass: (ms) => { now += ms } }
}
