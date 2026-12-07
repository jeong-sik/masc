// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { effect } from '@preact/signals-react'
import { html } from './html'
import { cleanup, render, render as renderWithoutAct } from '@testing-library/react'
import { createSharedTicker, type SharedTicker } from './shared-ticker'

const TICK_MS = 5_000
const HOUR_MS = 3_600_000

function setDocumentHidden(hidden: boolean): void {
  Object.defineProperty(document, 'hidden', { configurable: true, value: hidden })
  Object.defineProperty(document, 'visibilityState', {
    configurable: true,
    value: hidden ? 'hidden' : 'visible',
  })
  document.dispatchEvent(new Event('visibilitychange'))
}

function Clock({ ticker }: { readonly ticker: SharedTicker }) {
  ticker.use()
  return html`<span data-now>${ticker.signal.value}</span>`
}

describe('createSharedTicker', () => {
  beforeEach(() => {
    vi.useFakeTimers()
    vi.setSystemTime(new Date('2026-11-27T04:00:00Z'))
    setDocumentHidden(false)
  })

  afterEach(() => {
    cleanup()
    setDocumentHidden(false)
    vi.useRealTimers()
  })

  it('reads the clock when a consumer mounts after an idle stretch', () => {
    const ticker = createSharedTicker(TICK_MS)
    const first = render(html`<${Clock} ticker=${ticker} />`)
    first.unmount()

    vi.advanceTimersByTime(HOUR_MS)
    expect(Date.now() - ticker.signal.value).toBe(HOUR_MS)

    render(html`<${Clock} ticker=${ticker} />`)
    expect(ticker.signal.value).toBe(Date.now())
  })

  it('shows the current clock before the first paint after an idle stretch', async () => {
    const ticker = createSharedTicker(TICK_MS)
    const first = render(html`<${Clock} ticker=${ticker} />`)
    first.unmount()
    vi.advanceTimersByTime(HOUR_MS)

    // No `act` and no timer advance: nothing that waits for a painted frame runs.
    const host = document.createElement('div')
    document.body.append(host)
    renderWithoutAct(html`<${Clock} ticker=${ticker} />`, { container: host })
    await Promise.resolve()

    expect(host.querySelector('[data-now]')?.textContent).toBe(String(Date.now()))
    renderWithoutAct(null, { container: host })
    host.remove()
  })

  it('ticks on the interval while a consumer is mounted and stops after the last one leaves', () => {
    const ticker = createSharedTicker(TICK_MS)
    const view = render(html`<${Clock} ticker=${ticker} />`)
    const mountedAt = Date.now()

    vi.advanceTimersByTime(TICK_MS)
    expect(ticker.signal.value).toBe(mountedAt + TICK_MS)

    view.unmount()
    vi.advanceTimersByTime(TICK_MS * 3)
    expect(ticker.signal.value).toBe(mountedAt + TICK_MS)
  })

  it('pauses at 0 Hz while document.hidden and flushes multiple active tickers in one batch on resume', () => {
    const fast = createSharedTicker(1_000)
    const slow = createSharedTicker(30_000)
    const view = render(html`<${Clock} ticker=${fast} /><${Clock} ticker=${slow} />`)

    const initialNow = Date.now()
    setDocumentHidden(true)

    let effectRuns = 0
    const dispose = effect(() => {
      void fast.signal.value
      void slow.signal.value
      effectRuns += 1
    })
    expect(effectRuns).toBe(1)

    // While hidden, neither 1s nor 30s ticker fires
    vi.advanceTimersByTime(120_000)
    expect(fast.signal.value).toBe(initialNow)
    expect(slow.signal.value).toBe(initialNow)
    expect(effectRuns).toBe(1)

    // Returning to visible refreshes BOTH tickers inside a single Preact batch
    setDocumentHidden(false)
    expect(fast.signal.value).toBe(initialNow + 120_000)
    expect(slow.signal.value).toBe(initialNow + 120_000)
    expect(effectRuns).toBe(2)

    // Regular ticking resumes cleanly after visibility restore
    vi.advanceTimersByTime(1_000)
    expect(fast.signal.value).toBe(initialNow + 121_000)

    dispose()
    view.unmount()
  })

  it('does not arm interval when mounted while hidden and cleans up if unmounted before visible', () => {
    setDocumentHidden(true)
    const ticker = createSharedTicker(TICK_MS)
    const initialVal = ticker.signal.value
    const view = render(html`<${Clock} ticker=${ticker} />`)

    vi.advanceTimersByTime(TICK_MS * 4)
    expect(ticker.signal.value).toBe(initialVal)

    view.unmount()
    setDocumentHidden(false)
    // Unmounted consumer must not be refreshed or re-armed on visibility restore
    expect(ticker.signal.value).toBe(initialVal)
  })
})
