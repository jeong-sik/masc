// @vitest-environment jsdom

import { act, renderHook, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { sessionEpoch } from '../../core/auth'
import { rereadMountedViews } from '../../core/observer'
import { measuredTurns } from '../../test-support/keeper-prompt-turns'
import { useTurnCacheHits } from './keeper-chat-turn-cache'
import { setUpKeeperScreens } from './keeper-screens.test-fixture'
import { turnNotices } from './keeper-turn-notices.test-fixture'
import type { ChatTranscriptEntry } from './types'

const answer: ChatTranscriptEntry = {
  id: 'reply-7', role: 'assistant', content: 'finished', ts: 1_800_000_007,
  deliveryState: 'Delivered', turnRef: 'trace-one#7',
}
const older = { ...answer, id: 'reply-6', turnRef: 'trace-one#6' }
const recordsUrl = '/api/v1/keepers/albini/turn-records?keeperInputPreparation=promptCaptureId&keeperTurnEvidence=retained&limit=60'

function page(read: number, issue?: 'duplicate' | 'unverified') {
  const data = measuredTurns()
  Object.assign(data.entries[0]!.record, {
    input_tokens: 100, cache_read_input_tokens: read, cache_creation_input_tokens: 0,
    prompt_capture_id: 'a'.repeat(64), prompt_capture_issue: issue,
  })
  return new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
}

function heldResponse() {
  let resolve!: (response: Response) => void
  const pending = new Promise<Response>(done => { resolve = done })
  return { pending, resolve }
}

function mount(entries: readonly ChatTranscriptEntry[], enabled = true) {
  return renderHook((props: { entries: readonly ChatTranscriptEntry[]; enabled: boolean }) =>
    useTurnCacheHits('albini', sessionEpoch.value, props.enabled, props.entries),
  { initialProps: { entries, enabled } })
}

describe('chat cache readings', () => {
  setUpKeeperScreens()
  afterEach(() => { vi.unstubAllGlobals() })

  it('rereads corrections for an already known turn and excludes a duplicate outside the page', async () => {
    const changed = turnNotices()
    const second = heldResponse()
    const reads = vi.fn<typeof fetch>()
      .mockResolvedValueOnce(page(100))
      .mockReturnValueOnce(second.pending)
      .mockResolvedValueOnce(page(71))
      .mockResolvedValueOnce(page(0))
    vi.stubGlobal('fetch', reads)
    const { result } = mount([older, answer])
    await waitFor(() => expect(result.current(answer)?.hitPct).toBe(100))
    await changed('other')
    expect(reads).toHaveBeenCalledTimes(1)
    expect(result.current(answer)?.hitPct).toBe(100)
    await changed('albini', 'albini')
    await waitFor(() => expect(reads).toHaveBeenCalledTimes(2))
    expect(result.current(answer)).toBeNull()
    await act(async () => { second.resolve(page(100, 'duplicate')) })
    await waitFor(() => expect(result.current(older)?.hitPct).toBe(0))
    expect(result.current(answer)).toBeNull()
    await changed('albini')
    await waitFor(() => expect(reads).toHaveBeenCalledTimes(3))
    await waitFor(() => expect(result.current(answer)?.hitPct).toBe(71))
    act(() => { rereadMountedViews() })
    await waitFor(() => expect(result.current(answer)?.hitPct).toBe(0))
    expect(reads.mock.calls.map(([url]) => {
      const parsed = new URL(String(url), 'http://localhost')
      return parsed.pathname + parsed.search
    })).toEqual(Array(4).fill(recordsUrl))
  })

  it('requires a unique turn when a second retained attempt with another receipt is off the page', async () => {
    const data = measuredTurns()
    Object.assign(data.entries[0]!.record, { prompt_capture_id: 'a'.repeat(64), turn_ref_status: 'multiple' })
    vi.stubGlobal('fetch', vi.fn<typeof fetch>().mockResolvedValueOnce(
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } }),
    ))
    const { result } = mount([older, answer])
    await waitFor(() => expect(result.current(older)?.hitPct).toBe(0))
    expect(result.current(answer)).toBeNull()
  })

  it('waits for an explicit reply state, and rechecks a retry even at the same turn and time', async () => {
    const changed = turnNotices()
    const next = heldResponse()
    const reads = vi.fn<typeof fetch>().mockResolvedValueOnce(page(100)).mockReturnValueOnce(next.pending)
    vi.stubGlobal('fetch', reads)
    const { result, rerender } = mount([answer], false)
    await changed('albini')
    for (const deliveryState of [undefined, 'Queued', 'Sending', 'Confirming_delivery', 'Pending_processing', 'Streaming'] as const) {
      const pending = { ...answer, deliveryState }
      rerender({ entries: [pending], enabled: true })
      expect(result.current(pending)).toBeNull()
    }
    expect(reads).not.toHaveBeenCalled()
    rerender({ entries: [answer], enabled: true })
    await waitFor(() => expect(result.current(answer)?.hitPct).toBe(100))
    expect(result.current({ ...answer, deliveryState: 'Streaming' })).toBeNull()
    expect(result.current({ ...answer, role: 'user' })).toBeNull()
    const retry = { ...answer, id: 'retry-7' }
    rerender({ entries: [retry], enabled: true })
    await waitFor(() => expect(reads).toHaveBeenCalledTimes(2))
    expect(result.current(retry)).toBeNull()
    await act(async () => { next.resolve(page(25)) })
    await waitFor(() => expect(result.current(retry)?.hitPct).toBe(25))
    rerender({ entries: [retry], enabled: false })
    expect(result.current(retry)).toBeNull()
    await changed('albini')
    expect(reads).toHaveBeenCalledTimes(2)
  })

  it('retires a queued correction and ignores the old response when access ends', async () => {
    const changed = turnNotices()
    const first = heldResponse()
    const reads = vi.fn<typeof fetch>().mockReturnValueOnce(first.pending)
    vi.stubGlobal('fetch', reads)
    const { result, rerender } = mount([answer])
    await waitFor(() => expect(reads).toHaveBeenCalledTimes(1))
    await changed('albini')
    rerender({ entries: [answer], enabled: false })
    await act(async () => { first.resolve(page(100)) })
    await changed('albini')
    expect(reads).toHaveBeenCalledTimes(1)
    expect(result.current(answer)).toBeNull()
  })

  it('does not publish an answer that predates a correction, even if it completes first', async () => {
    const changed = turnNotices()
    const first = heldResponse()
    const second = heldResponse()
    const reads = vi.fn<typeof fetch>().mockReturnValueOnce(first.pending).mockReturnValueOnce(second.pending)
    vi.stubGlobal('fetch', reads)
    const { result } = mount([answer])
    await waitFor(() => expect(reads).toHaveBeenCalledTimes(1))
    await changed('albini')
    await act(async () => { first.resolve(page(100)) })
    await waitFor(() => expect(reads).toHaveBeenCalledTimes(2))
    expect(result.current(answer)).toBeNull()
    await act(async () => { second.resolve(page(42)) })
    await waitFor(() => expect(result.current(answer)?.hitPct).toBe(42))
  })
})
