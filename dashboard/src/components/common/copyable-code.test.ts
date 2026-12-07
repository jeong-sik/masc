// @vitest-environment happy-dom
import { describe, it, expect, afterEach, vi } from 'vitest'
import { copyToClipboard } from './copyable-code'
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
})
