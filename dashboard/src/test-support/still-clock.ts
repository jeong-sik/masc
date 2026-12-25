import { onTestFinished, vi } from 'vitest'

/** A clock that stands still until it is told how much time passes, for what takes a press only after a moment. */
export function stillClock(): { readonly pass: (ms: number) => void } {
  let now = performance.now()
  const spy = vi.spyOn(performance, 'now').mockImplementation(() => now)
  onTestFinished(() => { spy.mockRestore() })
  return { pass: (ms) => { now += ms } }
}
