import { html } from 'htm/preact'
import { fireEvent, render, waitFor, within } from '@testing-library/preact'
import { afterEach, describe, expect, it, vi } from 'vitest'
import type { AutomaticMemoryDigest, ProviderInputPart, ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { KeeperInputPartContent } from './keeper-input-part-content'
import { KeeperProviderInputParts } from './keeper-provider-input-parts'
import { KeeperAutomaticMemoryFormation } from './keeper-reply-memory-formation'

const firstSeen = '2026-12-01T08:20:14Z'
const lastSeen = '2026-12-03T12:34:56Z'
const revisedAt = '2026-12-02T11:00:08Z'
const mergedAt = '2026-12-03T12:34:50Z'
const factVersion = 'sha256:' + 'a'.repeat(64)
const memoryId = 'sha256:' + 'f'.repeat(64)
const retrievalId = '019abc01-e34a-7500-b8d9-94de1ca1c79a'
const capturedReply = { keeper: 'test-keeper', turnRef: 'trace#48' }

function currentMemory(overrides: Record<string, unknown> = {}) {
  return {
    store: 'current_memory_snapshot',
    text: '정정한 공차는 9121µs입니다.',
    memory_id: memoryId,
    first_seen: firstSeen,
    last_seen: lastSeen,
    fact_version: factVersion,
    ...overrides,
  }
}

function capturedSearch(matches: readonly unknown[], receipt?: string, contentMatches: readonly unknown[] | null = matches) {
  const payload = { query: '공차', source: 'all', matches, retrieval_id: receipt }
  const text = JSON.stringify({
    role: 'tool',
    content_blocks: [{
      type: 'tool_result',
      ...(contentMatches === null ? {} : { content: JSON.stringify({ ...payload, matches: contentMatches }) }),
      tool_result_json: payload,
    }],
  })
  const part: ProviderInputPart = {
    kind: 'message', role: 'tool', index: 4, bytes: new TextEncoder().encode(text).length, sha256: 'b'.repeat(64),
  }
  return { part, text }
}

function formationResponse(overrides: Record<string, unknown> = {}) {
  return Response.json({
    schema: 'masc.reply-memory-formation.v1',
    retrieval_id: retrievalId,
    memory_id: memoryId,
    fact_version: factVersion,
    status: 'complete',
    events: [
      { kind: 'confirmed', at_unix: Date.parse(lastSeen) / 1000, turn_refs: [] },
      { kind: 'recorded', at_unix: Date.parse(firstSeen) / 1000, turn_refs: ['trace#31'] },
      { kind: 'merged', at_unix: Date.parse(mergedAt) / 1000, turn_refs: [] },
      { kind: 'revised', at_unix: Date.parse(revisedAt) / 1000, turn_refs: [] },
    ],
    ...overrides,
  })
}

const automaticDigest: AutomaticMemoryDigest = {
  partIndex: 1,
  snapshotRevision: 17,
  facts: [
    { memoryId, factVersion },
    { memoryId: 'sha256:' + 'c'.repeat(64), factVersion: 'sha256:' + 'd'.repeat(64) },
  ],
}
const automaticClaim = '캡처 당시 공차는 9121µs였습니다.'

function automaticFormationPayload() {
  return {
    schema: 'masc.reply-automatic-memory-formation.v1',
    turn_ref: capturedReply.turnRef,
    part_index: automaticDigest.partIndex,
    snapshot_revision: automaticDigest.snapshotRevision,
    facts: automaticDigest.facts.map((fact, index) => ({
      memory_id: fact.memoryId,
      fact_version: fact.factVersion,
      claim: index === 0 ? automaticClaim : null,
      status: index === 0 ? 'partial' : 'unavailable',
      events: index === 0 ? [{ kind: 'revised', at_unix: Date.parse(revisedAt) / 1000, turn_refs: ['trace#31'] }] : [],
    })),
  }
}

afterEach(() => vi.unstubAllGlobals())

describe('captured memory input evidence', () => {
  it('reads dates and versions from each captured row and keeps mixed results and the exact original', () => {
    const capture = capturedSearch([
      currentMemory(),
      {
        store: 'source_bound_current_memory', text: '관측 파일의 표본 기록', source_sha256: 'source-hash',
        fact_version: factVersion,
      },
      { source: 'history', text: '앞선 대화의 공차 문의' },
      { kind: 'unrecognized', payload: '여전히 확인 가능한 기록' },
    ])
    const view = render(html`<${KeeperInputPartContent} part=${capture.part} text=${capture.text} />`)
    const [current, source, history, unknown] = view.getAllByRole('listitem')

    expect(within(current!).getByText('정정한 공차는 9121µs입니다.')).toBeTruthy()
    expect(within(current!).getByText('처음 기록').nextElementSibling?.querySelector('time')?.getAttribute('datetime')).toBe(firstSeen)
    expect(within(current!).getByText('마지막 확인').nextElementSibling?.querySelector('time')?.getAttribute('datetime')).toBe(lastSeen)
    const reference = within(current!).getByText('기억 참조').closest('details')
    expect(reference?.open).toBe(false)
    reference!.open = true
    expect(within(reference!).getByText(factVersion)).toBeTruthy()
    expect(within(reference!).getByText(memoryId)).toBeTruthy()

    expect(within(source!).getByText('관측 파일의 표본 기록')).toBeTruthy()
    expect(within(source!).queryByText(factVersion)).toBeNull()
    expect(within(history!).getByText('앞선 대화의 공차 문의')).toBeTruthy()
    expect(within(unknown!).getByText(/여전히 확인 가능한 기록/)).toBeTruthy()
    expect(view.getByText('캡처 원문').nextElementSibling?.textContent).toBe(capture.text)
  })

  it('shows the selected observation and leaves an absent or malformed version unrecorded', () => {
    const newer = capturedSearch([currentMemory()])
    const earlier = capturedSearch([currentMemory({
      memory_id: 'sha256:' + '0'.repeat(64),
      last_seen: firstSeen,
      fact_version: 'invalid-version',
      text: '정정 전 공차는 8397µs입니다.',
    })])
    const view = render(html`<${KeeperInputPartContent} part=${newer.part} text=${newer.text} />`)
    expect(view.getByText('마지막 확인')).toBeTruthy()

    view.rerender(html`<${KeeperInputPartContent} part=${earlier.part} text=${earlier.text} />`)
    expect(view.getByText('처음 기록').nextElementSibling?.querySelector('time')?.getAttribute('datetime')).toBe(firstSeen)
    expect(view.queryByText('마지막 확인')).toBeNull()
    expect(view.queryByText('정정한 공차는 9121µs입니다.')).toBeNull()
    const reference = view.getByText('기억 참조').closest('details')!
    reference.open = true
    expect(within(reference).getByText('기록 없음')).toBeTruthy()
    expect(within(reference).queryByText(factVersion)).toBeNull()
  })

  it('opens only a versioned memory from the bound reply and reads its chronology on demand', async () => {
    const capture = capturedSearch([currentMemory(), currentMemory({ fact_version: null })], retrievalId)
    const request = vi.fn<(input: string) => Promise<Response>>().mockImplementation(async () => formationResponse())
    vi.stubGlobal('fetch', request)
    const view = render(html`<${KeeperInputPartContent} part=${capture.part} text=${capture.text} />`)
    expect(view.queryByRole('button', { name: '형성 기록' })).toBeNull()

    const mirrorOnly = capturedSearch([currentMemory()], retrievalId, null)
    view.rerender(html`<${KeeperInputPartContent} part=${mirrorOnly.part} text=${mirrorOnly.text} capturedReply=${capturedReply} />`)
    expect(view.queryByRole('button', { name: '형성 기록' })).toBeNull()
    expect(view.getByText('정정한 공차는 9121µs입니다.')).toBeTruthy()

    const disagreeing = capturedSearch([currentMemory()], retrievalId, [currentMemory({ fact_version: null })])
    view.rerender(html`<${KeeperInputPartContent} part=${disagreeing.part} text=${disagreeing.text} capturedReply=${capturedReply} />`)
    expect(view.queryByRole('button', { name: '형성 기록' })).toBeNull()

    view.rerender(html`<${KeeperInputPartContent} part=${capture.part} text=${capture.text} capturedReply=${capturedReply} />`)
    expect(request).not.toHaveBeenCalled()
    const toggle = view.getByRole('button', { name: '형성 기록' })
    expect(toggle.getAttribute('aria-expanded')).toBe('false')
    fireEvent.click(toggle)
    const timeline = await view.findByRole('list', { name: '기억 형성 연대기' })
    expect(toggle.getAttribute('aria-expanded')).toBe('true')
    expect(within(timeline).getAllByRole('listitem').map((event) => event.querySelector('time')?.dateTime))
      .toEqual([firstSeen, revisedAt, mergedAt, lastSeen].map((value) => new Date(value).toISOString()))
    expect(within(timeline).getByText('기억을 정정')).toBeTruthy()
    expect(within(timeline).getByText('기억을 합침')).toBeTruthy()
    expect(within(timeline).getByText('같은 내용 다시 확인')).toBeTruthy()
    expect(within(timeline).queryByRole('button', { name: '근거 대화' })).toBeNull()
    expect(request).toHaveBeenCalledTimes(1)
    const url = new URL(request.mock.calls[0]![0], 'http://localhost')
    expect(url.pathname).toBe('/api/v1/keepers/test-keeper/provider-input/memory-formation')
    expect(Object.fromEntries(url.searchParams)).toEqual({
      turn_ref: capturedReply.turnRef, index: String(capture.part.index),
      retrieval_id: retrievalId, memory_id: memoryId, fact_version: factVersion,
    })
    fireEvent.click(toggle)
    expect(view.queryByRole('list', { name: '기억 형성 연대기' })).toBeNull()
  })

  it('distinguishes an invalid response from an unavailable formation record', async () => {
    const capture = capturedSearch([currentMemory()], retrievalId)
    vi.stubGlobal('fetch', vi.fn()
      .mockImplementationOnce(async () => formationResponse({ fact_version: 'other-version' }))
      .mockImplementationOnce(async () => formationResponse({ status: 'unavailable', events: [] })))
    const view = render(html`<${KeeperInputPartContent} part=${capture.part} text=${capture.text} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: '형성 기록' }))
    expect((await view.findByRole('alert')).textContent).toBe('형성 기록을 읽지 못했어요.')
    fireEvent.click(view.getByRole('button', { name: '다시 시도' }))
    expect(await view.findByText('이 기억의 형성 기록을 확인할 수 없어요.')).toBeTruthy()
    expect(view.queryByRole('alert')).toBeNull()
  })

  it('cancels the formation read when the captured input part closes', async () => {
    const capture = capturedSearch([currentMemory()], retrievalId)
    const snapshot: ProviderInputSnapshot = {
      ...capturedReply, traceId: 'trace', absoluteTurn: 48, runtimeProfile: 'local', capturedAt: 1800000200,
      wire: {
        phase: 'Pre_dispatch_serialization', captureId: 'capture-48', provider: 'ollama', model: 'model',
        httpCodec: 'chat', stream: false, bodyBytes: capture.part.bytes, bodySha256: 'c'.repeat(64),
      },
      parts: [capture.part], replyRequest: { nodeId: 'provider-48' }, automaticMemoryDigest: null,
    }
    let formationSignal: AbortSignal | null = null
    vi.stubGlobal('fetch', vi.fn(async (input: string, init?: RequestInit) => {
      if (input.includes('/memory-formation?')) {
        formationSignal = init?.signal ?? null
        return new Promise<Response>((_resolve, reject) => {
          formationSignal?.addEventListener('abort', () => reject(formationSignal?.reason), { once: true })
        })
      }
      return Response.json({
        dashboard_surface: '/api/v1/keepers/:name/provider-input/part',
        schema: 'masc.provider-input-part.v1',
        keeper: capturedReply.keeper,
        turn_ref: capturedReply.turnRef,
        part: capture.part,
        text: capture.text,
      })
    }))
    const view = render(html`<${KeeperProviderInputParts} snapshot=${snapshot} showReplyEvidence=${true} />`)
    const part = view.getByTestId('keeper-prompt-part') as HTMLDetailsElement
    part.open = true
    fireEvent.click(await view.findByRole('button', { name: '형성 기록' }))
    await waitFor(() => expect(formationSignal).not.toBeNull())
    part.open = false
    await waitFor(() => expect(formationSignal?.aborted).toBe(true))
  })
})

describe('automatic memory formation in a captured reply', () => {
  it('opens a single ordered batch with claims, availability, and exact source turns', async () => {
    const onOpenSourceTurn = vi.fn()
    const fetchBatch = vi.fn<(input: string) => Promise<Response>>()
      .mockImplementation(async () => Response.json(automaticFormationPayload()))
    vi.stubGlobal('fetch', fetchBatch)
    const view = render(html`<${KeeperAutomaticMemoryFormation}
      capturedReply=${{ ...capturedReply, onOpenSourceTurn }} digest=${automaticDigest}
    />`)

    const disclosure = view.getByRole('button', { name: '형성 기록' })
    expect(disclosure.getAttribute('aria-expanded')).toBe('false')
    expect(fetchBatch).not.toHaveBeenCalled()
    fireEvent.click(disclosure)
    const batch = await view.findByRole('list', { name: '자동 기억의 형성 기록' })
    const [first, second] = Array.from(batch.children) as HTMLLIElement[]
    expect(within(first!).getByText(automaticClaim)).toBeTruthy()
    expect(within(first!).getByText('형성 기록을 모두 확인할 수 없어요.')).toBeTruthy()
    expect(within(first!).getByText('기억을 정정')).toBeTruthy()
    expect(within(second!).getByText('내용을 확인할 수 없는 기억')).toBeTruthy()
    expect(within(second!).getByText('이 기억의 형성 기록을 확인할 수 없어요.')).toBeTruthy()
    expect(within(second!).queryByRole('button', { name: '근거 대화' })).toBeNull()
    expect(batch.textContent).not.toContain(memoryId)
    expect(batch.textContent).not.toContain(factVersion)
    fireEvent.click(within(first!).getByRole('button', { name: '근거 대화' }))
    expect(onOpenSourceTurn).toHaveBeenCalledExactlyOnceWith('trace#31')
    expect(fetchBatch).toHaveBeenCalledTimes(1)
    const url = new URL(fetchBatch.mock.calls[0]![0], 'http://localhost')
    expect(url.pathname).toBe('/api/v1/keepers/test-keeper/provider-input/memory-formation')
    expect(Object.fromEntries(url.searchParams)).toEqual({
      origin: 'automatic_digest', turn_ref: capturedReply.turnRef, index: '1',
    })
  })

  const batch = automaticFormationPayload()
  it.each([
    ['a different turn', { turn_ref: 'trace#49' }],
    ['a different captured part', { part_index: 2 }],
    ['a different snapshot revision', { snapshot_revision: 18 }],
    ['an incomplete batch', { facts: batch.facts.slice(1) }],
    ['reordered facts', { facts: [...batch.facts].reverse() }],
    ['a different fact version', {
      facts: [{ ...batch.facts[0], fact_version: 'sha256:' + 'e'.repeat(64) }, batch.facts[1]],
    }],
  ])('rejects automatic formation for %s before rendering any claim', async (_label, overrides) => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ ...batch, ...overrides })))
    const view = render(html`<${KeeperAutomaticMemoryFormation} capturedReply=${capturedReply} digest=${automaticDigest} />`)
    fireEvent.click(view.getByRole('button', { name: '형성 기록' }))
    expect((await view.findByRole('alert')).textContent).toBe('형성 기록을 읽지 못했어요.')
    expect(view.queryByText(automaticClaim)).toBeNull()
    expect(view.queryByRole('list', { name: '자동 기억의 형성 기록' })).toBeNull()
  })

  it('aborts the batch when its disclosure or captured input closes', async () => {
    const text = JSON.stringify({ role: 'user', content_blocks: [{ type: 'text', text: '자동으로 준비된 컨텍스트' }] })
    const part: ProviderInputPart = {
      kind: 'message', index: automaticDigest.partIndex, role: 'user',
      bytes: new TextEncoder().encode(text).length, sha256: 'b'.repeat(64),
    }
    const snapshot: ProviderInputSnapshot = {
      ...capturedReply, traceId: 'trace', absoluteTurn: 48, runtimeProfile: 'local', capturedAt: 1800000200,
      wire: {
        phase: 'Pre_dispatch_serialization', captureId: null, provider: 'ollama', model: 'model',
        httpCodec: 'chat', stream: false, bodyBytes: part.bytes, bodySha256: 'c'.repeat(64),
      },
      parts: [{ kind: 'system_prompt', index: 0, bytes: 4, sha256: 'd'.repeat(64) }, part],
      replyRequest: { nodeId: 'provider-48' }, automaticMemoryDigest: automaticDigest,
    }
    const signals: AbortSignal[] = []
    const request = vi.fn(async (input: string, init?: RequestInit) => {
      if (input.includes('/memory-formation?')) {
        const signal = init?.signal
        if (!signal) throw new Error('formation request missing AbortSignal')
        signals.push(signal)
        return new Promise<Response>((_resolve, reject) => {
          signal.addEventListener('abort', () => reject(signal.reason), { once: true })
        })
      }
      return Response.json({
        dashboard_surface: '/api/v1/keepers/:name/provider-input/part', schema: 'masc.provider-input-part.v1',
        keeper: capturedReply.keeper, turn_ref: capturedReply.turnRef, part, text,
      })
    })
    vi.stubGlobal('fetch', request)
    const view = render(html`<${KeeperProviderInputParts} snapshot=${snapshot} showReplyEvidence=${true} />`)

    expect(request).not.toHaveBeenCalled()
    const capturedInput = view.getAllByTestId('keeper-prompt-part')[1] as HTMLDetailsElement
    capturedInput.open = true
    const disclosure = await within(capturedInput).findByRole('button', { name: '형성 기록' })
    expect(request).toHaveBeenCalledTimes(1)
    fireEvent.click(disclosure)
    await waitFor(() => expect(signals).toHaveLength(1))
    fireEvent.click(disclosure)
    await waitFor(() => expect(signals[0]?.aborted).toBe(true))
    fireEvent.click(disclosure)
    await waitFor(() => expect(signals).toHaveLength(2))
    capturedInput.open = false
    await waitFor(() => expect(signals[1]?.aborted).toBe(true))
    expect(within(capturedInput).queryByRole('button', { name: '형성 기록' })).toBeNull()
  })
})
