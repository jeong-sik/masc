import { cleanup, renderHook, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { useUnreadReceipts, type ListReach } from './connector-stretch-read'
import type { Receipt } from './external-activity'

const tail: Receipt = {
  id: 'f'.repeat(64), ts: 9000, keeper: 'studio', service: 'slack', kind: 'message', state: 'received', label: null, tenantId: null, http: null,
}
const head = { first: tail, tail, failed: false }
const loaded: readonly Receipt[] = [tail]
const reach = (from: number, until?: number, span = 12_000): ListReach => ({ from, until, span, filters: {}, counted: true })
const show = (first: ListReach) => renderHook((list: ListReach) => useUnreadReceipts(head, loaded, 'all', false, list), { initialProps: first })

describe('Counting the receipts behind the newest page', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it('leaves a refused period alone while it is shown, and asks for it again when the list comes back to it', async () => {
    const asked: string[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const { searchParams } = new URL(String(input), 'http://localhost')
      const [from, until] = [searchParams.get('from'), searchParams.get('until')]
      asked.push(`${from}-${until}`)
      return until === '6000' ? Response.json({}, { status: 400 })
        : Response.json({ schema: 'masc.external_activity.counts.v1', step: 300, from: Number(from), counts: [] })
    })
    const view = show(reach(3000, 6000))
    await waitFor(() => expect(view.result.current.refused).toBe(true))
    view.rerender(reach(3000, 6000))
    expect(view.result.current.settled).toBe(true)
    expect(asked).toEqual(['3000-6000'])

    view.rerender(reach(600, 1800))
    await waitFor(() => expect(view.result.current.unread.countedFrom).toBe(600))
    expect(view.result.current.refused).toBe(false)

    view.rerender(reach(3000, 6000))
    await waitFor(() => expect(asked).toEqual(['3000-6000', '600-1800', '3000-6000']))
    await waitFor(() => expect(view.result.current.refused).toBe(true))

    // The newest page covers this one, so nothing is counted for it.
    view.rerender(reach(9300))
    expect(view.result.current.refused).toBe(false)
    view.rerender(reach(3000, 6000))
    await waitFor(() => expect(asked).toHaveLength(4))
  })

  it('goes on with a count that still fits when the list asks for more', async () => {
    const signals: (AbortSignal | null | undefined)[] = []
    vi.stubGlobal('fetch', (_: RequestInfo | URL, init?: RequestInit) => {
      signals.push(init?.signal)
      return new Promise<Response>(() => {})
    })
    const view = show(reach(3000, undefined, 1200))
    await waitFor(() => expect(signals).toHaveLength(1))
    view.rerender(reach(600, undefined, 1200))
    await Promise.resolve()
    expect(signals).toHaveLength(1)
    expect(signals[0]?.aborted).toBe(false)
  })
})
