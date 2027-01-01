import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { bumpPermissionRevision } from '../../core/transport'
import { makeSignedInSession } from '../../test-support/auth-session'
import { initUserPrefs, updateUserPrefs, userPrefs } from '../../lib/user-prefs'
import { KeeperMemoryTab } from './keeper-memory-tab'
import { MemoryTurnTools } from './keeper-memory-turn-tools'
import { KeeperMemoryReading } from './keeper-memory-reading'
import { memoryReadingRows, orderMemoryRows } from './keeper-memory-reading-model'
import { readKeeperMemoryFacts } from './keeper-memory-facts-read'
import {
  KEEPER_MEMORY_FACTS_GQL_OP,
  KEEPER_MEMORY_INTERNALS_GQL_OP,
  KEEPER_MEMORY_JOURNAL_GQL_OP,
  keeperMemoryFactsFromLegacy,
  keeperMemoryJournalFromLegacy,
} from '../../test-support/keeper-memory-graphql'
import {
  parseTurnTranscriptGql,
  turnTranscriptRelayData,
} from '../../test-support/turn-diagnostics-graphql'
import { toolCallsRead, toolCallsReply } from '../../test-support/tool-calls-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { decodePromptCaptureIndex } from './prompt-capture-wire'

const a = 'sha256:' + 'a'.repeat(64)
const b = 'sha256:' + 'b'.repeat(64)

afterEach(() => { cleanup(); resetAuthStateForTests(); vi.unstubAllGlobals() })

/** The facts a Keeper read answers with for a payload in the shape the REST route used to send. */
async function factsOf(legacy: Record<string, unknown>) {
  const fetchImpl = (async () => Response.json(keeperMemoryFactsFromLegacy(legacy, 'test'))) as unknown as typeof fetch
  const res = await readKeeperMemoryFacts('test', { fetchImpl })
  if (!res.ok) throw new Error(res.error.message)
  return res.value
}

it.each([1e18, -1e18])('keeps facts available without ranking an unsupported date %s as recent', async (time) => {
  const facts = await factsOf({ ordinary: { present: true, facts: [
    { memory_id: a, claim: 'Undated', last_seen: time, events: { retrieved_count: 9 } },
    { memory_id: b, claim: 'Known', last_seen: 1720000000, events: { retrieved_count: 1 } },
  ] } })
  const dive = vi.fn()
  const view = render(html`<${KeeperMemoryReading} keeper="test" facts=${facts}
    journal=${null} captures=${null} query="" canReadChat=${false} dive=${dive} />`)
  const names = () => Array.from(view.container.querySelectorAll('.km-claim'), button => button.textContent)
  expect(names()).toEqual(['Known', 'Undated'])
  expect(view.container.textContent).not.toContain('Invalid Date')
  fireEvent.click(view.getByText('Undated'))
  expect(dive).toHaveBeenCalledWith(a)
  fireEvent.click(view.getByText('자주 찾은 기억'))
  expect(names()).toEqual(['Undated', 'Known'])
  expect(facts.ordinary.state === 'present' && facts.ordinary.facts[0]?.last_seen).toBe(time)
})

it('uses the first usable capture without reordering or dropping turn identities', () => {
  const entries = [1e18, 200, 100].map((captured_at, i) => ({
    turn_ref: 'trace#' + (3 - i), absolute_turn: 3 - i, trace_id: 'trace', captured_at,
    ordinary_memory_ids: [i === 2 ? b : a], block_count: 0, total_block_bytes: 0,
    assembled_bytes: 0, has_assembled: false, has_system_prompt: false, system_prompt_bytes: 0, blocks: [],
  }))
  const captures = decodePromptCaptureIndex({
    schema: 'masc.prompt-capture-index.v1', keeper: 'test', count: 3, skipped_rows: 0, entries,
  })
  const { linked: rows } = orderMemoryRows(memoryReadingRows([], captures.entries, []).rows, 'recent', '')
  expect(rows.map(row => row.id)).toEqual([a, b])
  expect(rows[0]?.appearances.map(t => t.turn.turn_ref)).toEqual(['trace#3', 'trace#2'])
})

it('compares only the chosen turn to the current record, independently of chat access', async () => {
  const facts = await factsOf({ ordinary: { present: true, facts: [
    { memory_id: a, claim: 'Kept across turns', first_seen: 50, last_seen: 200 },
  ] } })
  const entries = [300, 200, 100, 1e18].map((captured_at, i) => ({
    turn_ref: 'trace#' + (4 - i), absolute_turn: 4 - i, trace_id: 'trace', captured_at,
    ordinary_memory_ids: [a], block_count: 0, total_block_bytes: 0,
    assembled_bytes: 0, has_assembled: false, has_system_prompt: false, system_prompt_bytes: 0, blocks: [],
  }))
  const captures = decodePromptCaptureIndex({
    schema: 'masc.prompt-capture-index.v1', keeper: 'test', count: entries.length, skipped_rows: 0, entries,
  })
  const request = vi.fn()
  vi.stubGlobal('fetch', request)
  const view = render(html`<${KeeperMemoryReading} keeper="test" facts=${facts} journal=${null}
    captures=${captures} query="" canReadChat=${false} dive=${vi.fn()} />`)
  const pick = view.getByRole('combobox', { name: '기억이 등장한 턴' })
  const times = () => Array.from(view.container.querySelectorAll('.km-times dd'), cell => {
    const stamp = cell.querySelector('time')?.dateTime
    return stamp ? Date.parse(stamp) / 1000 : null
  })
  const later = () => view.container.querySelector('.km-times summary span') !== null
  expect(times()).toEqual([300, 50, 200])
  expect(later()).toBe(false)
  for (const [i, at] of [200, 100, null].entries()) {
    fireEvent.change(pick, { target: { value: 'trace#' + (3 - i) } })
    expect(times()).toEqual([at, 50, 200])
    expect(later()).toBe(at === 100)
  }
  expect(request).not.toHaveBeenCalled()
})

it('finds an unlinked fact with last_seen 0 by its text', async () => {
  const facts = await factsOf({ ordinary: { present: true, facts: [
    { memory_id: a, claim: 'Unlinked archive', last_seen: 0 },
    { memory_id: b, claim: 'Different claim', last_seen: 1720000000 },
  ] } })
  const dive = vi.fn()
  const view = render(html`<${KeeperMemoryReading} keeper="test" facts=${facts}
    journal=${null} captures=${null} query="archive" canReadChat=${false} dive=${dive} />`)
  expect(view.queryByText('Different claim')).toBeNull()
  expect(view.getByText(/시각 미상/)).toBeTruthy()
  fireEvent.click(view.getByRole('button', { name: 'Unlinked archive' }))
  expect(dive).toHaveBeenCalledWith(a)
})

it('opens all matching stored facts beside the linked result without assigning them its turn', async () => {
  const older = Array.from({ length: 7 }, (_, i) => ({
    memory_id: 'sha256:' + String(i).repeat(64), claim: `환불 기록 ${i}`, last_seen: i,
  }))
  const facts = await factsOf({ ordinary: { present: true, facts: [
    { memory_id: a, claim: '최근 환불', last_seen: 100 }, ...older,
    { memory_id: b, claim: '교환 기준', last_seen: 101 },
  ] } })
  const captures = decodePromptCaptureIndex({
    schema: 'masc.prompt-capture-index.v1', keeper: 'test', count: 1, skipped_rows: 0,
    entries: [{ turn_ref: 'run#1', trace_id: 'run', absolute_turn: 1, captured_at: 100,
      ordinary_memory_ids: [a], block_count: 0, total_block_bytes: 0, assembled_bytes: 0,
      has_assembled: false, has_system_prompt: false, system_prompt_bytes: 0, blocks: [] }],
  })
  const dive = vi.fn()
  const reader = (query: string) => html`<${KeeperMemoryReading} keeper="test" facts=${facts}
    journal=${null} captures=${captures} query=${query} canReadChat=${false} dive=${dive} />`
  const view = render(reader(''))
  const click = (name: string) => fireEvent.click(view.getByRole('button', { name }))
  expect(view.queryByText('환불 기록 6')).toBeNull()
  view.rerender(reader('환불'))
  expect(view.queryByText('교환 기준')).toBeNull()
  click('이 기억의 관계 · Dive')
  expect(dive).toHaveBeenLastCalledWith(a)
  click('환불 기록 6')
  expect(dive).toHaveBeenLastCalledWith('sha256:' + '6'.repeat(64))
  click('다음')
  click('환불 기록 0')
  expect(dive).toHaveBeenLastCalledWith('sha256:' + '0'.repeat(64))
  expect(view.getAllByRole('button', { name: '최근 환불' })).toHaveLength(1)
  expect(view.getByRole('combobox', { name: '기억이 등장한 턴' })).toHaveProperty('value', 'run#1')
  view.rerender(reader('기록'))
  click('환불 기록 6')
  expect(dive).toHaveBeenLastCalledWith('sha256:' + '6'.repeat(64))
  expect(view.queryByRole('combobox', { name: '기억이 등장한 턴' })).toBeNull()
  click('바뀐 기억')
  expect(view.queryByText('환불 기록 6')).toBeNull()
})

it('updates the stored fact date when the reader language changes', async () => {
  const previous = userPrefs.peek().language
  const disposePrefs = initUserPrefs()
  const date = new Date('2026-12-02T18:00:00.000Z')
  const facts = await factsOf({ ordinary: { present: true, facts: [
    { memory_id: a, claim: 'Stored memory', last_seen: date.getTime() / 1000 },
  ] } })
  try {
    updateUserPrefs({ language: 'ko' })
    const view = render(html`<${KeeperMemoryReading} keeper="test" facts=${facts} journal=${null}
      captures=${null} query="" canReadChat=${false} dive=${vi.fn()} />`)
    const dateLine = view.getByText(/사실 저장소/, { selector: '.kp-roster-sub' })
    expect(dateLine.textContent).toContain(date.toLocaleString('ko'))
    await act(() => { updateUserPrefs({ language: 'en' }) })
    expect(dateLine.textContent).toContain(date.toLocaleString('en'))
  } finally {
    updateUserPrefs({ language: previous })
    disposePrefs()
  }
})

it('retains an explicit fact and turn across windows and shares the turn read across facts', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const options = { keeper: 'test', journal: null, query: '', canReadChat: true, dive: vi.fn() }
  const facts = await factsOf({ ordinary: { present: true, facts: [
    { memory_id: a, claim: '유도된 문장', basis: { kind: 'derived', derivations: [
      { rule_id: 'current', premise_ids: [b] }, { rule_id: 'retired', premise_ids: ['sha256:' + 'c'.repeat(64)] },
    ] } },
    { memory_id: b, claim: '댓글에서 읽은 문장', basis: { kind: 'observed', board: { post_id: 'post/uid', comment_id: 'a&b' } } },
  ] }, source_bound: { present: false } })
  const texts = [
    { id: 'memory_os_recall', text: '기억 블록 본문', sha256: '1'.repeat(64) },
    { id: 'dynamic_context', text: '다른 컨텍스트', sha256: '2'.repeat(64) },
  ]
  const bytes = (text: string) => new TextEncoder().encode(text).byteLength
  const blocks = texts.map(b => ({ ...b, bytes: bytes(b.text), destination: 'extra_context' }))
  const assembled = texts.map(b => b.text).join('\n')
  const entries = Array.from({ length: 11 }, (_, i) => ({
    turn_ref: 'trace#' + (100 - i), trace_id: 'trace', absolute_turn: 100 - i, captured_at: 100 - i,
    capture_id: 'a'.repeat(64), ordinary_memory_ids: [a, b], block_count: blocks.length,
    total_block_bytes: blocks.reduce((n, block) => n + block.bytes, 0),
    assembled_bytes: bytes(assembled), has_assembled: true, has_system_prompt: false, system_prompt_bytes: 0,
    blocks: blocks.map(({id, bytes, sha256, destination}) => ({id, bytes, sha256, destination})),
  }))
  const captures = decodePromptCaptureIndex({ schema: 'masc.prompt-capture-index.v1', keeper: 'test', count: 11, skipped_rows: 0, entries })
  const reads: string[] = []
  const inputReads: string[] = []
  let release!: () => void
  const pending = new Promise<void>(resolve => { release = resolve })
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const transcriptReq = parseTurnTranscriptGql(input, init)
    if (transcriptReq) {
      const ref = transcriptReq.turnRef
      reads.push(ref)
      await pending
      return new Response(JSON.stringify(turnTranscriptRelayData('test', ref, {
        found: true,
        user: [{ role: 'user', content: '첫 질문', ts: 1 }, { role: 'user', content: '추가 질문', ts: 3 }],
        assistant: [{ role: 'assistant', content: '중간 답', ts: 2 }, { role: 'assistant', content: ref + ' 결과', ts: 4 }],
      })), { headers: { 'content-type': 'application/json' } })
    }
    const url = new URL(String(input), window.location.origin)
    const ref = url.searchParams.get('turn_ref')!
    if (url.pathname.endsWith('/prompt-capture')) {
      inputReads.push(ref)
      const turn = Number(ref.split('#')[1])
      // On turn 99 everything, including the recall text and timestamp,
      // agrees except for the identity of the preparation.
      return Response.json({ schema: 'masc.prompt-capture.v1', keeper: 'test', turn_ref: ref, captured_at: turn,
        capture_id: (turn === 99 ? 'b' : 'a').repeat(64), trace_id: 'trace', absolute_turn: turn,
        assembled, assembled_bytes: bytes(assembled), system_prompt: null, system_prompt_partition: null, blocks })
    }
    return Response.json({})
  }))
  const view = render(html`<${KeeperMemoryReading} ...${options} facts=${facts} captures=${captures} />`)
  await waitFor(() => expect(reads).toEqual(['trace#100']))
  expect(view.getByText('현재 전제가 모두 남은 근거 경로 1개')).toBeTruthy()
  fireEvent.click(view.getByRole('button', { name: '댓글에서 읽은 문장' }))
  expect(view.getByRole('link', { name: 'Board 댓글 열기' }).getAttribute('href')).toBe('#/knowledge/board/post%2Fuid?comment=a%26b')
  release()
  await view.findByText('trace#100 결과')
  expect(reads).toEqual(['trace#100'])
  fireEvent.click(view.getByRole('button', { name: '100턴 발화 원문' }))
  const lines = view.getByRole('region', { name: '100턴의 대화' }).querySelectorAll('.km-line p')
  expect([...lines].map(line => line.textContent)).toEqual(['첫 질문', '중간 답', '추가 질문', 'trace#100 결과'])
  expect(inputReads).toEqual([])
  fireEvent.click(view.getByRole('button', { name: '기억 조립본 보기' }))
  await view.findByText('기억 블록 본문')
  expect(view.queryByText('다른 컨텍스트')).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '조립본 접기' }))
  fireEvent.click(view.getByRole('button', { name: '기억 조립본 보기' }))
  await view.findByText('기억 블록 본문')
  expect(inputReads).toEqual(['trace#100'])
  const turnPicker = view.getByRole('combobox', { name: '기억이 등장한 턴' }) as HTMLSelectElement
  turnPicker.value = 'trace#99'
  expect(turnPicker.value).toBe('trace#99')
  turnPicker.dispatchEvent(new Event('change', { bubbles: true }))
  await view.findByText('trace#99 결과')
  fireEvent.click(view.getByRole('button', { name: '기억 조립본 보기' }))
  await waitFor(() => expect(inputReads).toEqual(['trace#100', 'trace#99']))
  const scene = within(view.getByRole('region', { name: '99턴의 대화' }))
  await scene.findByRole('status', { name: '기억 조립본 불일치' })
  expect(scene.queryByText('기억 블록 본문')).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '조립본 접기' }))
  fireEvent.click(view.getByRole('button', { name: '최근 100턴' }))
  await view.findByText('11개 턴 캡처', { exact: false })
  expect(view.getByRole('button', { name: '댓글에서 읽은 문장' }).getAttribute('aria-pressed')).toBe('true')
  expect(view.getByRole('combobox', { name: '기억이 등장한 턴' })).toHaveProperty('value', 'trace#99')
  expect(reads).toEqual(['trace#100', 'trace#99'])
  view.rerender(html`<${KeeperMemoryReading} ...${options} facts=${facts} captures=${{ ...captures }} />`)
  await waitFor(() => expect(reads).toEqual(['trace#100', 'trace#99', 'trace#99']))
})

it('reads one exact conversation, ranks searches within the selected capture range and retains the selection through Dive', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const transcripts: string[] = []
  const entries = Array.from({ length: 100 }, (_, i) => {
    const turn = 100 - i
    return {
      turn_ref: `run#${turn}`, trace_id: 'run', absolute_turn: turn, captured_at: turn,
      block_count: 0, total_block_bytes: 0, assembled_bytes: 0, has_assembled: false,
      system_prompt_bytes: 0, has_system_prompt: false, blocks: [],
      ordinary_memory_ids: turn === 100 || turn === 99 ? [a] : turn === 20 ? [b] : null,
    }
  })
  const facts = [
    { memory_id: a, claim: '원래 요청을 다시 실행한다.', category: 'lesson', last_seen: 100,
      events: { retrieved_count: 500, search_turns: [{ turn_ref: 'run#99', count: 1, recorded_at: 99 }] } },
    { memory_id: b, claim: '초안을 입력창에 남긴다.', category: 'lesson', last_seen: 22,
      events: { retrieved_count: 4, search_turns: [{ turn_ref: 'run#20', count: 4, recorded_at: 20 }] } },
  ]
  const requests: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(typeof input === 'string' ? input : input instanceof URL ? input.href : input.url, 'http://localhost')
    const operation = url.pathname.endsWith('/graphql') ? url.searchParams.get('operationName') : null
    requests.push(operation ?? url.pathname)
    const json = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })
    if (operation === KEEPER_MEMORY_FACTS_GQL_OP) return json(keeperMemoryFactsFromLegacy({ ordinary: { present: true, facts },
      source_bound: { present: false }, search_history: { source: 'keeper_memory_search', scope: 'current_decision_log', status: 'partial' } }, 'test'))
    if (operation === KEEPER_MEMORY_JOURNAL_GQL_OP) return json(keeperMemoryJournalFromLegacy({ returned: 0, entries: [], activity: { events: [] } }, 'test'))
    if (url.pathname.endsWith('/prompt-captures')) return json({ schema: 'masc.prompt-capture-index.v1',
      keeper: 'test', count: entries.length, skipped_rows: 0, entries })
    const transcriptReq = parseTurnTranscriptGql(input, init)
    if (transcriptReq) {
      const ref = transcriptReq.turnRef
      transcripts.push(ref)
      return json(turnTranscriptRelayData('test', ref, {
        found: true,
        user: [{ role: 'user', content: `질문 ${ref}`, ts: 1 }],
        assistant: [{ role: 'assistant', content: `답변 ${ref}`, ts: 2 }],
      }))
    }
    return json({})
  }))
  const view = render(html`<${RoutedScreen} screen=${KeeperMemoryTab} keeperName="test" ownership=${ { kind: 'operator' } } />`)
  const reader = within(view.getByRole('region', { name: '기억과 대화' }))
  await reader.findByText('답변 run#100')
  expect(Array.from((reader.getByRole('combobox', { name: '기억이 등장한 턴' }) as HTMLSelectElement).options,
    option => option.value)).toEqual(['run#100', 'run#99'])
  expect(transcripts).toEqual(['run#100'])
  expect(requests).not.toContain(KEEPER_MEMORY_INTERNALS_GQL_OP)
  expect(view.queryByTestId('keeper-mg-shell')).toBeNull()
  fireEvent.click(reader.getByRole('button', { name: '자주 찾은 기억' }))
  await reader.findByText('답변 run#99')
  fireEvent.input(view.getByRole('searchbox', { name: '기억 찾기' }), { target: { value: 'lesson' } })
  expect(reader.getByRole('button', { name: '초안을 입력창에 남긴다.' }).hasAttribute('aria-pressed')).toBe(false)
  expect(reader.getByText('누적 조회 4회')).toBeTruthy()
  expect(transcripts).not.toContain('run#20')
  fireEvent.click(reader.getByRole('button', { name: '최근 100턴' }))
  await reader.findByText(/100개 턴 캡처/)
  await reader.findByText('답변 run#20')
  expect(reader.queryByText('누적 조회 4회')).toBeNull()
  expect(reader.getByRole('button', { name: '초안을 입력창에 남긴다.' }).getAttribute('aria-pressed')).toBe('true')
  expect(reader.getByText(/일부 검색 기록만 포함/)).toBeTruthy()
  fireEvent.click(reader.getByRole('button', { name: '이 기억의 관계 · Dive' }))
  await waitFor(() => expect(view.queryByTestId('keeper-mg-shell')).toBeTruthy())
  fireEvent.click(view.getByRole('button', { name: '기억 읽기로' }))
  await reader.findByText('답변 run#20')
  expect(reader.getByRole('button', { name: '최근 100턴' }).getAttribute('aria-pressed')).toBe('true')
  expect(transcripts).not.toContain('run#19')
})

it('filters by block decision, keeps per-turn identity and separates searches from assembled facts', async () => {
  const third = 'sha256:' + 'c'.repeat(64)
  const facts = await factsOf({ ordinary: { present: true, facts: [
    { memory_id: a, claim: '동쪽 능선', last_seen: 90 },
    { memory_id: b, claim: '비 예보', last_seen: 80 },
    { memory_id: third, claim: '서쪽 바람', last_seen: 70,
      events: { retrieved_count: 1, search_turns: [{ turn_ref: 'run#6', count: 1, recorded_at: 6 }] } },
  ] }, search_history: { source: 'keeper_memory_search', scope: 'current_decision_log', status: 'partial' } })
  const block = { id: 'memory_os_recall', bytes: 1, sha256: 'e'.repeat(64), destination: 'extra_context' }
  const measured = { state: 'measured', runtime_id: 'runtime', input_tokens: 270, cache_read_input_tokens: 220 }
  const codex = (action: string, id = block.id) => ({
    ...measured, scope: 'conversation_delta', position: 'resumed',
    codex_resume: { system_refresh: 'none', blocks: [{ id, action }] },
  })
  const claude = { ...measured, scope: 'client_turn',
    claude_code_delivery: { mode: 'resume', compacted: false, blocks: [{ id: block.id, action: 'held' }] } }
  const delta = { ...measured, scope: 'conversation_delta', position: 'resumed',
    acp_delivery: { mode: 'resume', blocks: [{ id: block.id, action: 'whole' }] } }
  const clients = [claude, codex('partial'), codex('whole'), codex('held', 'dynamic_context'),
    { ...claude, codex_resume: codex('held').codex_resume }, { ...codex('whole'), input_tokens: 0 }]
  const entries = clients.map((client_cache: typeof clients[number] | typeof delta, i) => ({
    turn_ref: 'run#' + (6 - i), trace_id: 'run', absolute_turn: 6 - i, captured_at: 6 - i, client_cache,
    ordinary_memory_ids: i === 0 ? [a, b] : [a], block_count: 1, total_block_bytes: 1,
    assembled_bytes: 1, has_assembled: true, has_system_prompt: false, system_prompt_bytes: 0, blocks: [block],
  }))
  const show = (items: typeof entries) => html`<${KeeperMemoryReading} keeper="test" facts=${facts} journal=${null}
    captures=${decodePromptCaptureIndex({ schema: 'masc.prompt-capture-index.v1', keeper: 'test', count: items.length,
      skipped_rows: 0, entries: items })} query="" canReadChat=${false} dive=${vi.fn()} />`
  const view = render(show(entries))
  const click = (name: string) => fireEvent.click(view.getByRole('button', { name }))
  const refs = () => Array.from((view.getByRole('combobox', { name: '기억이 등장한 턴' }) as HTMLSelectElement).options,
    option => option.value)
  click('이전 전달로 생략 1턴')
  expect(refs()).toEqual(['run#6'])
  expect(view.getByRole('button', { name: '비 예보' })).toBeTruthy()
  expect(view.queryByRole('button', { name: '서쪽 바람' })).toBeNull()
  click('일부 전달 1턴')
  expect(refs()).toEqual(['run#5'])
  expect(view.queryByRole('button', { name: '비 예보' })).toBeNull()
  click('전달 미확인 3턴')
  expect(refs()).toEqual(['run#3', 'run#2', 'run#1'])
  click('전체 전달 1턴')
  expect(refs()).toEqual(['run#4'])
  // The recorded decision survives a valid zero-input report. The
  // original 0 input / 220 read fixture above is a corrupt envelope.
  view.rerender(show(entries.map(entry => entry.turn_ref === 'run#1'
    ? { ...entry, client_cache: { ...codex('whole'), input_tokens: 0, cache_read_input_tokens: 0 } } : entry)))
  expect(refs()).toEqual(['run#4', 'run#1'])
  view.rerender(show(entries.map(entry => entry.turn_ref === 'run#2'
    ? { ...entry, client_cache: { ...delta, input_tokens: 0, cache_read_input_tokens: 0 } } : entry)))
  expect(refs()).toEqual(['run#4', 'run#2'])
  view.rerender(show(entries.slice(0, 2)))
  expect(view.queryByRole('combobox')).toBeNull()
  click('필터 해제')
  // The search-only fact shares the latest turn and has a retrieval there.
  // Pick the two facts explicitly rather than depending on their tie-break.
  click('서쪽 바람')
  expect(refs()).toEqual(['run#6'])
  click('동쪽 능선')
  expect(refs()).toEqual(['run#6', 'run#5'])
  click('일부 전달 1턴')
  click('자주 찾은 기억')
  expect(view.getByRole('button', { name: '서쪽 바람' }).getAttribute('aria-pressed')).toBe('true')
  expect(refs()).toEqual(['run#6'])
})

it('opens recorded actions of the selected turn without inferring use from its prompt', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const facts = await factsOf({ ordinary: { present: true, facts: [
    { memory_id: a, claim: '출발 기록' },
  ] } })
  const entries = [2, 1].map(turn => ({
    turn_ref: 'trace#' + turn, trace_id: 'trace', absolute_turn: turn, captured_at: turn * 100,
    ordinary_memory_ids: [a], block_count: 1, total_block_bytes: 1, assembled_bytes: 1,
    has_assembled: true, has_system_prompt: false, system_prompt_bytes: 0,
    blocks: [{ id: 'memory_os_recall', bytes: 1, sha256: 'f'.repeat(64), destination: 'extra_context' }],
  }))
  const captures = decodePromptCaptureIndex({ schema: 'masc.prompt-capture-index.v1', keeper: 'test', count: 2, skipped_rows: 0, entries })
  const reads: string[] = []
  const question = '어제 언제 출발했나요?'
  const answer = JSON.stringify({ ok: true, backend: 'sqlite_wal_mvcc', workspace_memory: {
    question, status: 'available', semantic_verification: 'not_performed',
    read_count: 23, left_since_count: 1, matches: [
      { entry_type: 'world_fact', target_id: 'wf-' + 'a'.repeat(24), revision: 2, updated_seq: 92,
        lifecycle: 'working', body: 'Unneeded result body' },
    ],
  } })
  let release!: () => void
  const pending = new Promise<void>(resolve => { release = resolve })
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const read = toolCallsRead(input, init)
    if (!read) {
      const transcript = parseTurnTranscriptGql(input, init)!
      return Response.json(turnTranscriptRelayData('test', transcript.turnRef, {
        found: true, user: [], assistant: [{ role: 'assistant', ts: 2, content: transcript.turnRef }],
      }))
    }
    expect(read.kind).toBe('turn')
    reads.push(read.turnRef)
    const turnRef = read.turnRef
    const tool = 'keeper_workspace_memory_read'
    if (turnRef === 'trace#1') {
      await pending
      return toolCallsReply(read, { from: 90, until: 110, calls: [
        { turnRef, tool, executionId: 'late', input: { query: 'late result' } },
      ] })
    }
    return toolCallsReply(read, { from: 190, until: 210, health: 'stale', calls: [
      { turnRef, tool, executionId: 'q', input: { question }, output: answer, durationMs: 7500 },
      { turnRef, tool, executionId: 'q2', input: { question }, output: answer, truncatedTo: 4000 },
      { turnRef, tool, executionId: 'q3', input: { question: '다른 질문' }, output: answer },
      { turnRef, tool: 'keeper_memory_write', executionId: 'replace', input: { supersedes: a, content: 'other text' } },
      { turnRef, tool: 'keeper_memory_retract', executionId: 'retract', input: { memory_id: b }, outcome: 'FAILED' },
      { turnRef, tool, executionId: 'wrong', input: { query: 'duplicated' } },
      { turnRef, tool, executionId: 'wrong', input: { query: 'duplicated' } },
      { turnRef: 'trace#1', tool, executionId: 'alien', input: { query: 'foreign input' } },
      { turnRef, tool: 'Execute', executionId: 'shell', input: { query: 'other input' } },
      { turnRef, tool, executionId: 'q', recordKind: 'LIFECYCLE_EVENT', input: { query: 'internal step' } },
    ] })
  }))
  const scene = (access: boolean) => html`<${KeeperMemoryReading} keeper="test" journal=${null} query=""
    captures=${captures} facts=${facts} canReadChat=${access} dive=${vi.fn()} />`
  const view = render(scene(true))
  await view.findByText('trace#2')
  expect(reads).toEqual([])
  const open = () => fireEvent.click(view.getByRole('button', { name: '기억 도구 기록 보기' }))
  open()
  const activities = await view.findByRole('list', { name: '기억 도구 실행 기록' })
  const rows = within(activities).getAllByRole('listitem')
  expect(reads).toEqual(['trace#2'])
  expect(rows[0]!.textContent).toContain(question)
  expect(rows[0]!.textContent).toContain('23건')
  expect(rows[0]!.textContent).toContain('2건')
  expect(rows[1]!.textContent).not.toContain('23건')
  expect(rows[2]!.textContent).not.toContain('23건')
  expect(rows[3]!.textContent).toContain('선택한 기억의 ID')
  expect(rows[4]!.textContent).not.toContain('선택한 기억의 ID')
  expect(rows[4]!.querySelector('[data-outcome="failed"]')).not.toBeNull()
  for (const text of ['Unneeded result body', 'other text', 'duplicated', 'foreign input', 'other input', 'internal step']) {
    expect(activities.textContent).not.toContain(text)
  }
  const select = view.getByRole('combobox', { name: '기억이 등장한 턴' })
  fireEvent.change(select, { target: { value: 'trace#1' } })
  expect(view.queryByRole('list', { name: '기억 도구 실행 기록' })).toBeNull()
  open()
  await waitFor(() => expect(reads).toEqual(['trace#2', 'trace#1']))
  view.rerender(scene(false))
  await act(async () => { release(); await pending })
  expect(view.queryByText('late result')).toBeNull()
  expect(view.queryByRole('button', { name: '기억 도구 기록 보기' })).toBeNull()
})

function replacementPage(turnRef: string, executionId: string) {
  return {
    keeper: 'test', turn_ref: turnRef, execution_id: executionId, cursor: null, outcome: 'committed',
    revision: 3, disposition: 'inserted', before: a, after: b, invalidated: 1, summary_retained: true,
    journal: {
      status: 'compacted', from_checkpoint: 2, matched_seq: 5, through_seq: 12, through_revision: 9, removed_at: 11,
      moves: [{ seq: 8, relation: 'merge', target: 'sha256:' + 'c'.repeat(64) }],
    },
    subsequent: {
      coverage: 'complete', next: null, source_found: true, source_outcome: 'cancelled',
      turns: [
        { turn_ref: 'runtime-b#1', distance: 1, runtime: 'codex', outcome: 'errored',
          assembly: { status: 'observed', before: false, after: true, later: [] } },
        { turn_ref: 'runtime-c#1', distance: 2, runtime: 'claude', outcome: 'completed', assembly: { status: 'missing' } },
      ],
    },
  }
}

it('ties the judgment in a tool log to the complete search request and keeps evidence text private', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const turnRef = 'review#3'
  const question = '센서 교체를 승인했나요?'
  const input = { query: '센서 교체', question }
  const call = { turnRef, tool: 'keeper_memory_search', input }
  const store = 'current_memory_snapshot'
  const result = {
    ...input, source: 'current', total_candidates: 8, truncated: false, match_count: 1,
    matches: [{ store, memory_id: a, fact_version: b, text: '검수 전까지 보류한 내부 결정' }],
    judgment: { store, verdict: 'refuted', search_count: 2, considered_count: 3, more_hits: false,
      selected_count: 1, citations: [{ via: 'question', rank: 1 }] },
  }
  const output = JSON.stringify(result)
  vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL, init?: RequestInit) =>
    toolCallsReply(toolCallsRead(url, init)!, { from: 100, until: 130, calls: [
      { ...call, executionId: 'complete', output },
      { ...call, executionId: 'preview', output, truncatedTo: 100 },
      { ...call, executionId: 'mismatch', output: JSON.stringify({ ...result, question: '다른 질문' }) },
      { ...call, executionId: 'query', output: JSON.stringify({ ...result, query: '다른 검색' }) },
      { ...call, executionId: 'duplicate', output: '{"question":"바꿔 쓴 질문",' + output.slice(1) },
      { ...call, executionId: 'wrong-scope', output, input: { ...input, source: 'history' } },
      { ...call, executionId: 'failure', output, outcome: 'FAILED' },
      { ...call, executionId: 'lookup', input: { query: input.query }, output },
    ] })))
  const view = render(html`<${MemoryTurnTools} keeper="test" turnRef=${turnRef} />`)
  fireEvent.click(view.getByRole('button', { name: '기억 도구 기록 보기' }))
  const list = await view.findByRole('list', { name: '기억 도구 실행 기록' })
  const entries = within(list).getAllByRole('listitem')
  expect(within(entries[0]!).getByText(question)).toBeTruthy()
  expect(entries[0]!.textContent).toContain('질문의 전제와 어긋나는 근거')
  expect(entries[0]!.textContent).toContain('후보 3건 검토 · 1건 선택 · 1건 반환')
  expect(entries[1]!.textContent).toContain('결과 일부만')
  for (const row of entries.slice(2, 6)) {
    expect(within(row).getByText(question)).toBeTruthy()
    expect(row.textContent).toContain('판정과 근거 수를 확인할 수 없습니다')
  }
  expect(entries[6]!.querySelector('[data-outcome="failed"]')).not.toBeNull()
  expect(within(entries[7]!).getByText(input.query)).toBeTruthy()
  expect(within(list).getAllByText(/모델 판단/)).toHaveLength(1)
  expect(list.textContent).not.toContain('검수 전까지 보류한 내부 결정')
  expect(list.textContent).not.toContain('다른 질문')
})

it('recovers only a complete judgment from the same recorded execution after the ledger cut', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const turnRef = 'trace#9'
  const input = { query: '시운전', question: '새 설비의 시운전은 끝났나요?' }
  const store = 'current_memory_snapshot'
  const result = {
    ...input, source: 'current', total_candidates: 2, truncated: false, match_count: 2,
    matches: [a, b].map((memory_id, i) => ({
      store, memory_id, fact_version: i ? a : b, text: '별도 검수표의 수치와 원문. '.repeat(80),
    })),
    judgment: { store, verdict: 'supported', search_count: 1, considered_count: 2,
      more_hits: false, selected_count: 2, citations: [{ via: 'query', rank: 2 }, { via: 'query', rank: 1 }] },
  }
  const bytes = (s: string) => new TextEncoder().encode(s).length
  const raw = JSON.stringify(result)
  const cut = 4000
  expect(bytes(raw)).toBeGreaterThan(cut)
  const partial = { ...result, matches: [{ _truncated: true }] }
  const output = JSON.stringify(partial)
  const call = { turnRef, tool: 'keeper_memory_search', input, output, truncatedTo: cut, resultBytes: bytes(raw) }
  const requests: URL[] = []
  const source = 'c'.repeat(64)
  let changedSource = true
  let pending = true
  let release!: () => void
  const reply = new Promise<void>(resolve => { release = resolve })
  vi.stubGlobal('fetch', vi.fn(async (path: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(path instanceof Request ? path.url : String(path), window.location.origin)
    if (url.pathname === '/api/v1/keepers/test/tool-result') {
      requests.push(url)
      const id = url.searchParams.get('execution_id')!
      const next = url.searchParams.has('offset')
      if (id === 'late') await reply
      if (id === 'pending' && next && pending) {
        return Response.json({ keeper: 'test', execution_id: id, state: 'pending' })
      }
      if (id === 'gone' && next) {
        return Response.json({ keeper: 'test', execution_id: id, state: 'unavailable', reason: 'original_not_retained' })
      }
      const body = id === 'other' ? JSON.stringify({ ...result, question: '다른 질문' }) : raw
      const half = Math.floor(body.length / 2)
      const offset = next ? bytes(body.slice(0, half)) : 0
      const content = next ? body.slice(half) : body.slice(0, half)
      return Response.json({
        keeper: 'test', execution_id: id, state: 'page', is_error: false,
        source_id: next && id === 'changed' && changedSource ? 'd'.repeat(64) : source, recorded_bytes: bytes(body),
        page: { ok: true, offset, next_offset: offset + bytes(content), total_bytes: bytes(body),
          encoding: 'utf-8', content, eof: next },
      })
    }
    return toolCallsReply(toolCallsRead(path, init)!, { from: 90, until: 110, calls:
      ['valid', 'changed', 'other', 'pending', 'gone', 'late'].map(executionId => ({ ...call, executionId })) })
  }))
  const view = render(html`<${MemoryTurnTools} keeper="test" turnRef=${turnRef} />`)
  fireEvent.click(view.getByRole('button', { name: '기억 도구 기록 보기' }))
  const list = await view.findByRole('list', { name: '기억 도구 실행 기록' })
  const [valid, changed, other, waiting, gone, late] = within(list).getAllByRole('listitem')
  expect(requests).toEqual([])
  const open = (row: HTMLElement) => fireEvent.click(within(row).getByRole('button', { name: '실행 원본에서 판정 확인' }))
  open(valid!)
  expect(await within(valid!).findByText(/모델 판단.*2건 반환/)).toBeTruthy()
  expect(requests.map(url => url.searchParams.get('execution_id'))).toEqual(['valid', 'valid'])
  expect(requests[1]!.searchParams.get('source_id')).toBe(source)
  expect(Number(requests[1]!.searchParams.get('offset'))).toBe(bytes(raw.slice(0, Math.floor(raw.length / 2))))
  expect(requests.some(url => url.searchParams.has('question') || url.searchParams.has('query'))).toBe(false)
  open(changed!)
  const retry = await within(changed!).findByRole('button', { name: '실행 원본 다시 불러오기' })
  expect(within(changed!).queryByText(/모델 판단/)).toBeNull()
  open(other!)
  expect(await within(other!).findByText(/같은 질문의 판정과 근거 수를 확인할 수 없습니다/)).toBeTruthy()
  expect(within(list).getAllByText(/모델 판단/)).toHaveLength(1)
  expect(list.textContent).not.toContain('별도 검수표')
  changedSource = false
  fireEvent.click(retry)
  expect(await within(changed!).findByText(/모델 판단.*2건 반환/)).toBeTruthy()
  expect(requests.filter(url => url.searchParams.get('execution_id') === 'changed')
    .map(url => url.searchParams.has('offset'))).toEqual([false, true, false, true])
  open(waiting!)
  const check = await within(waiting!).findByRole('button', { name: '원본 다시 확인' })
  expect(within(waiting!).queryByText(/모델 판단/)).toBeNull()
  pending = false
  fireEvent.click(check)
  expect(await within(waiting!).findByText(/모델 판단.*2건 반환/)).toBeTruthy()
  expect(requests.filter(url => url.searchParams.get('execution_id') === 'pending')
    .map(url => url.searchParams.has('offset'))).toEqual([false, true, false, true])
  open(gone!)
  expect(await within(gone!).findByText(/이 원본이 더 이상 없습니다/)).toBeTruthy()
  expect(within(gone!).queryByRole('button', { name: /다시/ })).toBeNull()
  expect(within(gone!).queryByText(/모델 판단/)).toBeNull()
  open(late!)
  await waitFor(() => expect(requests.at(-1)?.searchParams.get('execution_id')).toBe('late'))
  act(() => { bumpPermissionRevision() })
  await waitFor(() => expect(view.queryByRole('list', { name: '기억 도구 실행 기록' })).toBeNull())
  await act(async () => { release(); await reply })
  expect(requests.filter(url => url.searchParams.get('execution_id') === 'late')).toHaveLength(1)
  expect(view.queryByText(/모델 판단/)).toBeNull()
})

it('recovers from a missing turn and checks a preview against the exact private execution on demand', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const turnRef = 'trace#7'
  const write = { turnRef, tool: 'keeper_memory_write', input: '{"supersedes":"' + a + '","content":"cut preview…' }
  const saved = {
    ok: true, error_kind: '', outcome: 'persisted_current_snapshot', store: 'current_memory_snapshot',
    rows_written: 1, revision: 3, memory_id: b, identity_disposition: 'inserted',
    superseded_memory_id: a, removed_memory_ids: [a], support_invalidations: [],
  }
  const output = JSON.stringify(saved)
  let missing = true
  const requested: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : String(input), window.location.origin)
    if (url.pathname.endsWith('/memory-replacement')) {
      const id = url.searchParams.get('execution_id')!
      requested.push(id)
      expect(url.searchParams.get('turn_ref')).toEqual(turnRef)
      expect(url.search).not.toContain('preview')
      return Response.json(replacementPage(turnRef, id))
    }
    const read = toolCallsRead(input, init)!
    if (missing) {
      missing = false
      return Response.json({ data: { keeperTurnToolCalls: null } })
    }
    return toolCallsReply(read, { from: 100, until: 200, ledgerFrom: 150, calls: [
      { ...write, executionId: 'cut' },
      { ...write, executionId: 'committed', output },
      { ...write, executionId: 'missing-removal', output: JSON.stringify({ ...saved, removed_memory_ids: [] }) },
      { ...write, executionId: 'failed', output, outcome: 'FAILED' },
      { ...write, executionId: 'short', output, truncatedTo: 4000 },
      { ...write, executionId: 'derived', input: { premise_ids: [a], rule_id: 'from-observation' } },
      { turnRef, tool: 'keeper_memory_retract', executionId: 'retract', input: { memory_id: a }, outcome: 'FAILED' },
      { turnRef, tool: 'keeper_workspace_memory_read', executionId: 'question', input: '{"question":"cut preview…' },
    ] })
  }))
  const view = render(html`<${MemoryTurnTools} keeper="test" turnRef=${turnRef} memoryId=${a} />`)
  fireEvent.click(view.getByRole('button', { name: '기억 도구 기록 보기' }))
  fireEvent.click(await view.findByRole('button', { name: '기억 도구 기록 다시 불러오기' }))
  const list = await view.findByRole('list', { name: '기억 도구 실행 기록' })
  expect(view.getByRole('status')).toBeTruthy()
  expect(list.textContent).not.toContain('cut preview')
  const entries = within(list).getAllByRole('listitem')
  expect(requested).toEqual([])
  expect(entries[1]!.textContent).not.toContain('선택한 기억의 교체')
  fireEvent.click(within(entries[1]!).getByRole('button', { name: '교체 여부 확인' }))
  const detail = await within(entries[1]!).findByRole('region', { name: '교체 이력' })
  expect(requested).toEqual(['committed'])
  expect(detail.textContent).toContain('선택한 기억의 교체')
  expect(detail.textContent).toContain('취소')
  expect(detail.textContent).toContain('압축 이력')
  expect(detail.textContent).toContain('삭제되어 추적 종료')
  expect(detail.textContent).not.toContain('직접 기록 일치')
  const later = within(detail).getByRole('list', { name: '교체 이후 시작된 턴' })
  expect(later.textContent).toContain('교체 직후 ID 포함')
  expect(later.textContent).toContain('조립본 없음')
  expect(later.textContent).not.toContain('관련 ID 없음')
  fireEvent.click(within(entries[1]!).getByRole('button', { name: '교체 이력 접기' }))
  expect(view.queryByRole('region', { name: '교체 이력' })).toBeNull()
  for (const index of [0, 2, 3, 4]) {
    expect(entries[index]!.textContent).not.toContain('선택한 기억')
    expect(entries[index]!.textContent).toContain('교체 여부')
  }
  expect(entries[5]!.textContent).toContain('ID를 근거')
  expect(entries[6]!.querySelector('[data-outcome="failed"]')).not.toBeNull()
  expect(entries[6]!.textContent).toContain('ID를 대상으로')
  expect(entries[7]!.textContent).toContain('입력 전체')
})

it.each([
  { health: 'empty', ledgerFrom: 80, warning: false },
  { health: 'empty', ledgerFrom: 100, warning: false },
  { health: 'empty', ledgerFrom: 110, warning: true },
  { health: 'empty', ledgerFrom: null, warning: true },
  { health: 'coverage_gap', ledgerFrom: 80, warning: true },
])('distinguishes quiet turns from missing records ($health, $ledgerFrom)', async ({ health, ledgerFrom, warning }) => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL, init?: RequestInit) =>
    toolCallsReply(toolCallsRead(url, init)!, { from: 100, until: 200, health, ledgerFrom, calls: [] })))
  const view = render(html`<${MemoryTurnTools} keeper="test" turnRef="trace#3" />`)
  fireEvent.click(view.getByRole('button', { name: '기억 도구 기록 보기' }))
  await view.findByText(/기억 도구 호출을 확인하지 못했습니다/)
  expect(view.queryByRole('list')).toBeNull()
  expect(view.queryByRole('status') !== null).toBe(warning)
})

it('drops a delayed replacement and rejects a foreign answer after switching turns', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  let release!: () => void
  const pending = new Promise<void>(resolve => { release = resolve })
  const requests: string[] = []
  let retry = false
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : String(input), window.location.origin)
    if (url.pathname.endsWith('/memory-replacement')) {
      const ref = url.searchParams.get('turn_ref')!
      requests.push(ref)
      if (ref === 'a#7') {
        await pending
        return Response.json(replacementPage(ref, 'write'))
      }
      if (!retry) return Response.json(replacementPage(ref, 'a-different-execution'))
      return Response.json({ keeper: 'test', turn_ref: ref, execution_id: 'write', cursor: null, outcome: 'unchanged' })
    }
    const read = toolCallsRead(input, init)!
    return toolCallsReply(read, { from: 90, until: 110, calls: [
      { turnRef: read.turnRef, tool: 'keeper_memory_write', executionId: 'write', input: { supersedes: a } },
    ] })
  }))
  const scene = (ref: string) => html`<${MemoryTurnTools} keeper="test" turnRef=${ref} memoryId=${a} />`
  const view = render(scene('a#7'))
  const open = async () => {
    fireEvent.click(view.getByRole('button', { name: '기억 도구 기록 보기' }))
    fireEvent.click(await view.findByRole('button', { name: '교체 이후 보기' }))
  }
  await open()
  await waitFor(() => expect(requests).toEqual(['a#7']))
  view.rerender(scene('b#7'))
  await open()
  const retryButton = await view.findByRole('button', { name: '교체 이력 다시 불러오기' })
  await act(async () => { release(); await pending })
  expect(view.queryByRole('region', { name: '교체 이력' })).toBeNull()
  retry = true
  fireEvent.click(retryButton)
  await view.findByText(/새로 저장한 내용이 없습니다/)
  expect(requests).toEqual(['a#7', 'b#7', 'b#7'])
  expect(view.queryByRole('region', { name: '교체 이력' })).toBeNull()
})

it('pages within a write and checks a later target only in the requested turn', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const original = 'origin#15'
  const tools: string[] = []
  const pages: (string | null)[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : String(input), window.location.origin)
    if (url.pathname.endsWith('/memory-replacement')) {
      const cursor = url.searchParams.get('cursor')
      pages.push(cursor)
      const page = replacementPage(original, 'write')
      const entry = page.subsequent.turns[cursor === null ? 0 : 1]
      return Response.json({ ...page, cursor, subsequent: { ...page.subsequent, turns: [entry],
        coverage: cursor === null ? 'more' : 'complete', next: cursor === null ? 'next:page' : null } })
    }
    const read = toolCallsRead(input, init)!
    const turnRef = read.turnRef
    tools.push(turnRef)
    return toolCallsReply(read, { from: 90, until: 110, calls: [
      { turnRef, tool: 'keeper_memory_write', executionId: 'write',
        input: { supersedes: turnRef === original ? a : b, content: 'other text' } },
    ] })
  }))
  const view = render(html`<${MemoryTurnTools} keeper="test" turnRef=${original} memoryId=${a} />`)
  fireEvent.click(view.getByRole('button', { name: '기억 도구 기록 보기' }))
  fireEvent.click(await view.findByRole('button', { name: '교체 이후 보기' }))
  fireEvent.click(await view.findByRole('button', { name: '다음 턴 보기' }))
  await view.findByText(/조립본 없음/)
  expect(pages).toEqual([null, 'next:page'])
  expect(tools).toEqual([original])
  const list = view.getByRole('list', { name: '교체 이후 시작된 턴' })
  fireEvent.click(within(list).getByText(/턴 참조와/))
  fireEvent.click(within(list).getByRole('button', { name: '기억 도구 기록 보기' }))
  await within(list).findByText(/교체 직후 기억의 ID를 대상으로/)
  expect(tools).toEqual([original, 'runtime-c#1'])
  expect(within(list).queryByRole('button', { name: '교체 이후 보기' })).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '이전 턴 보기' }))
  await view.findByText(/교체 직후 ID 포함/)
  expect(pages).toEqual([null, 'next:page', null])
  act(() => { bumpPermissionRevision() })
  await waitFor(() => expect(view.queryByRole('region', { name: '교체 이력' })).toBeNull())
  expect(view.getByRole('button', { name: '기억 도구 기록 보기' })).toBeTruthy()
  expect(tools).toEqual([original, 'runtime-c#1'])
})

it('keeps a receipt readable across a journal gap and rejects an impossible later ID', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  const turnRef = 'origin#9'
  let inconsistent = true
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : String(input), window.location.origin)
    if (url.pathname.endsWith('/memory-replacement')) {
      const page = replacementPage(turnRef, 'write')
      return Response.json({ ...page, journal: { status: 'unavailable' },
        subsequent: { ...page.subsequent, coverage: 'gap', turns: [
          { turn_ref: 'later#8', distance: 1, runtime: 'native', outcome: null,
            assembly: { status: 'observed', before: false, after: false, later: inconsistent ? [8] : null } },
        ] },
      })
    }
    const read = toolCallsRead(input, init)!
    return toolCallsReply(read, { from: 90, until: 110, calls: [
      { turnRef, tool: 'keeper_memory_write', executionId: 'write', input: { supersedes: a } },
    ] })
  }))
  const view = render(html`<${MemoryTurnTools} keeper="test" turnRef=${turnRef} memoryId=${a} />`)
  fireEvent.click(view.getByRole('button', { name: '기억 도구 기록 보기' }))
  fireEvent.click(await view.findByRole('button', { name: '교체 이후 보기' }))
  const retry = await view.findByRole('button', { name: '교체 이력 다시 불러오기' })
  expect(view.queryByRole('region', { name: '교체 이력' })).toBeNull()
  inconsistent = false
  fireEvent.click(retry)
  const history = await view.findByRole('region', { name: '교체 이력' })
  expect(history.textContent).toContain('교체 저장 확인')
  expect(history.textContent).toContain('기록이 끊겨')
  expect(history.textContent).not.toContain('직접 기록 일치')
  expect(history.textContent).not.toContain('마지막 턴까지')
  expect(history.textContent).not.toContain('조립본 없음')
  expect(history.textContent).not.toContain('관련 ID 없음')
  expect(history.textContent).toContain('이후 변경 ID 미확인')
})
