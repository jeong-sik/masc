// @vitest-environment happy-dom
import { describe, it, expect, afterEach, vi } from 'vitest'
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { html } from '../../lib/html'
import { copyToClipboard } from './copyable-code'
import { useCopyFeedback } from './use-copy-feedback'
import { CopyIdButton } from './short-id'
import type { ExecCommandFn, HappyDomDocument } from './happy-dom-helpers.test-fixture'

const doc = document as unknown as HappyDomDocument

describe('copyToClipboard', () => {
  const realClipboard = typeof navigator !== 'undefined' ? navigator.clipboard : undefined
  const realExec: ExecCommandFn | undefined = doc.execCommand

  function setClipboard(value: { writeText: (t: string) => Promise<void> } | undefined): void {
    Object.defineProperty(globalThis.navigator, 'clipboard', {
      configurable: true,
      value,
    })
  }

  function setExec(fn: ExecCommandFn | undefined): void {
    if (fn === undefined) delete doc.execCommand
    else doc.execCommand = fn
  }

  afterEach(() => {
    cleanup()
    vi.useRealTimers()
    setClipboard(realClipboard as unknown as { writeText: (t: string) => Promise<void> } | undefined)
    setExec(realExec)
    vi.restoreAllMocks()
  })

  it('uses navigator.clipboard.writeText when available', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined)
    setClipboard({ writeText })
    expect(await copyToClipboard('echo hello')).toBe(true)
    expect(writeText).toHaveBeenCalledWith('echo hello')
  })

  it('falls back to execCommand when navigator.clipboard.writeText rejects', async () => {
    setClipboard({ writeText: vi.fn().mockRejectedValue(new Error('denied')) })
    const execFn = vi.fn<ExecCommandFn>(() => true)
    setExec(execFn)
    expect(await copyToClipboard('fallback')).toBe(true)
    expect(execFn).toHaveBeenCalledWith('copy')
  })

  it('returns false when both clipboard paths fail', async () => {
    setClipboard({ writeText: vi.fn().mockRejectedValue(new Error('denied')) })
    setExec(vi.fn<ExecCommandFn>(() => false))
    expect(await copyToClipboard('x')).toBe(false)
  })

  it('extends CopyIdButton feedback timer on repeat click and cancels post-unmount clipboard timer', async () => {
    const flushMicrotasks = async () => {
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
    }
    let deferWrite = false
    let finishWrite: (() => void) | null = null
    setClipboard({
      writeText: vi.fn(async () => {
        if (deferWrite) {
          await new Promise<void>((resolve) => { finishWrite = resolve })
        }
      }),
    })
    vi.useFakeTimers()
    const setSpy = vi.spyOn(globalThis, 'setTimeout')

    const view = render(html`<${CopyIdButton} value="id-1234567890" what="초대 ID" />`)
    const btn = view.getByRole('button')
    expect(btn.textContent?.trim()).toBe('복사')

    await act(async () => {
      fireEvent.click(btn)
      await flushMicrotasks()
    })
    expect(btn.textContent?.trim()).toBe('복사됨')

    // Second click at t=1000ms restarts the 1600ms timer so label stays until t=2600ms.
    act(() => { vi.advanceTimersByTime(1000) })
    expect(btn.textContent?.trim()).toBe('복사됨')
    await act(async () => {
      fireEvent.click(btn)
      await flushMicrotasks()
    })
    act(() => { vi.advanceTimersByTime(1000) })
    expect(btn.textContent?.trim()).toBe('복사됨')
    act(() => { vi.advanceTimersByTime(700) })
    expect(btn.textContent?.trim()).toBe('복사')
    view.unmount()

    // Unmounting while clipboard promise is pending schedules no post-unmount timer.
    deferWrite = true
    const view2 = render(html`<${CopyIdButton} value="id-9999999999" what="초대 ID" />`)
    fireEvent.click(view2.getByRole('button'))
    expect(finishWrite).not.toBeNull()
    view2.unmount()
    const setsBeforeResolve = setSpy.mock.calls.length
    await act(async () => {
      finishWrite!()
      await flushMicrotasks()
    })
    expect(setSpy.mock.calls.length).toBe(setsBeforeResolve)
  })

  it('records copy failure when recordFailure is true and passes container to execCommand fallback', async () => {
    const flushMicrotasks = async () => {
      await Promise.resolve()
      await Promise.resolve()
      await Promise.resolve()
    }
    setClipboard(undefined)
    let fallbackHost: HTMLElement | null = null
    const execFn = vi.fn<ExecCommandFn>(() => {
      fallbackHost = document.querySelector('textarea')?.parentElement ?? null
      return false
    })
    setExec(execFn)
    vi.useFakeTimers()

    const host = document.createElement('div')
    document.body.appendChild(host)
    function Harness() {
      const { feedback, copy } = useCopyFeedback({ durationMs: 1200, recordFailure: true })
      return html`
        <button type="button" onClick=${() => { void copy('default', 'secret', host) }}>
          ${feedback === null ? 'idle' : feedback.ok ? 'ok' : 'failed'}
        </button>
      `
    }
    try {
      const view = render(html`<${Harness} />`)
      const btn = view.getByRole('button')
      await act(async () => {
        fireEvent.click(btn)
        await flushMicrotasks()
      })
      expect(fallbackHost).toBe(host)
      expect(btn.textContent?.trim()).toBe('failed')
      act(() => { vi.advanceTimersByTime(1250) })
      expect(btn.textContent?.trim()).toBe('idle')
    } finally {
      host.remove()
    }
  })
})
