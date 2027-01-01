import { html } from '../../lib/html'
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import type { AutomaticMemoryDigest, AutomaticWorldRecall, ProviderInputPart, ProviderInputSnapshot } from '../../api/dashboard-provider-input'
import { KeeperInputPartContent } from './keeper-input-part-content'
import { KeeperProviderInputParts } from './keeper-provider-input-parts'
import {
  parseProviderInputPartGql,
  parseTurnTranscriptGql,
  providerInputPartRelayData,
  turnTranscriptRelayData,
} from '../../test-support/turn-diagnostics-graphql'
import { KeeperCapturedAutomaticMemory } from './keeper-reply-evidence'
import { KeeperAutomaticMemoryFormation } from './keeper-reply-memory-formation'
import { KeeperAutomaticWorldRecall } from './keeper-reply-world-memory'

const firstSeen = '2026-12-01T08:20:14Z'
const lastSeen = '2026-12-03T12:34:56Z'
const revisedAt = '2026-12-02T11:00:08Z'
const mergedAt = '2026-12-03T12:34:50Z'
const factVersion = 'sha256:' + 'a'.repeat(64)
const memoryId = 'sha256:' + 'f'.repeat(64)
const retrievalId = '019abc01-e34a-7500-b8d9-94de1ca1c79a'
const searchToolUseId = 'captured-search-call'
const capturedReply = { keeper: 'test-keeper', turnRef: 'trace#48' }
const worldFact = {
  fact_id: 'wf-' + 'a'.repeat(24),
  claim: '답변 당시 공유 공차는 8397µs였습니다.',
  revision: 3,
  updated_seq: 217,
}
const worldLabel = '답변 당시 공유 기억'
const currentWorldLink = '현재 공유 기억에서 같은 기록 보기'
const automaticWorldLabel = '보관 입력의 자동 공유 기억'
const secondWorldFact = {
  fact_id: 'wf-' + 'c'.repeat(24), claim: '공용 검수는 두 번 진행합니다.', revision: 1, updated_seq: 156,
}
const worldRecall: AutomaticWorldRecall = {
  partIndex: 1,
  facts: [worldFact, secondWorldFact].map(({ fact_id, revision, updated_seq }) => ({
    factId: fact_id, revision, updatedSeq: updated_seq,
  })),
}

function worldLookup(fact: typeof worldFact & { scope?: string; lifecycle?: string } = worldFact) {
  return {
    ok: true, backend: 'sqlite_wal_mvcc',
    workspace_memory: { found: true, fact: { scope: 'workspace', lifecycle: 'working', ...fact }, edges: [] },
  }
}

function worldToolBlock(overrides: Record<string, unknown> = {}) {
  return {
    type: 'tool_result', tool_use_id: 'actual-by-id-call', is_error: false,
    content: JSON.stringify(worldLookup()), ...overrides,
  }
}

function capturedWorld(blocks = [worldToolBlock()], role = 'tool', call = 'actual-by-id-call') {
  const text = JSON.stringify({ role, tool_call_id: call, content_blocks: blocks })
  const part: ProviderInputPart = { kind: 'message', role, index: 8, bytes: new TextEncoder().encode(text).length, sha256: 'a'.repeat(64) }
  return { part, text }
}

const worldSearchLabel = '공유 기억 검색 결과 대조'
const questionLabel = '공유 기억 질문 결과 대조'
const question = '출발 전에 어떤 점을 확인하나요?'
const questionCounts = { question, read_count: 7, left_since_count: 1 }
function questionResult(changes: Record<string, unknown> = {}) {
  return {
    ok: true, backend: 'sqlite_wal_mvcc', workspace_memory: {
      status: 'available', semantic_verification: 'not_performed', ...questionCounts,
      matches: [worldFact, secondWorldFact].map(f => ({
        entry_type: 'world_fact', target_id: f.fact_id, body: f.claim,
        revision: f.revision, updated_seq: f.updated_seq, lifecycle: 'working',
      })),
      ...changes,
    },
  }
}

function questionCapture(payload = questionResult(), mirror = payload) {
  return capturedWorld([worldToolBlock({ content: JSON.stringify(payload), tool_result_json: mirror })])
}

function worldPage(override: Record<string, unknown> = {}) {
  const hit = (fact: typeof worldFact) => ({
    entry_type: 'world_fact', target_id: fact.fact_id, body: fact.claim,
    revision: fact.revision, updated_seq: fact.updated_seq, lifecycle: 'working',
  })
  return {
    ok: true, backend: 'sqlite_wal_mvcc', workspace_memory: {
      status: 'available', query: '공유 공차', total_matches: 3, truncated: false,
      all_terms_count: 2, query_truncated: false,
      matches: [hit(worldFact), { entry_type: 'wiki_page', body: '공차 표' }, hit(secondWorldFact)],
      ...override,
    },
  }
}

function worldProof(overrides: Record<string, unknown> = {}) {
  return Response.json({ schema: 'masc.reply-world-fact.v1', turn_ref: capturedReply.turnRef, index: 8, fact: worldFact, ...overrides })
}

function worldRecallProof(overrides: Record<string, unknown> = {}) {
  return {
    schema: 'masc.reply-automatic-world-recall.v1', turn_ref: capturedReply.turnRef, index: worldRecall.partIndex,
    facts: [worldFact, secondWorldFact], ...overrides,
  }
}

const worldHistoryEvents = [
  { seq: 151, revision: 1, at_unix: Date.parse(firstSeen) / 1000, lifecycle: 'working', action: 'recorded', actor: 'librarian:ember', keeper_id: 'ember', claim: '초기 공차는 8197µs였습니다.' },
  { seq: 217, revision: 3, at_unix: Date.parse(revisedAt) / 1000, lifecycle: 'canonical', action: 'revised', actor: 'unverified-name', keeper_id: null, claim: null },
  { seq: 242, revision: 4, at_unix: Date.parse(lastSeen) / 1000, lifecycle: 'superseded', action: 'retracted', actor: 'librarian:fox', keeper_id: 'fox', claim: '최종 검증에서 공차는 9121µs로 바뀌었습니다.' },
]
const worldPromotion = { ...worldHistoryEvents[0]!, seq: 190, revision: 2, lifecycle: 'consolidated', action: 'revised', keeper_id: null }

function worldHistoryProof(overrides: Record<string, unknown> = {}) {
  return Response.json({
    schema: 'masc.reply-world-fact-history.v1', turn_ref: capturedReply.turnRef, index: 8,
    fact_id: worldFact.fact_id, revision: worldFact.revision, updated_seq: worldFact.updated_seq,
    status: 'complete', events: [worldHistoryEvents[0], worldPromotion, ...worldHistoryEvents.slice(1)], ...overrides,
  })
}

const promotionTurn = 'observed#7'
const visiblePromotionEvents = [
  { ...worldHistoryEvents[0]!, source_available: true },
  { ...worldPromotion, source_available: false },
  ...worldHistoryEvents.slice(1),
]

function worldPromotionProof(overrides: Record<string, unknown> = {}) {
  return Response.json({
    schema: 'masc.reply-world-promotion-source.v1', turn_ref: capturedReply.turnRef, index: 8,
    fact_id: worldFact.fact_id, revision: worldFact.revision, updated_seq: worldFact.updated_seq,
    event_seq: worldHistoryEvents[0]!.seq, keeper_id: 'ember',
    facts: [{
      memory_id: memoryId, fact_version: factVersion, claim: null, status: 'unavailable',
      events: [], source_turn_refs: [promotionTurn],
    }],
    ...overrides,
  })
}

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

function capturedSearch(
  matches: readonly unknown[],
  receipt?: string,
  contentMatches: readonly unknown[] | null = matches,
  overrides: { readonly result?: Record<string, unknown>; readonly block?: Record<string, unknown> } = {},
) {
  const payload = { query: '공차', source: 'all', matches, match_count: matches.length, retrieval_id: receipt, ...overrides.result }
  const text = JSON.stringify({
    role: 'tool', tool_call_id: searchToolUseId,
    content_blocks: [{
      type: 'tool_result', tool_use_id: searchToolUseId, is_error: false,
      ...(contentMatches === null ? {} : { content: JSON.stringify({ ...payload, matches: contentMatches }) }),
      tool_result_json: payload, ...overrides.block,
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

describe('captured World Memory input evidence', () => {
  it('offers evidence only for a single plausible by-ID result in the final captured tool message', () => {
    const request = vi.fn()
    vi.stubGlobal('fetch', request)
    const fixture = capturedWorld()
    const view = render(html`<${KeeperInputPartContent} ...${fixture} />`)
    expect(view.queryByRole('button', { name: worldLabel })).toBeNull()
    const unsupported = [
      capturedWorld([worldToolBlock()], 'assistant'),
      capturedWorld([worldToolBlock()], 'tool', 'different-tool-call'),
      capturedWorld([worldToolBlock({ is_error: true })]),
      capturedWorld([worldToolBlock({ tool_use_id: '' })]),
      capturedWorld([worldToolBlock({ content: JSON.stringify({ fact: worldFact }) })]),
      capturedWorld([worldToolBlock({ content: JSON.stringify({ ok: true, workspace_memory: { found: true, fact: worldFact } }) })]),
      capturedWorld([worldToolBlock({ content: 'plain result', tool_result_json: worldLookup() })]),
      capturedWorld([worldToolBlock({ tool_result_json: worldLookup({ ...worldFact, revision: 4 }) })]),
      capturedWorld([worldToolBlock({ content: JSON.stringify(worldLookup({ ...worldFact, scope: 'keeper:shadow' })) })]),
      capturedWorld([worldToolBlock({ content: JSON.stringify(worldLookup({ ...worldFact, lifecycle: 'molted' })) })]),
      capturedWorld([worldToolBlock(), worldToolBlock({ tool_use_id: 'another-world-call' })]),
    ]
    for (const capture of unsupported) {
      view.rerender(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply} />`)
      expect(view.queryByRole('button', { name: worldLabel })).toBeNull()
    }
    view.rerender(html`<${KeeperInputPartContent} ...${fixture} capturedReply=${capturedReply} />`)
    expect(view.getByRole('button', { name: worldLabel }).getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByRole('link', { name: currentWorldLink })).toBeNull()
    expect(request).not.toHaveBeenCalled()
  })

  it('opens an exact question, its returned facts and only the requested edition on demand', async () => {
    const reply = { ...capturedReply, replyId: 'question-reply' }
    const request = vi.fn(async (input: string) => input.includes('view=history')
      ? worldHistoryProof({ reply_id: reply.replyId })
      : Response.json({
          schema: 'masc.reply-world-question.v1', turn_ref: reply.turnRef, reply_id: reply.replyId, index: 8,
          ...questionCounts, facts: [worldFact, secondWorldFact],
        }))
    vi.stubGlobal('fetch', request)
    const view = render(html`<${KeeperInputPartContent} ...${questionCapture()} capturedReply=${reply} />`)
    expect(request).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: questionLabel }))
    const facts = await view.findByRole('list', { name: '질문으로 받은 공유 기억' })
    const region = view.getByRole('region', { name: questionLabel })
    expect(within(region).getByText(question)).toBeTruthy()
    expect(Array.from(region.querySelectorAll('dd'), row => row.textContent)).toEqual(['7건', '3건', '1건', '2건'])
    const entries = within(facts).getAllByRole('listitem')
    expect(entries.map(row => row.querySelector('.kpt-input-excerpt')?.textContent))
      .toEqual([worldFact.claim, secondWorldFact.claim])
    expect(request).toHaveBeenCalledTimes(1)
    const coords = { origin: 'world_question', turn_ref: reply.turnRef, reply_id: reply.replyId, index: '8' }
    const params = (i: number) => Object.fromEntries(new URL(request.mock.calls[i]![0], 'http://localhost').searchParams)
    expect(params(0)).toEqual(coords)
    fireEvent.click(within(entries[0]!).getByRole('button', { name: '형성 기록' }))
    await view.findByRole('list', { name: '공유 기억 형성 연대기' })
    expect(params(1)).toEqual({ ...coords, view: 'history', fact_id: worldFact.fact_id })
    const empty = questionResult({ matches: [] })
    view.rerender(html`<${KeeperInputPartContent} ...${questionCapture(empty)} capturedReply=${reply} />`)
    expect(view.queryByRole('link', { name: currentWorldLink })).toBeNull()
    expect(view.getByRole('button', { name: questionLabel }).getAttribute('aria-expanded')).toBe('false')
  })

  it('keeps an empty answer distinct from a pick lost before delivery', async () => {
    const answers = [0, 1].map(left_since_count => Response.json({
      schema: 'masc.reply-world-question.v1', turn_ref: capturedReply.turnRef, index: 8,
      ...questionCounts, left_since_count, facts: [],
    }))
    const request = vi.fn().mockResolvedValueOnce(answers[0]).mockResolvedValueOnce(answers[1])
    vi.stubGlobal('fetch', request)
    const result = (left: number) => questionCapture(questionResult({ matches: [], left_since_count: left }))
    const view = render(html`<${KeeperInputPartContent} ...${result(0)} capturedReply=${capturedReply} />`)
    for (const left of [0, 1]) {
      view.rerender(html`<${KeeperInputPartContent} ...${result(left)} capturedReply=${capturedReply} />`)
      fireEvent.click(view.getByRole('button', { name: questionLabel }))
      const counts = await view.findByLabelText('공유 기억 질문 처리 내역')
      expect(Array.from(counts.querySelectorAll('dd'), row => row.textContent))
        .toEqual(['7건', left + '건', left + '건', '0건'])
      expect(view.queryByRole('button', { name: '형성 기록' })).toBeNull()
    }
  })

  it('moves between returned peers without fetching the absent one or changing the question counts', async () => {
    const outside = 'wf-' + 'e'.repeat(24)
    const observations = [
      { conflicting_fact_ids: [outside, secondWorldFact.fact_id], source_states: ['merged_or_revised'],
        curator_sources: 'in_conflict' },
      { conflicting_fact_ids: [worldFact.fact_id], source_states: ['exact_current'], curator_sources: 'one_claim' },
    ]
    const payload = questionResult({
      matches: questionResult().workspace_memory.matches.map((row, i) => ({ ...row, ...observations[i] })),
    })
    const request = vi.fn(async () => Response.json({
      schema: 'masc.reply-world-question.v1', turn_ref: capturedReply.turnRef, index: 8,
      ...questionCounts, facts: [worldFact, secondWorldFact].map((fact, i) => ({ ...fact, ...observations[i] })),
    }))
    vi.stubGlobal('fetch', request)
    const view = render(html`<${KeeperInputPartContent} ...${questionCapture(payload)} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: questionLabel }))
    const list = await view.findByRole('list', { name: '질문으로 받은 공유 기억' })
    const [one, two] = within(list).getAllByRole('listitem')
    expect(within(one!).getByText(/출처 간 이견/)).toBeTruthy()
    expect(within(two!).queryByText(/출처 간 이견/)).toBeNull()
    expect(within(one!).getByText(/본문이 없는 기록 1건/)).toBeTruthy()
    expect(list.textContent).not.toContain(outside)
    fireEvent.click(within(one!).getByRole('button', { description: secondWorldFact.claim, name: /이동/ }))
    expect(document.activeElement).toBe(within(two!).getByText(secondWorldFact.claim))
    fireEvent.click(within(two!).getByRole('button', { description: worldFact.claim, name: /이동/ }))
    expect(document.activeElement).toBe(within(one!).getByText(worldFact.claim))
    expect(request).toHaveBeenCalledTimes(1)
    expect(within(list).getAllByRole('button', { name: '형성 기록' })).toHaveLength(2)
    const counts = view.getByLabelText('공유 기억 질문 처리 내역')
    expect(Array.from(counts.querySelectorAll('dd'), cell => cell.textContent)).toEqual(['7건', '3건', '1건', '2건'])
  })

  it.each([
    { conflicting_fact_ids: ['wf-' + 'd'.repeat(24)] },
    { curator_sources: 'one_claim' },
    { source_states: ['exact_current'] },
    { conflicting_fact_ids: undefined },
  ])('keeps history closed when only a captured observation changes, %o', async difference => {
    const noted = {
      conflicting_fact_ids: ['wf-' + 'e'.repeat(24)], source_states: ['not_current'], curator_sources: 'in_conflict',
    }
    const rows = worldPage().workspace_memory.matches
    const result = worldPage({ matches: [{ ...rows[0], ...noted }, rows[1], { ...rows[2], conflicting_fact_ids: [] }] })
    const capture = capturedWorld([worldToolBlock({ content: JSON.stringify(result) })])
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({
      schema: 'masc.reply-world-search.v1', turn_ref: capturedReply.turnRef, index: 8,
      query: '공유 공차', all_terms_count: 2,
      facts: [{ ...worldFact, position: 0, ...noted, ...difference },
        { ...secondWorldFact, position: 2, conflicting_fact_ids: [] }],
    })))
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldSearchLabel }))
    await view.findByText('답변 당시 기록을 확인할 수 없습니다.')
    expect(view.queryByRole('list', { name: '검색으로 받은 공유 기억' })).toBeNull()
    expect(view.queryByRole('button', { name: '형성 기록' })).toBeNull()
    expect(view.queryByRole('link', { name: currentWorldLink })).toBeNull()
  })

  it('declines mixed or impossible question evidence and checks the response again', async () => {
    const request = vi.fn(async () => Response.json({
      schema: 'masc.reply-world-question.v1', turn_ref: capturedReply.turnRef, index: 8,
      ...questionCounts, facts: [secondWorldFact, worldFact],
    }))
    vi.stubGlobal('fetch', request)
    const [first] = questionResult().workspace_memory.matches
    const view = render(html`<${KeeperInputPartContent} ...${questionCapture()} capturedReply=${capturedReply} />`)
    for (const input of [
      questionCapture(questionResult({ read_count: 2 })),
      questionCapture(questionResult({ matches: [first, first] })),
      questionCapture(questionResult({ query: 'other' })),
      questionCapture(questionResult({ matches: [{ ...first, matched_terms: [] }] })),
      questionCapture(questionResult({ matches: [{ ...first, conflicting_fact_ids: [worldFact.fact_id] }] })),
      questionCapture(questionResult({ matches: [{ ...first, curator_sources: 'toString' }] })),
      questionCapture(questionResult({ matches: [{ ...first, source_states: ['unresolved', 'unresolved'] }] })),
      questionCapture(questionResult({ matches: questionResult().workspace_memory.matches.map((item, i) => ({
        ...item, conflicting_fact_ids: i === 0 ? [secondWorldFact.fact_id] : [],
      })) })),
      questionCapture(questionResult(), questionResult({ left_since_count: 0 })),
    ]) {
      view.rerender(html`<${KeeperInputPartContent} ...${input} capturedReply=${capturedReply} />`)
      expect(view.queryByRole('button', { name: questionLabel })).toBeNull()
    }
    view.rerender(html`<${KeeperInputPartContent} ...${questionCapture()} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: questionLabel }))
    await waitFor(() => expect(view.getByRole('status').textContent).toContain('확인할 수 없습니다'))
    expect(view.queryByRole('link', { name: currentWorldLink })).toBeNull()
    expect(view.container.textContent).toContain(worldFact.claim)
  })

  it('checks a mixed World page only when opened and follows the selected fact at the original reply', async () => {
    const reply = { ...capturedReply, replyId: 'answer-7' }
    const request = vi.fn(async (input: string) => input.includes('view=history')
      ? worldHistoryProof({ reply_id: reply.replyId })
      : Response.json({
          schema: 'masc.reply-world-search.v1', turn_ref: reply.turnRef, reply_id: reply.replyId, index: 8,
          query: '공유 공차', all_terms_count: 2,
          facts: [{ ...worldFact, position: 0 }, { ...secondWorldFact, position: 2, matched_terms: ['공차'] }],
        }))
    vi.stubGlobal('fetch', request)
    // A facet can supply the match even though the visible body lacks it.
    const result = worldPage({ matches: worldPage().workspace_memory.matches.map(
      (hit, i) => i === 2 ? { ...hit, matched_terms: ['공차'] } : hit,
    ) })
    const capture = capturedWorld([worldToolBlock({ content: JSON.stringify(result), tool_result_json: result })])
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${reply} />`)
    expect(request).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: worldSearchLabel }))
    const facts = await view.findByRole('list', { name: '검색으로 받은 공유 기억' })
    const entries = within(facts).getAllByRole('listitem')
    expect(entries).toHaveLength(2)
    expect(entries[0]!.textContent).toContain(worldFact.claim)
    expect(entries[1]!.textContent).toContain(secondWorldFact.claim)
    expect(entries[1]!.textContent).toContain('검색어 일부 일치 · 공차')
    expect(request).toHaveBeenCalledTimes(1)
    const url = new URL(request.mock.calls[0]![0], 'http://localhost')
    expect(Object.fromEntries(url.searchParams)).toEqual({
      origin: 'world_search', turn_ref: reply.turnRef, reply_id: reply.replyId, index: '8',
    })
    fireEvent.click(within(entries[0]!).getByRole('button', { name: '형성 기록' }))
    await view.findByRole('list', { name: '공유 기억 형성 연대기' })
    const history = new URL(request.mock.calls[1]![0], 'http://localhost')
    expect(Object.fromEntries(history.searchParams)).toEqual({
      origin: 'world_search', turn_ref: reply.turnRef, reply_id: reply.replyId, index: '8',
      view: 'history', fact_id: worldFact.fact_id,
    })
  })

  it('keeps the captured page on a rejected search and retries only temporary failures', async () => {
    const request = vi.fn<(input: string) => Promise<Response>>()
      .mockResolvedValueOnce(Response.json({ error: 'invalid origin' }, { status: 400 }))
      .mockResolvedValueOnce(new Response(null, { status: 503 }))
      .mockResolvedValueOnce(Response.json({
        schema: 'masc.reply-world-search.v1', turn_ref: capturedReply.turnRef, index: 8,
        query: '공유 공차', all_terms_count: 2,
        facts: [{ ...worldFact, position: 0 }, { ...secondWorldFact, position: 2 }],
      }))
    vi.stubGlobal('fetch', request)
    const capture = capturedWorld([worldToolBlock({ content: JSON.stringify(worldPage()) })])
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply} />`)
    const toggle = view.getByRole('button', { name: worldSearchLabel })
    fireEvent.click(toggle)
    await view.findByRole('alert')
    expect(view.queryByRole('button', { name: '다시 시도' })).toBeNull()
    expect(view.queryByRole('button', { name: '형성 기록' })).toBeNull()
    expect(view.container.textContent).toContain(worldFact.claim)
    fireEvent.click(toggle)
    fireEvent.click(toggle)
    fireEvent.click(await view.findByRole('button', { name: '다시 시도' }))
    await view.findByRole('list', { name: '검색으로 받은 공유 기억' })
    expect(request).toHaveBeenCalledTimes(3)
    expect(new Set(request.mock.calls.map(([path]) => path)).size).toBe(1)
  })

  it('withholds World links for absent sequences, mismatched mirrors and a different returned page', async () => {
    const request = vi.fn(async () => Response.json({
      schema: 'masc.reply-world-search.v1', turn_ref: capturedReply.turnRef, index: 8,
      query: '공유 공차', all_terms_count: 2,
      facts: [{ ...worldFact, position: 0 }, { ...secondWorldFact, position: 1 }],
    }))
    vi.stubGlobal('fetch', request)
    const page = worldPage()
    const missing = worldPage({ matches: page.workspace_memory.matches.map(hit => ({ ...hit, updated_seq: undefined })) })
    const capture = (result: unknown, json?: unknown) =>
      capturedWorld([worldToolBlock({ content: JSON.stringify(result), tool_result_json: json })])
    const view = render(html`<${KeeperInputPartContent} ...${capture(missing)} capturedReply=${capturedReply} />`)
    expect(view.queryByRole('button', { name: worldSearchLabel })).toBeNull()
    view.rerender(html`<${KeeperInputPartContent} ...${capture(page, missing)} capturedReply=${capturedReply} />`)
    expect(view.queryByRole('button', { name: worldSearchLabel })).toBeNull()
    expect(request).not.toHaveBeenCalled()
    view.rerender(html`<${KeeperInputPartContent} ...${capture(page)} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldSearchLabel }))
    await view.findByText('답변 당시 기록을 확인할 수 없습니다.')
    expect(view.queryByRole('link', { name: currentWorldLink })).toBeNull()
    expect(view.queryByRole('button', { name: '형성 기록' })).toBeNull()
  })

  it('keeps the history closed if the complete hits moved between capture and confirmation', async () => {
    const request = vi.fn(async () => Response.json({
      schema: 'masc.reply-world-search.v1', turn_ref: capturedReply.turnRef, index: 8,
      query: '공유 공차', all_terms_count: 2, all_terms_positions: [0, 2],
      facts: [{ ...worldFact, position: 0, matched_terms: ['공유'] }, { ...secondWorldFact, position: 2 }],
    }))
    vi.stubGlobal('fetch', request)
    const result = worldPage({
      all_terms_positions: [1, 2],
      matches: worldPage().workspace_memory.matches.map((hit, i) =>
        i === 0 ? { ...hit, matched_terms: ['공유'] } : hit),
    })
    const capture = capturedWorld([worldToolBlock({ content: JSON.stringify(result) })])
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldSearchLabel }))
    await view.findByText('답변 당시 기록을 확인할 수 없습니다.')
    expect(view.queryByRole('list', { name: '검색으로 받은 공유 기억' })).toBeNull()
    expect(request).toHaveBeenCalledTimes(1)
    expect(view.queryByRole('button', { name: '형성 기록' })).toBeNull()
  })

  it('does not attach another partial match to an identical version and position', async () => {
    const request = vi.fn(async () => Response.json({
      schema: 'masc.reply-world-search.v1', turn_ref: capturedReply.turnRef, index: 8,
      query: '공유 공차', all_terms_count: 2,
      facts: [{ ...worldFact, position: 0 }, { ...secondWorldFact, position: 2, matched_terms: ['공유'] }],
    }))
    vi.stubGlobal('fetch', request)
    const result = worldPage({ matches: worldPage().workspace_memory.matches.map(
      (hit, i) => i === 2 ? { ...hit, matched_terms: ['공차'] } : hit,
    ) })
    const capture = capturedWorld([worldToolBlock({ content: JSON.stringify(result) })])
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldSearchLabel }))
    await view.findByText('답변 당시 기록을 확인할 수 없습니다.')
    expect(view.queryByRole('list', { name: '검색으로 받은 공유 기억' })).toBeNull()
    expect(view.queryByRole('button', { name: '형성 기록' })).toBeNull()
    expect(request).toHaveBeenCalledTimes(1)
  })

  it('reads the exact captured claim on demand and links its coordinates to World Memory', async () => {
    const request = vi.fn<(input: string) => Promise<Response>>().mockImplementation(async () => worldProof())
    vi.stubGlobal('fetch', request)
    const view = render(html`<${KeeperInputPartContent} ...${capturedWorld()} capturedReply=${capturedReply} />`)
    expect(request).not.toHaveBeenCalled()
    const toggle = view.getByRole('button', { name: worldLabel })
    fireEvent.click(toggle)
    const evidence = await view.findByRole('region', { name: worldLabel })
    const link = await within(evidence).findByRole('link', { name: currentWorldLink })
    expect(within(evidence).getByText(worldFact.claim)).toBeTruthy()
    expect(within(evidence).getByText('버전 3')).toBeTruthy()
    expect(evidence.querySelector('time')).toBeNull()
    expect(evidence.textContent).not.toContain(String(worldFact.updated_seq))
    expect(link.getAttribute('href')).toBe(`#/knowledge/memory?claim=${worldFact.fact_id}&claim_revision=${worldFact.revision}&claim_seq=${worldFact.updated_seq}`)
    expect(request).toHaveBeenCalledTimes(1)
    const url = new URL(request.mock.calls[0]![0], 'http://localhost')
    expect(url.pathname).toBe('/api/v1/keepers/test-keeper/provider-input/memory-formation')
    expect(Object.fromEntries(url.searchParams)).toEqual({ origin: 'world_fact', turn_ref: capturedReply.turnRef, index: '8' })
    fireEvent.click(toggle)
    expect(view.queryByRole('link', { name: currentWorldLink })).toBeNull()
  })

  it('opens the ledger history only on demand and marks the captured version between first record and retirement', async () => {
    const request = vi.fn(async (input: string) => input.includes('view=history') ? worldHistoryProof() : worldProof())
    vi.stubGlobal('fetch', request)
    const view = render(html`<${KeeperInputPartContent} ...${capturedWorld()} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldLabel }))
    const toggle = await view.findByRole('button', { name: '형성 기록', description: worldFact.claim })
    expect(request).toHaveBeenCalledTimes(1)
    expect(view.queryByRole('list', { name: '공유 기억 형성 연대기' })).toBeNull()
    toggle.focus()
    fireEvent.click(toggle)
    const list = await view.findByRole('list', { name: '공유 기억 형성 연대기' })
    const [first, promotion, captured, later] = within(list).getAllByRole('listitem')
    expect(first?.textContent).toContain('최초 기록 · 버전 1')
    expect(first?.textContent).toContain('Keeper ember')
    expect(first?.textContent).toContain(worldHistoryEvents[0]!.claim)
    expect(promotion?.textContent).toContain('변경 · 버전 2')
    expect(promotion?.textContent).not.toContain(worldHistoryEvents[0]!.claim)
    expect(captured?.textContent).toContain('변경 · 버전 3')
    expect(captured?.textContent).toContain('보관 입력의 버전')
    expect(captured?.getAttribute('aria-current')).toBe('true')
    expect(captured?.textContent).not.toContain('보관된 버전 이후')
    expect(later?.textContent).toContain('보관된 버전 이후')
    expect(later?.textContent).toContain('철회 · 버전 4')
    expect(later?.textContent).toContain('Keeper fox')
    expect(later?.textContent).toContain(worldHistoryEvents[2]!.claim)
    expect(list.textContent).not.toContain('unverified-name')
    expect([...list.querySelectorAll('time')].map(time => time.dateTime))
      .toEqual([firstSeen, firstSeen, revisedAt, lastSeen].map(date => new Date(date).toISOString()))
    fireEvent.click(view.getByRole('button', { name: '답변 당시 버전으로 이동' }))
    expect(document.activeElement).toBe(captured)
    expect(first?.querySelector('details')).toBeNull()
    expect(promotion?.querySelector('details')).toBeNull()
    const comparison = captured?.querySelector('details')
    expect(comparison?.open).toBe(false)
    await act(async () => {
      const toggled = new Promise<void>(resolve => {
        comparison!.addEventListener('toggle', () => resolve(), { once: true })
      })
      comparison!.open = true
      await toggled
    })
    expect(within(captured!).getByText(worldHistoryEvents[0]!.claim!)).toBeTruthy()
    expect(within(captured!).getByText(worldFact.claim)).toBeTruthy()
    expect(request).toHaveBeenCalledTimes(2)
    const url = new URL(request.mock.calls[1]![0], 'http://localhost')
    expect(Object.fromEntries(url.searchParams)).toEqual({
      origin: 'world_fact', turn_ref: capturedReply.turnRef, index: '8', view: 'history', fact_id: worldFact.fact_id,
    })
    toggle.focus()
    fireEvent.click(toggle)
    expect(view.queryByRole('list', { name: '공유 기억 형성 연대기' })).toBeNull()
    expect(document.activeElement).toBe(toggle)
    expect(view.getByRole('link', { name: currentWorldLink }).getAttribute('href'))
      .toBe(`#/knowledge/memory?claim=${worldFact.fact_id}&claim_revision=${worldFact.revision}&claim_seq=${worldFact.updated_seq}`)
  })

  it.each([
    { updated_seq: 218 },
    { index: 7 },
    { turn_ref: 'trace#59' },
    { fact_id: secondWorldFact.fact_id },
    { events: [worldHistoryEvents[0], worldHistoryEvents[2]] },
    { status: 'partial', events: [worldHistoryEvents[0], { ...worldHistoryEvents[1], revision: 2 }, worldHistoryEvents[2]] },
    { status: 'partial', events: [worldHistoryEvents[0], { ...worldHistoryEvents[1], claim: '답변과 다른 문장입니다.' }] },
    { status: 'partial', events: [worldHistoryEvents[0], { ...worldHistoryEvents[1], lifecycle: 'superseded', action: 'retracted' }] },
    { events: [worldHistoryEvents[1], worldHistoryEvents[0]] },
    { events: [worldHistoryEvents[0], worldHistoryEvents[1], worldHistoryEvents[1]] },
    { status: 'unavailable' },
  ])('rejects disconnected, unordered or ambiguous history %j while keeping the original evidence', async (response) => {
    vi.stubGlobal('fetch', vi.fn(async (input: string) => input.includes('view=history') ? worldHistoryProof(response) : worldProof()))
    const view = render(html`<${KeeperInputPartContent} ...${capturedWorld()} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldLabel }))
    fireEvent.click(await view.findByRole('button', { name: '형성 기록' }))
    expect(await view.findByText('형성 기록을 읽지 못했습니다.')).toBeTruthy()
    expect(view.queryByRole('list', { name: '공유 기억 형성 연대기' })).toBeNull()
    expect(within(view.getByRole('region', { name: worldLabel })).getByText(worldFact.claim)).toBeTruthy()
  })

  it('requests only the authorized promotion and opens its pinned source turn on the contributing Keeper', async () => {
    const request = vi.fn(async (input: string, init?: RequestInit) => {
      const trGql = parseTurnTranscriptGql(input, init)
      if (trGql) {
        return Response.json(turnTranscriptRelayData(trGql.keeper, trGql.turnRef, {
          found: true,
          user: [{ role: 'user', ts: 200, content: '원자료의 현장 수치는 8197µs입니다.' }],
          assistant: [{ role: 'assistant', ts: 201, content: '현장 수치를 확인했습니다.' }],
        }))
      }
      if (input.includes('view=history')) return worldHistoryProof({ events: visiblePromotionEvents })
      if (input.includes('view=source')) return worldPromotionProof()
      return worldProof()
    })
    vi.stubGlobal('fetch', request)
    const view = render(html`<${KeeperInputPartContent} ...${capturedWorld()} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldLabel }))
    fireEvent.click(await view.findByRole('button', { name: '형성 기록' }))
    const promotion = await view.findByRole('button', { name: '승격 근거' })
    expect(view.getAllByRole('button', { name: '승격 근거' })).toHaveLength(1)
    expect(request).toHaveBeenCalledTimes(2)
    fireEvent.click(promotion)
    const sourceTurn = await view.findByRole('button', { name: '보존된 원자료 대화' })
    expect(request).toHaveBeenCalledTimes(3)
    expect(Object.fromEntries(new URL(request.mock.calls[2]![0], 'http://localhost').searchParams)).toEqual({
      origin: 'world_fact', turn_ref: capturedReply.turnRef, index: '8', view: 'source',
      fact_id: worldFact.fact_id, event_seq: String(worldHistoryEvents[0]!.seq),
    })
    fireEvent.click(sourceTurn)
    const transcript = await view.findByRole('region', { name: '원자료 대화 · ember' })
    expect(await within(transcript).findByText('원자료의 현장 수치는 8197µs입니다.')).toBeTruthy()
    expect(parseTurnTranscriptGql(request.mock.calls[3]![0], request.mock.calls[3]?.[1])).toEqual({
      keeper: 'ember',
      turnRef: 'observed#7',
    })
    fireEvent.click(within(transcript).getByRole('button', { name: '대화 닫기' }))
    expect(view.queryByRole('region', { name: '원자료 대화 · ember' })).toBeNull()
    expect(view.getByText(worldFact.claim)).toBeTruthy()
  })

  it.each([{ keeper_id: 'other' }, { event_seq: 190 }, { updated_seq: 218 }])(
    'does not open a source payload disconnected from its promotion %j',
    async (overrides) => {
      const request = vi.fn(async (input: string) => {
        if (input.includes('view=history')) return worldHistoryProof({ events: visiblePromotionEvents })
        if (input.includes('view=source')) return worldPromotionProof(overrides)
        return worldProof()
      })
      vi.stubGlobal('fetch', request)
      const view = render(html`<${KeeperInputPartContent} ...${capturedWorld()} capturedReply=${capturedReply} />`)
      fireEvent.click(view.getByRole('button', { name: worldLabel }))
      fireEvent.click(await view.findByRole('button', { name: '형성 기록' }))
      fireEvent.click(await view.findByRole('button', { name: '승격 근거' }))
      expect(await view.findByText('승격 근거를 열 수 없습니다.')).toBeTruthy()
      expect(view.queryByRole('button', { name: '보존된 원자료 대화' })).toBeNull()
      expect(request).toHaveBeenCalledTimes(3)
    },
  )

  it('keeps an exact captured fact readable when the ledger explicitly has no available history', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: string) => input.includes('view=history')
      ? worldHistoryProof({ status: 'unavailable', events: [] }) : worldProof()))
    const view = render(html`<${KeeperInputPartContent} ...${capturedWorld()} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldLabel }))
    fireEvent.click(await view.findByRole('button', { name: '형성 기록' }))
    expect(await view.findByText('이 기억의 형성 기록을 확인할 수 없습니다.')).toBeTruthy()
    expect(view.queryByRole('list', { name: '공유 기억 형성 연대기' })).toBeNull()
    expect(within(view.getByRole('region', { name: worldLabel })).getByText(worldFact.claim)).toBeTruthy()
  })

  it('shows a return to captured wording and folds a consecutive duplicate without dropping that event', async () => {
    const edited = { ...worldHistoryEvents[2]!, lifecycle: 'canonical', action: 'revised' }
    const reverted = { ...edited, seq: 260, revision: 5, claim: null }
    const unchanged = { ...reverted, seq: 270, revision: 6 }
    vi.stubGlobal('fetch', vi.fn(async (input: string) => input.includes('view=history') ? worldHistoryProof({
      status: 'partial', events: [worldHistoryEvents[1], edited, reverted, unchanged],
    }) : worldProof()))
    const view = render(html`<${KeeperInputPartContent} ...${capturedWorld()} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldLabel }))
    fireEvent.click(await view.findByRole('button', { name: '형성 기록' }))
    const list = await view.findByRole('list', { name: '공유 기억 형성 연대기' })
    const [captured, changed, reversal, promotion] = within(list).getAllByRole('listitem')
    expect(captured?.textContent).not.toContain(worldFact.claim)
    expect(changed?.textContent).toContain(edited.claim)
    expect(reversal?.textContent).toContain(worldFact.claim)
    expect(promotion?.textContent).toContain('변경 · 버전 6')
    expect(promotion?.textContent).not.toContain(worldFact.claim)
  })

  it('does not compare wording across an unavailable World revision', async () => {
    const [initial, captured, later] = worldHistoryEvents
    vi.stubGlobal('fetch', vi.fn(async (input: string) => input.includes('view=history')
      ? worldHistoryProof({ status: 'partial', events: [initial, captured, later] }) : worldProof()))
    const view = render(html`<${KeeperInputPartContent} ...${capturedWorld()} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldLabel }))
    fireEvent.click(await view.findByRole('button', { name: '형성 기록' }))
    const list = await view.findByRole('list', { name: '공유 기억 형성 연대기' })
    const [first, anchor, after] = within(list).getAllByRole('listitem')
    expect(first?.querySelector('details')).toBeNull()
    expect(anchor?.getAttribute('aria-current')).toBe('true')
    expect(anchor?.querySelector('details')).toBeNull()
    expect(within(after!).getByText('3 → 4')).toBeTruthy()
  })

  it('aborts the history fetch when closed and ignores its late completion after changing replies', async () => {
    const attempts: { signal: AbortSignal; resolve: (response: Response) => void }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: string, init: RequestInit) => {
      if (!input.includes('view=history')) return worldProof()
      return new Promise<Response>(resolve => attempts.push({ signal: init.signal!, resolve }))
    }))
    const capture = capturedWorld()
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldLabel }))
    const toggle = await view.findByRole('button', { name: '형성 기록' })
    fireEvent.click(toggle)
    await waitFor(() => expect(attempts).toHaveLength(1))
    fireEvent.click(toggle)
    expect(attempts[0]?.signal.aborted).toBe(true)
    fireEvent.click(toggle)
    await waitFor(() => expect(attempts).toHaveLength(2))
    const nextReply = { ...capturedReply, turnRef: 'trace#59' }
    view.rerender(html`<${KeeperInputPartContent} ...${capture} capturedReply=${nextReply} />`)
    expect(attempts[1]?.signal.aborted).toBe(true)
    for (const attempt of attempts) attempt.resolve(worldHistoryProof())
    expect(view.getByRole('button', { name: worldLabel }).getAttribute('aria-expanded')).toBe('false')
    expect(view.queryByRole('list', { name: '공유 기억 형성 연대기' })).toBeNull()
  })

  it.each([
    { fact: { ...worldFact, fact_id: 'wf-' + 'c'.repeat(24) } },
    { fact: { ...worldFact, claim: '현재의 다른 문장' } },
    { fact: { ...worldFact, revision: 4 } },
    { fact: { ...worldFact, updated_seq: 218 } },
    { turn_ref: 'trace#55' },
    { index: 7 },
  ])('rejects a mismatched proof %j without offering a current link', async (response) => {
    vi.stubGlobal('fetch', vi.fn().mockImplementation(async () => worldProof(response)))
    const view = render(html`<${KeeperInputPartContent} ...${capturedWorld()} capturedReply=${capturedReply} />`)
    fireEvent.click(view.getByRole('button', { name: worldLabel }))
    expect(await view.findByText('답변 당시 기록을 확인할 수 없습니다.')).toBeTruthy()
    expect(view.queryByRole('link', { name: currentWorldLink })).toBeNull()
  })

  it('aborts on close or when the reply changes and ignores late success', async () => {
    const attempts: { signal: AbortSignal; resolve: (response: Response) => void }[] = []
    vi.stubGlobal('fetch', vi.fn((_input: string, init: RequestInit) => new Promise<Response>((resolve) => {
      attempts.push({ signal: init.signal!, resolve })
    })))
    const capture = capturedWorld()
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply} />`)
    const disclosure = () => view.getByRole('button', { name: worldLabel })
    fireEvent.click(disclosure())
    await waitFor(() => expect(attempts).toHaveLength(1))
    fireEvent.click(disclosure())
    expect(attempts[0]?.signal.aborted).toBe(true)
    fireEvent.click(disclosure())
    await waitFor(() => expect(attempts).toHaveLength(2))
    const nextReply = { ...capturedReply, turnRef: 'trace#59' }
    view.rerender(html`<${KeeperInputPartContent} ...${capture} capturedReply=${nextReply} />`)
    expect(attempts[1]?.signal.aborted).toBe(true)
    expect(disclosure().getAttribute('aria-expanded')).toBe('false')
    fireEvent.click(disclosure())
    await waitFor(() => expect(attempts).toHaveLength(3))
    attempts[0]?.resolve(worldProof())
    attempts[1]?.resolve(worldProof())
    attempts[2]?.resolve(new Response(null, { status: 404 }))
    expect(await view.findByText('답변 당시 기록을 확인할 수 없습니다.')).toBeTruthy()
    expect(view.queryByRole('link', { name: currentWorldLink })).toBeNull()
  })
})

describe('automatic World Memory recall in a captured reply', () => {
  it('opens the ordered historical facts separately from the bound system context', async () => {
    const context = JSON.stringify({ role: 'user', origin: 'system_context', content_blocks: [{ type: 'text', text: '월드 컨텍스트 원문' }] })
    const part: ProviderInputPart = {
      kind: 'message', index: worldRecall.partIndex, role: 'user',
      bytes: new TextEncoder().encode(context).length, sha256: 'b'.repeat(64),
    }
    const snapshot: ProviderInputSnapshot = {
      ...capturedReply, traceId: 'trace', absoluteTurn: 48, runtimeProfile: 'local', capturedAt: 1800000200,
      wire: {
        phase: 'Pre_dispatch_serialization', captureId: null, provider: 'ollama', model: 'model',
        httpCodec: 'chat', stream: false, bodyBytes: part.bytes, bodySha256: 'c'.repeat(64),
      },
      parts: [
        { kind: 'message', role: 'user', index: 0, bytes: 4, sha256: 'd'.repeat(64) },
        part,
      ],
      replyRequest: { nodeId: 'provider-48' }, automaticMemoryDigest: null, automaticWorldRecall: worldRecall,
    }
    const request = vi.fn<(input: string, init?: RequestInit) => Promise<Response>>().mockImplementation(async (input, init) => {
      if (input.includes('view=history')) return worldHistoryProof({
        index: worldRecall.partIndex, fact_id: secondWorldFact.fact_id, revision: secondWorldFact.revision,
        updated_seq: secondWorldFact.updated_seq, status: 'partial',
        events: [{ ...worldHistoryEvents[0], seq: secondWorldFact.updated_seq, claim: null }],
      })
      if (input.includes('/memory-formation?')) return Response.json(worldRecallProof())
      const partGql = parseProviderInputPartGql(input, init)
      if (partGql) {
        return Response.json(providerInputPartRelayData(partGql.keeper, partGql.turnRef, {
          schema: 'masc.provider-input-part.v1',
          keeper: capturedReply.keeper, turn_ref: capturedReply.turnRef, part, text: context,
        }))
      }
      return Response.json({})
    })
    vi.stubGlobal('fetch', request)
    const view = render(html`<${KeeperProviderInputParts} snapshot=${snapshot} />`)
    expect(view.queryByText('공유 기억이 포함된 시스템 컨텍스트')).toBeNull()
    view.rerender(html`
      <div>
        <${KeeperCapturedAutomaticMemory} snapshot=${snapshot} />
        <${KeeperProviderInputParts} snapshot=${snapshot} showReplyEvidence=${true} />
      </div>
    `)
    const [regular, marked] = view.getAllByTestId('keeper-prompt-part') as HTMLDetailsElement[]
    expect(within(regular!).queryByText('공유 기억이 포함된 시스템 컨텍스트')).toBeNull()
    expect(within(marked!).getByText('공유 기억이 포함된 시스템 컨텍스트')).toBeTruthy()
    expect(within(marked!).getByText('2개')).toBeTruthy()
    const archive = within(view.getByRole('region', { name: '보관 입력에서 확인한 기억' }))
    expect(archive.getByText(/요청에서 이 입력의 위치를 확인할 수 없습니다/)).toBeTruthy()
    expect(archive.queryByRole('button', { name: /요청 메시지/ })).toBeNull()
    const disclosure = view.getByRole('button', { name: automaticWorldLabel })
    expect(disclosure.getAttribute('aria-expanded')).toBe('false')
    expect(marked!.open).toBe(false)
    expect(view.queryByText(worldFact.claim)).toBeNull()
    expect(marked!.textContent).not.toContain('월드 컨텍스트 원문')
    expect(within(marked!).queryByText('캡처 원문')).toBeNull()
    expect(request).not.toHaveBeenCalled()
    fireEvent.click(disclosure)
    const batch = await view.findByRole('list', { name: '자동으로 불러온 공유 기억' })
    const [first, second] = within(batch).getAllByRole('listitem')
    expect(within(first!).getByText(worldFact.claim)).toBeTruthy()
    expect(within(first!).getByText('버전 3')).toBeTruthy()
    expect(within(second!).getByText(secondWorldFact.claim)).toBeTruthy()
    expect(within(second!).getByText('버전 1')).toBeTruthy()
    const firstLink = within(batch).getByRole('link', { name: currentWorldLink, description: worldFact.claim })
    const secondLink = within(batch).getByRole('link', { name: currentWorldLink, description: secondWorldFact.claim })
    expect(firstLink.getAttribute('href')).toBe(`#/knowledge/memory?claim=${worldFact.fact_id}&claim_revision=${worldFact.revision}&claim_seq=${worldFact.updated_seq}`)
    expect(secondLink.getAttribute('href')).toBe(`#/knowledge/memory?claim=${secondWorldFact.fact_id}&claim_revision=${secondWorldFact.revision}&claim_seq=${secondWorldFact.updated_seq}`)
    expect(batch.textContent).not.toContain(worldFact.fact_id)
    expect(request).toHaveBeenCalledTimes(1)
    const url = new URL(request.mock.calls[0]![0], 'http://localhost')
    expect(url.pathname).toBe('/api/v1/keepers/test-keeper/provider-input/memory-formation')
    expect(Object.fromEntries(url.searchParams)).toEqual({ origin: 'world_recall', turn_ref: capturedReply.turnRef, index: '1' })
    const secondHistory = within(second!).getByRole('button', { name: '형성 기록', description: secondWorldFact.claim })
    fireEvent.click(secondHistory)
    expect(await within(second!).findByText('확인된 기록만 표시합니다.')).toBeTruthy()
    expect(within(second!).getByText('보관 입력의 버전')).toBeTruthy()
    expect(within(second!).queryByText('보관된 버전 이후')).toBeNull()
    expect(within(first!).queryByRole('list')).toBeNull()
    expect(request).toHaveBeenCalledTimes(2)
    const historyUrl = new URL(request.mock.calls[1]![0], 'http://localhost')
    expect(Object.fromEntries(historyUrl.searchParams)).toEqual({
      origin: 'world_recall', turn_ref: capturedReply.turnRef, index: '1', view: 'history', fact_id: secondWorldFact.fact_id,
    })
    expect(marked!.open).toBe(false)
    marked!.open = true
    const rawContext = (await within(marked!).findByText('전체 시스템 컨텍스트')).closest('details')!
    expect(within(marked!).queryByRole('button', { name: automaticWorldLabel })).toBeNull()
    expect(marked!.textContent).not.toContain('월드 컨텍스트 원문')
    expect(request).toHaveBeenCalledTimes(2)
    rawContext.open = true
    await waitFor(() => expect(rawContext.querySelector('pre')?.textContent).toBe(context))
    expect(request).toHaveBeenCalledTimes(3)
    expect(parseProviderInputPartGql(request.mock.calls[2]![0], request.mock.calls[2]?.[1])).toEqual({
      keeper: capturedReply.keeper,
      turnRef: capturedReply.turnRef,
      index: 1,
      includeReplyEvidence: false,
    })
    rawContext.open = false
    await waitFor(() => expect(rawContext.querySelector('pre')).toBeNull())
    rawContext.open = true
    await waitFor(() => expect(rawContext.querySelector('pre')?.textContent).toBe(context))
    expect(request).toHaveBeenCalledTimes(3)
  })

  it.each([
    { schema: 'masc.reply-world-fact.v1' },
    { turn_ref: 'trace#49' },
    { index: 2 },
    { facts: [secondWorldFact, worldFact] },
    { facts: [worldFact] },
    { facts: [worldFact, { ...secondWorldFact, fact_id: worldFact.fact_id }] },
    { facts: [worldFact, { ...secondWorldFact, revision: 2 }] },
    { facts: [worldFact, { ...secondWorldFact, updated_seq: 157 }] },
  ])('keeps all claims and links hidden when batch evidence disagrees %j', async (response) => {
    vi.stubGlobal('fetch', vi.fn(async () => Response.json(worldRecallProof(response))))
    const view = render(html`<${KeeperAutomaticWorldRecall} ...${capturedReply} recall=${worldRecall} />`)
    fireEvent.click(view.getByRole('button', { name: automaticWorldLabel }))
    expect(await view.findByText('답변 당시 기록을 확인할 수 없습니다.')).toBeTruthy()
    expect(view.queryByText(worldFact.claim)).toBeNull()
    expect(view.queryByRole('link', { name: currentWorldLink })).toBeNull()
  })

  it('aborts on close and changing replies without preloading new evidence or displaying a late response', async () => {
    const attempts: { signal: AbortSignal; resolve: (response: Response) => void }[] = []
    vi.stubGlobal('fetch', vi.fn((_input: string, init: RequestInit) => new Promise<Response>((resolve) => {
      attempts.push({ signal: init.signal!, resolve })
    })))
    const view = render(html`<${KeeperAutomaticWorldRecall} ...${capturedReply} recall=${worldRecall} />`)
    const disclosure = () => view.getByRole('button', { name: automaticWorldLabel })
    fireEvent.click(disclosure())
    await waitFor(() => expect(attempts).toHaveLength(1))
    fireEvent.click(disclosure())
    expect(attempts[0]?.signal.aborted).toBe(true)
    fireEvent.click(disclosure())
    await waitFor(() => expect(attempts).toHaveLength(2))
    const nextReply = { ...capturedReply, turnRef: 'trace#49' }
    view.rerender(html`<${KeeperAutomaticWorldRecall} ...${nextReply} recall=${worldRecall} />`)
    expect(attempts[1]?.signal.aborted).toBe(true)
    expect(disclosure().getAttribute('aria-expanded')).toBe('false')
    expect(attempts).toHaveLength(2)
    fireEvent.click(disclosure())
    await waitFor(() => expect(attempts).toHaveLength(3))
    attempts[0]?.resolve(Response.json(worldRecallProof()))
    attempts[1]?.resolve(Response.json(worldRecallProof()))
    attempts[2]?.resolve(new Response(null, { status: 404 }))
    expect(await view.findByText('답변 당시 기록을 확인할 수 없습니다.')).toBeTruthy()
    expect(view.queryByRole('link', { name: currentWorldLink })).toBeNull()
  })
})

describe('captured memory input evidence', () => {
  it('reads dates and versions from each captured row and keeps mixed results and the exact original', () => {
    const capture = capturedSearch([
      currentMemory(),
      {
        store: 'source_bound_current_memory', text: '관측 파일의 표본 기록', source_sha256: 'source-hash',
        fact_version: factVersion,
      },
      { source: 'history', author: 'other_side', text: '앞선 대화의 공차 문의' },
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

  it('shows the effective search and returned order from captured text without treating stored candidates as matches', () => {
    const matches = [currentMemory(), currentMemory({ text: '초기 공차는 8397µs입니다.' })]
    const capture = capturedSearch(matches, retrievalId, matches, {
      result: { source: 'current', total_candidates: 250, truncated: true, source_verification: {
        status: 'incomplete', deferred_sources: [{ source_path: 'private/deferred.txt' }],
      } },
      block: { tool_result_json: undefined },
    })
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply}
      memorySearchToolUseId=${searchToolUseId} />`)
    expect(view.getByText('검색어').nextElementSibling?.textContent).toBe('공차')
    expect(view.getByText('검색 범위').nextElementSibling?.textContent).toBe('현재 기억')
    expect(view.getByText('이 요청의 반환 건수').nextElementSibling?.textContent).toBe('2건')
    expect(view.getByText('다음 페이지에 검색 결과가 더 있습니다.')).toBeTruthy()
    expect(view.getByText('일부 원자료를 확인할 수 없어 관련 결과를 반환하지 못했습니다.')).toBeTruthy()
    const results = within(view.getByRole('list', { name: '기억 검색 반환 순서' })).getAllByRole('listitem')
    expect(results.map(row => row.querySelector('p')?.textContent)).toEqual(matches.map(match => match.text))
    expect(view.queryByText('250건')).toBeNull()
    expect(view.queryByText('private/deferred.txt')).toBeNull()
  })

  it('explains each current search result in its exact returned row and counts eligible results outside the page', () => {
    const matches = [
      currentMemory({ text: '초기 공차는 8397µs입니다.' }),
      currentMemory({ text: '공차의 초기 설정은 9121µs입니다.' }),
      currentMemory({ text: '공차가 바뀌었습니다.' }),
    ]
    const capture = capturedSearch(matches, retrievalId, matches, { result: {
      source: 'current', query: '초기 공차', truncated: true,
      source_verification: { status: 'incomplete', deferred_sources: [{ source_path: 'private/deferred.txt' }] },
      selection_evidence: {
        eligible_matches: 5, page_offset: 1, source_unverified: 1, source_changed: 2,
        duplicate_matches_removed: 1, match_reasons: ['whole_query', 'all_terms', 'query_terms'],
      },
    } })
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply}
      memorySearchToolUseId=${searchToolUseId} />`)
    expect(view.getByText('전체 일치 결과에서의 위치').nextElementSibling?.textContent).toBe('2–4 / 5건')
    expect(view.getByText('앞 1건')).toBeTruthy()
    expect(view.getByText('뒤 1건')).toBeTruthy()
    expect(view.getByText('검증 보류').nextElementSibling?.textContent).toBe('1건')
    expect(view.getByText('원자료 변경').nextElementSibling?.textContent).toBe('2건')
    expect(view.getByText('중복 제외').nextElementSibling?.textContent).toBe('1건')
    const [first, second, third] = within(view.getByRole('list', { name: '기억 검색 반환 순서' })).getAllByRole('listitem')
    expect(within(first!).getByText('검색 문구 전체 포함')).toBeTruthy()
    expect(within(first!).getByText(matches[0]!.text)).toBeTruthy()
    expect(within(second!).getByText('모든 검색어 포함')).toBeTruthy()
    expect(within(third!).getByText('검색어 일부 일치')).toBeTruthy()
    expect(within(third!).getByText(matches[2]!.text)).toBeTruthy()
    expect(within(second!).getByText(matches[1]!.text)).toBeTruthy()
    expect(view.queryByText('다음 페이지에 검색 결과가 더 있습니다.')).toBeNull()
    expect(view.queryByText('private/deferred.txt')).toBeNull()
  })

  it('preserves the captured query and results when ranking evidence is missing, invalid or outside current scope', () => {
    const matches = [currentMemory()]
    const validSelection = {
      eligible_matches: 3, page_offset: 1, source_unverified: 0, source_changed: 0,
      duplicate_matches_removed: 0, match_reasons: ['whole_query'],
    }
    const validResult = { source: 'current', truncated: true, selection_evidence: validSelection }
    const wrongSelection = [
      { eligible_matches: 2 }, { page_offset: 3 }, { source_unverified: 1 }, { source_changed: -1 },
      { duplicate_matches_removed: 0.3 }, { match_reasons: [] }, { match_reasons: ['unfiltered'] },
      { match_reasons: ['unknown'] }, { extra: true },
    ].map(override => ({ ...validResult, selection_evidence: { ...validSelection, ...override } }))
    const invalidResults = [
      ...wrongSelection, { ...validResult, selection_evidence: undefined }, { ...validResult, source: 'all' },
    ]
    const view = render(html`<div />`)
    for (const result of invalidResults) {
      const capture = capturedSearch(matches, retrievalId, matches, { result })
      view.rerender(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply}
        memorySearchToolUseId=${searchToolUseId} />`)
      expect(view.getByText('검색어').nextElementSibling?.textContent).toBe('공차')
      expect(view.getByText('정정한 공차는 9121µs입니다.')).toBeTruthy()
      expect(view.getByText('다음 페이지에 검색 결과가 더 있습니다.')).toBeTruthy()
      expect(view.queryByText('전체 일치 결과에서의 위치')).toBeNull()
      expect(view.queryByText('검색 문구 전체 포함')).toBeNull()
    }
  })

  it('keeps both accounts and opens the captured version of the chosen side without sending the question', async () => {
    const matches = [currentMemory(), currentMemory({
      text: '다른 검수표에는 8300µs로 적혀 있습니다.', memory_id: 'sha256:' + '1'.repeat(64),
      fact_version: 'sha256:' + '2'.repeat(64),
    })]
    const judgment = {
      store: 'current_memory_snapshot', verdict: 'conflicting', search_count: 3, considered_count: 6,
      more_hits: true, selected_count: 3,
      citations: [{ via: 'query', rank: 4, side: 'a' }, { via: 'expansion', side: 'b' }],
    }
    const result = { source: 'current', question: '승인된 값은 얼마입니까?', total_candidates: 17,
      truncated: true, judgment }
    const scene = (data: Record<string, unknown>, rows = matches) => html`
      <${KeeperInputPartContent} ...${capturedSearch(rows, retrievalId, rows, { result: data })}
        capturedReply=${capturedReply} memorySearchToolUseId=${searchToolUseId} />`
    const request = vi.fn<(input: string) => Promise<Response>>().mockImplementation(async () =>
      formationResponse({ memory_id: matches[1]!.memory_id, fact_version: matches[1]!.fact_version }))
    vi.stubGlobal('fetch', request)
    const view = render(scene(result))
    const panel = within(view.getByRole('region', { name: '현재 기억 질문과 근거' }))
    expect(panel.getByText(result.question)).toBeTruthy()
    expect(panel.getByText('근거가 서로 엇갈립니다.')).toBeTruthy()
    expect(panel.getByText('후보 6건 검토 · 3건 선택 · 2건 반환')).toBeTruthy()
    expect(panel.getByText(/반환 한도/)).toBeTruthy()
    expect(panel.getByText(/첫 페이지를 넘는/)).toBeTruthy()
    expect(view.queryByText(/다음 페이지/)).toBeNull()
    const [left, right] = within(view.getByRole('list', { name: '기억 검색 반환 순서' })).getAllByRole('listitem')
    expect(within(left!).getByText('입장 A · 처음 검색 4위')).toBeTruthy()
    expect(within(left!).getByText(matches[0]!.text)).toBeTruthy()
    expect(within(right!).getByText('입장 B · 모델이 제안한 표현으로 찾음')).toBeTruthy()
    expect(within(right!).getByText(matches[1]!.text)).toBeTruthy()
    expect(request).not.toHaveBeenCalled()
    fireEvent.click(within(right!).getByRole('button', { name: '형성 기록' }))
    expect(await within(right!).findByRole('list', { name: '기억 형성 연대기' })).toBeTruthy()
    expect(within(left!).queryByRole('list', { name: '기억 형성 연대기' })).toBeNull()
    expect(request).toHaveBeenCalledTimes(1)
    const url = new URL(request.mock.calls[0]![0], 'http://localhost')
    expect(url.searchParams.get('retrieval_id')).toBe(retrievalId)
    expect(url.searchParams.get('memory_id')).toBe(matches[1]!.memory_id)
    expect(url.searchParams.get('fact_version')).toBe(matches[1]!.fact_version)
    expect(url.searchParams.has('question')).toBe(false)

    const original = judgment.citations[0]!
    const asked = { via: 'question', rank: 4, side: 'b' }
    view.rerender(scene({ ...result, judgment: { ...judgment, citations: [original, asked] } }))
    expect(view.getByText('입장 B · 질문 문장 검색 4위')).toBeTruthy()
    for (const invalid of [
      { ...result, judgment: undefined }, { ...result, question: undefined },
      { ...result, source: 'all' }, { ...result, truncated: false }, { ...result, no_match: true },
      { ...result, next_cursor: 'other-page' },
      ...[
        { verdict: 'supported' }, { verdict: 'unknown' }, { citations: [original, original] },
        { citations: [asked] }, { citations: [original, { ...asked, via: 'query' }] },
        { citations: [original, { ...asked, via: 'expansion' }] },
        { citations: [original, { ...asked, via: 'unknown' }] },
        { citations: [original, { ...asked, rank: 0 }] },
        { considered_count: 2 }, { search_count: 1 }, { selected_count: 1 },
      ].map(change => ({ ...result, judgment: { ...judgment, ...change } })),
    ]) {
      view.rerender(scene(invalid))
      expect(view.getByText(matches[0]!.text)).toBeTruthy()
      expect(view.getByText(/연결을 확인할 수 없습니다/)).toBeTruthy()
      expect(view.queryByText(/다음 페이지|입장 A|근거가 서로 엇갈립니다/)).toBeNull()
    }
    view.rerender(scene(result, [matches[0]!, matches[0]!]))
    expect(view.queryByRole('region', { name: '현재 기억 질문과 근거' })).toBeNull()
  })

  it('distinguishes an empty search from a model that read the evidence and abstained', () => {
    const scene = (verdict: string, considered: number) => {
      const judgment = {
        store: 'current_memory_snapshot', verdict, search_count: 1, considered_count: considered,
        more_hits: false, selected_count: 0, citations: [],
      }
      const result = { source: 'current', question: '검수는 끝났나요?', total_candidates: 7,
        truncated: false, judgment }
      return html`<${KeeperInputPartContent} ...${capturedSearch([], undefined, [], { result })}
        capturedReply=${capturedReply} memorySearchToolUseId=${searchToolUseId} />`
    }
    const view = render(scene('no_candidates', 0))
    expect(view.getByText('검토할 후보를 찾지 못했습니다.')).toBeTruthy()
    expect(view.queryByText(/모델 판단/)).toBeNull()
    view.rerender(scene('insufficient', 2))
    expect(view.getByText('검토한 근거만으로 판단하기 어렵습니다.')).toBeTruthy()
    expect(view.getByText(/후보 2건 검토/)).toBeTruthy()
    expect(view.getByText(/없다고 단정할 수 없습니다/)).toBeTruthy()
    expect(view.queryByRole('list', { name: '기억 검색 반환 순서' })).toBeNull()
    view.rerender(scene('no_candidates', 2))
    expect(view.getByText(/연결을 확인할 수 없습니다/)).toBeTruthy()
  })

  it('tells the words of the Keeper from the words said to it in a conversation search', () => {
    const matches = [
      { author: 'other_side', text: '공차를 얼마로 정했나요?' },
      { author: 'this_keeper', text: '공차는 9121µs로 정했습니다.' },
      { author: 'unrecognized', text: '누가 적었는지 모르는 공차' },
    ]
    const capture = capturedSearch(matches, undefined, matches, { result: { source: 'history' } })
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply}
      memorySearchToolUseId=${searchToolUseId} />`)
    const [asked, answered, unknown] = within(view.getByRole('list', { name: '기억 검색 반환 순서' })).getAllByRole('listitem')
    expect(asked!.querySelector('p')?.textContent).toBe(matches[0]!.text)
    expect(answered!.querySelector('p')?.textContent).toBe(matches[1]!.text)
    const label = (row: HTMLElement) => row.querySelector('.kpt-input-memory-label')?.textContent
    expect(label(asked!)).toBeTruthy()
    expect(label(asked!)).not.toBe(label(answered!))
    expect(within(unknown!).getByText(/unrecognized/)).toBeTruthy()
  })

  it('shows a captured query that returned no hits', () => {
    const capture = capturedSearch([], undefined, [], { result: { source: 'history', no_match: true } })
    const view = render(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply}
      memorySearchToolUseId=${searchToolUseId} />`)
    expect(view.getByText('검색 범위').nextElementSibling?.textContent).toBe('대화 기록')
    expect(view.getByText('이 요청의 반환 건수').nextElementSibling?.textContent).toBe('0건')
    expect(view.queryByRole('list', { name: '기억 검색 반환 순서' })).toBeNull()
  })

  it('keeps readable memory text without describing searches from a missing or disagreeing capture', () => {
    const matches = [currentMemory()]
    const genuineShape = capturedSearch(matches, retrievalId)
    const mirrorOnly = capturedSearch(matches, retrievalId, null)
    const wrongToolCall = capturedSearch(matches, retrievalId, matches, { block: { tool_use_id: 'other-call' } })
    const structured = capturedSearch(matches, retrievalId, matches, { block: { content_blocks: [] } })
    const divergent = capturedSearch(matches, retrievalId, [currentMemory({ text: '다른 공차 기록' })])
    const wrongCount = capturedSearch(matches, retrievalId, matches, { result: { match_count: 3 } })
    const unknownScope = capturedSearch(matches, retrievalId, matches, { result: { source: 'unsupported' } })
    const duplicateQuery = capturedSearch(matches, retrievalId, matches, { block: {
      content: `{"query":"오래된 문구","query":"공차","source":"all","matches":${JSON.stringify(matches)},"match_count":1}`,
    } })
    const view = render(html`<${KeeperInputPartContent} ...${genuineShape} capturedReply=${capturedReply} />`)
    expect(view.queryByText('검색어')).toBeNull()
    view.rerender(html`<${KeeperInputPartContent} ...${genuineShape} capturedReply=${capturedReply}
      memorySearchToolUseId="verified-other-tool" />`)
    expect(view.queryByText('검색어')).toBeNull()
    for (const capture of [mirrorOnly, wrongToolCall, structured, divergent, wrongCount, unknownScope, duplicateQuery]) {
      view.rerender(html`<${KeeperInputPartContent} ...${capture} capturedReply=${capturedReply}
        memorySearchToolUseId=${searchToolUseId} />`)
      expect(view.queryByText('검색어')).toBeNull()
      expect(view.queryByText('이 요청의 반환 건수')).toBeNull()
      expect(view.getByText('정정한 공차는 9121µs입니다.')).toBeTruthy()
    }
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
    expect((await view.findByRole('alert')).textContent).toBe('형성 기록을 읽지 못했습니다.')
    fireEvent.click(view.getByRole('button', { name: '다시 시도' }))
    expect(await view.findByText('이 기억의 형성 기록을 확인할 수 없습니다.')).toBeTruthy()
    expect(view.queryByRole('alert')).toBeNull()
  })

  it('reads verified search details in the existing part request and cancels formation on close', async () => {
    const capture = capturedSearch([currentMemory()], retrievalId)
    const snapshot: ProviderInputSnapshot = {
      ...capturedReply, traceId: 'trace', absoluteTurn: 48, runtimeProfile: 'local', capturedAt: 1800000200,
      wire: {
        phase: 'Pre_dispatch_serialization', captureId: 'capture-48', provider: 'ollama', model: 'model',
        httpCodec: 'chat', stream: false, bodyBytes: capture.part.bytes, bodySha256: 'c'.repeat(64),
      },
      parts: [capture.part], replyRequest: { nodeId: 'provider-48' }, automaticMemoryDigest: null, automaticWorldRecall: null,
    }
    let formationSignal: AbortSignal | null = null
    const request = vi.fn(async (input: string, init?: RequestInit) => {
      if (input.includes('/memory-formation?')) {
        formationSignal = init?.signal ?? null
        return new Promise<Response>((_resolve, reject) => {
          formationSignal?.addEventListener('abort', () => reject(formationSignal?.reason), { once: true })
        })
      }
      const partGql = parseProviderInputPartGql(input, init)
      if (partGql) {
        return Response.json(providerInputPartRelayData(partGql.keeper, partGql.turnRef, {
          schema: 'masc.provider-input-part.v1',
          keeper: capturedReply.keeper,
          turn_ref: capturedReply.turnRef,
          part: capture.part,
          text: capture.text,
          memory_search_tool_use_id: searchToolUseId,
        }))
      }
      return Response.json({})
    })
    vi.stubGlobal('fetch', request)
    const view = render(html`<${KeeperProviderInputParts} snapshot=${snapshot} showReplyEvidence=${true} />`)
    const part = view.getByTestId('keeper-prompt-part') as HTMLDetailsElement
    part.open = true
    expect((await view.findByText('검색어')).nextElementSibling?.textContent).toBe('공차')
    expect(request).toHaveBeenCalledTimes(1)
    expect(parseProviderInputPartGql(request.mock.calls[0]![0], request.mock.calls[0]?.[1])).toEqual({
      keeper: capturedReply.keeper,
      turnRef: capturedReply.turnRef,
      index: 4,
      includeReplyEvidence: true,
    })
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
    expect(within(first!).getByText('형성 기록을 모두 확인할 수 없습니다.')).toBeTruthy()
    expect(within(first!).getByText('기억을 정정')).toBeTruthy()
    expect(within(second!).getByText('내용을 확인할 수 없는 기억')).toBeTruthy()
    expect(within(second!).getByText('이 기억의 형성 기록을 확인할 수 없습니다.')).toBeTruthy()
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
    expect((await view.findByRole('alert')).textContent).toBe('형성 기록을 읽지 못했습니다.')
    expect(view.queryByText(automaticClaim)).toBeNull()
    expect(view.queryByRole('list', { name: '자동 기억의 형성 기록' })).toBeNull()
  })

  it('aborts the batch when its disclosure closes or the evidence section unmounts', async () => {
    const part: ProviderInputPart = {
      kind: 'message', index: automaticDigest.partIndex, role: 'user',
      bytes: 72, sha256: 'b'.repeat(64),
    }
    const snapshot: ProviderInputSnapshot = {
      ...capturedReply, traceId: 'trace', absoluteTurn: 48, runtimeProfile: 'local', capturedAt: 1800000200,
      wire: {
        phase: 'Pre_dispatch_serialization', captureId: null, provider: 'ollama', model: 'model',
        httpCodec: 'chat', stream: false, bodyBytes: part.bytes, bodySha256: 'c'.repeat(64),
      },
      parts: [{ kind: 'system_prompt', index: 0, bytes: 4, sha256: 'd'.repeat(64) }, part],
      replyRequest: { nodeId: 'provider-48' }, automaticMemoryDigest: automaticDigest, automaticWorldRecall: null,
    }
    const signals: AbortSignal[] = []
    const request = vi.fn(async (input: string, init?: RequestInit) => {
      if (!input.includes('/memory-formation?')) throw new Error('unexpected original input request')
      const signal = init?.signal
      if (!signal) throw new Error('formation request missing AbortSignal')
      signals.push(signal)
      return new Promise<Response>((_resolve, reject) => {
        signal.addEventListener('abort', () => reject(signal.reason), { once: true })
      })
    })
    vi.stubGlobal('fetch', request)
    const view = render(html`<${KeeperCapturedAutomaticMemory} snapshot=${snapshot} />`)

    const disclosure = view.getByRole('button', { name: '형성 기록' })
    expect(request).not.toHaveBeenCalled()
    fireEvent.click(disclosure)
    await waitFor(() => expect(signals).toHaveLength(1))
    expect(request).toHaveBeenCalledTimes(1)
    fireEvent.click(disclosure)
    await waitFor(() => expect(signals[0]?.aborted).toBe(true))
    fireEvent.click(disclosure)
    await waitFor(() => expect(signals).toHaveLength(2))
    expect(request).toHaveBeenCalledTimes(2)
    view.unmount()
    await waitFor(() => expect(signals[1]?.aborted).toBe(true))
  })

  it('keeps the part-load retry button outside the live alert region when reading a provider input part fails', async () => {
    const snapshot: ProviderInputSnapshot = {
      keeper: 'alpha',
      traceId: 'trace-1',
      absoluteTurn: 1,
      turnRef: 'trace-1#1',
      runtimeProfile: 'default',
      capturedAt: 1795000000,
      wire: {
        phase: 'Pre_dispatch_serialization',
        captureId: null,
        provider: 'ollama',
        model: 'model',
        httpCodec: 'chat',
        stream: false,
        bodyBytes: 12,
        bodySha256: 'c'.repeat(64),
      },
      parts: [{ kind: 'message', role: 'user', index: 0, bytes: 12, sha256: 'd'.repeat(64) }],
      replyRequest: null,
      automaticMemoryDigest: null,
      automaticWorldRecall: null,
    }
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ error: 'part store unavailable' }, { status: 503 })))
    const view = render(html`<${KeeperProviderInputParts} snapshot=${snapshot} />`)
    const details = view.getByTestId('keeper-prompt-part') as HTMLDetailsElement
    details.open = true
    fireEvent(details, new Event('toggle'))
    const alert = await view.findByRole('alert')
    const retryBtn = view.getByRole('button', { name: '다시 시도' })
    expect(alert.textContent).toContain('읽지 못했습니다:')
    expect(alert.contains(retryBtn)).toBe(false)
  })
})
