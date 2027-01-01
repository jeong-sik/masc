import { describe, expect, it } from 'vitest'
import { PROMPT_BLOCK_IDS } from '../../api/dashboard-turn-records'
import {
  compareIndexEntries,
  decodePromptCapture,
  decodePromptCaptureIndex,
  decodePromptDiff,
  matchesCapture,
  PROMPT_CAPTURE_INDEX_SCHEMA,
  PROMPT_CAPTURE_SCHEMA,
  PROMPT_DIFF_SCHEMA,
} from './prompt-capture-wire'

const span = (source: unknown, bytes: number) => ({
  source,
  offset: 0,
  bytes,
  sha256: 'a'.repeat(64),
  subpartition: { status: 'not_applicable' },
})

const capture = (overrides: Record<string, unknown> = {}) => ({
  schema: PROMPT_CAPTURE_SCHEMA,
  keeper: 'muse',
  turn_ref: 'trace-one#7',
  dashboard_surface: '/api/v1/keepers/:name/prompt-capture',
  captured_at: 1795000000.25,
  trace_id: 'trace-one',
  absolute_turn: 7,
  blocks: [
    { id: 'keeper_instructions', bytes: 12, sha256: 'a'.repeat(64), destination: 'system_prompt', text: 'write well.\n' },
    { id: 'active_goals', bytes: 6, sha256: 'b'.repeat(64), destination: 'system_prompt', text: 'goal.\n' },
    { id: 'dynamic_context', bytes: 5, sha256: 'c'.repeat(64), destination: 'extra_context', text: 'now.\n' },
  ],
  assembled: 'now.\n',
  assembled_bytes: 5,
  system_prompt: 'write well.\n\n\ngoal.\n',
  system_prompt_partition: {
    carrier: 'system_prompt',
    scope: 'canonical_issued_system_prompt_before_transport_projection',
    partition: {
      schema: 'masc.logical-context-partition.v2',
      scope: 'assembled_raw_utf8_before_message_or_ipc_encoding',
      bytes: 20,
      sha256: 'b'.repeat(64),
      spans: [
        span({ kind: 'unattributed', reason: 'existing_prefix' }, 12),
        span({ kind: 'unattributed', reason: 'separator' }, 2),
        span({ kind: 'block', block: 'active_goals' }, 6),
      ],
    },
  },
  ...overrides,
})

const indexPayload = (overrides: Record<string, unknown> = {}) => ({
  schema: PROMPT_CAPTURE_INDEX_SCHEMA,
  keeper: 'muse',
  count: 2,
  skipped_rows: 0,
  entries: [
    {
      turn_ref: 'trace-one#8',
      trace_id: 'trace-one',
      absolute_turn: 8,
      captured_at: 1795000100.5,
      block_count: 3,
      total_block_bytes: 29,
      assembled_bytes: 11,
      has_assembled: true,
      system_prompt_bytes: 20,
      has_system_prompt: true,
      blocks: [
        { id: 'keeper_instructions', bytes: 12, sha256: 'a'.repeat(64), destination: 'system_prompt' },
        { id: 'memory_os_recall', bytes: 11, sha256: 'd'.repeat(64), destination: 'extra_context' },
        { id: 'dynamic_context', bytes: 6, sha256: 'e'.repeat(64), destination: 'extra_context' },
      ],
    },
    {
      turn_ref: 'trace-one#7',
      trace_id: 'trace-one',
      absolute_turn: 7,
      captured_at: 1795000000.25,
      block_count: 3,
      total_block_bytes: 23,
      assembled_bytes: 5,
      has_assembled: true,
      system_prompt_bytes: 20,
      has_system_prompt: true,
      blocks: [
        { id: 'keeper_instructions', bytes: 12, sha256: 'a'.repeat(64), destination: 'system_prompt' },
        { id: 'active_goals', bytes: 6, sha256: 'b'.repeat(64), destination: 'system_prompt' },
        { id: 'dynamic_context', bytes: 5, sha256: 'c'.repeat(64), destination: 'extra_context' },
      ],
    },
  ],
  ...overrides,
})

const diffPayload = (overrides: Record<string, unknown> = {}) => ({
  schema: PROMPT_DIFF_SCHEMA,
  keeper: 'muse',
  from_turn_ref: 'trace-one#7',
  to_turn_ref: 'trace-one#8',
  from_captured_at: 1795000000.25,
  to_captured_at: 1795000100.5,
  summary: {
    from_total_bytes: 23,
    to_total_bytes: 29,
    delta_bytes: 6,
    blocks_added: 1,
    blocks_removed: 1,
    blocks_changed: 1,
    blocks_unchanged: 1,
  },
  blocks: [
    { status: 'unchanged', id: 'keeper_instructions', bytes: 12, sha256: 'a'.repeat(64), destination: 'system_prompt' },
    {
      status: 'added',
      id: 'memory_os_recall',
      to_bytes: 11,
      to_sha256: 'd'.repeat(64),
      to_destination: 'extra_context',
      added_lines: 1,
      hunks: [{ old_start: 0, old_count: 0, new_start: 1, new_count: 1, lines: [{ kind: 'added', new_line: 1, text: 'recalled' }] }],
    },
    {
      status: 'changed',
      id: 'dynamic_context',
      from_bytes: 5,
      to_bytes: 6,
      delta_bytes: 1,
      from_sha256: 'c'.repeat(64),
      to_sha256: 'e'.repeat(64),
      from_destination: 'extra_context',
      to_destination: 'extra_context',
      added_lines: 1,
      removed_lines: 1,
      hunks: [
        {
          old_start: 1,
          old_count: 1,
          new_start: 1,
          new_count: 1,
          lines: [
            { kind: 'removed', old_line: 1, text: 'now.' },
            { kind: 'added', new_line: 1, text: 'later.' },
          ],
        },
      ],
    },
    {
      status: 'removed',
      id: 'active_goals',
      from_bytes: 6,
      from_sha256: 'b'.repeat(64),
      from_destination: 'system_prompt',
      removed_lines: 1,
      hunks: [{ old_start: 1, old_count: 1, new_start: 0, new_count: 0, lines: [{ kind: 'removed', old_line: 1, text: 'goal.' }] }],
    },
  ],
  system_prompt: { status: 'same', bytes: 20, sha256: 'b'.repeat(64) },
  assembled: { status: 'both_absent' },
  ...overrides,
})

describe('prompt capture wire decoders', () => {
  it('refuses a system prompt without its partition, and a partition without its prompt', () => {
    expect(() => decodePromptCapture(capture({ system_prompt_partition: null }))).toThrow()
    expect(() => decodePromptCapture(capture({ system_prompt: null }))).toThrow()
  })

  it('validates the bytes of the delivered UTF-8 text and its partition', () => {
    const block = { ...capture().blocks[2]!, text: '가🤍', bytes: 7 }
    const valid = capture({ blocks: [block], assembled: block.text, assembled_bytes: 7 })
    expect(decodePromptCapture(valid).blocks[0]?.bytes).toBe(7)
    for (const altered of [
      { blocks: [{ ...block, bytes: block.text.length }] },
      { blocks: [{ ...block, sha256: 'broken' }] },
      { assembled: null }, { assembled_bytes: -1 }, { assembled_bytes: block.text.length },
      { system_prompt_partition: { carrier: 'system_prompt', partition: { bytes: 20, spans: [] } } },
    ]) expect(() => decodePromptCapture({ ...valid, ...altered })).toThrow()
  })

  it('compares redacted System with stored bytes and checks the issued partition independently', () => {
    const entry = decodePromptCaptureIndex(indexPayload()).entries[1]!
    const body = decodePromptCapture(capture({ system_prompt: '가' }))
    expect(body.system_prompt_partition?.partition.bytes).toBe(20)
    expect(matchesCapture({ ...entry, system_prompt_bytes: 3 }, body)).toBe(true)
    expect(matchesCapture(entry, body)).toBe(false)
  })

  it('distinguishes an exact settlement, a legacy pair and a replacement', () => {
    const entry = decodePromptCaptureIndex(indexPayload()).entries[1]!
    const body = decodePromptCapture(capture())
    const id = 'b'.repeat(64)
    expect(matchesCapture(entry, body)).toBe(true)
    expect(matchesCapture({ ...entry, capture_id: id }, body)).toBe(false)
    expect(matchesCapture({ ...entry, capture_id: id }, { ...body, capture_id: id })).toBe(true)
    expect(matchesCapture({ ...entry, system_prompt_bytes: 42 }, body)).toBe(false)
    expect(matchesCapture(entry, { ...body, assembled: null })).toBe(false)
    const client_cache = { state: 'measured', scope: 'client_turn', capture_link: 'exact', runtime_id: 'r',
      input_tokens: 12, cache_read_input_tokens: 12 }
    expect(decodePromptCapture(capture({ client_cache })).client_cache?.state).toBe('capture_unmatched')
    expect(decodePromptCapture(capture({ client_cache, capture_id: id })).client_cache?.state).toBe('measured')
    for (const altered of [{ has_system_prompt: false }, { has_assembled: false }, { system_prompt_bytes: -1 }]) {
      expect(() => decodePromptCaptureIndex(indexPayload({ count: 1, entries: [{ ...entry, ...altered }] }))).toThrow()
    }
  })

  it('reads every block id the server names', () => {
    const blocks = PROMPT_BLOCK_IDS.map((id) => ({
      id,
      bytes: 0,
      text: '',
      sha256: 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      destination: 'extra_context',
    }))
    expect(decodePromptCapture(capture({ blocks })).blocks.map((block) => block.id)).toEqual([...PROMPT_BLOCK_IDS])
  })

  it('refuses unknown block ids, unknown destinations, unknown schemas, and missing fields', () => {
    expect(() =>
      decodePromptCapture(
        capture({ blocks: [{ id: 'block', bytes: 1, text: 'x', sha256: 'a'.repeat(64), destination: 'extra_context' }] }),
      ),
    ).toThrow()
    expect(() =>
      decodePromptCapture(
        capture({ blocks: [{ id: 'dynamic_context', bytes: 1, text: 'x', sha256: 'a'.repeat(64), destination: 'unknown' }] }),
      ),
    ).toThrow()
    expect(() => decodePromptCapture(capture({ schema: 'masc.prompt-capture.v99' }))).toThrow()
    expect(() => decodePromptCapture(capture({ schema: undefined }))).toThrow()
    expect(() => decodePromptCapture(capture({ turn_ref: undefined }))).toThrow()
    expect(() => decodePromptCapture(capture({ trace_id: undefined }))).toThrow()
    expect(() =>
      decodePromptCapture(capture({ blocks: [{ id: 'dynamic_context', bytes: 1, text: 'x', destination: 'extra_context' }] })),
    ).toThrow()
    expect(() =>
      decodePromptCapture(capture({ blocks: [{ id: 'dynamic_context', bytes: 1, text: 'x', sha256: 'a'.repeat(64) }] })),
    ).toThrow()
    expect(() => decodePromptCapture(capture({ blocks: [{ id: 'dynamic_context', text: 'x' }] }))).toThrow()
    expect(() => decodePromptCapture({ error: 'not captured' })).toThrow()
  })

  it('isolates unusable cache reports from the captured prompt and unrelated turns', () => {
    const direct = { state: 'unresolved', reason: 'incomplete_requests' }
    const unknown = { state: 'measured', scope: 'unfamiliar', runtime_id: 'r', input_tokens: 8, cache_read_input_tokens: 1 }
    const body = decodePromptCapture(capture({ client_cache: unknown }))
    expect(body.client_cache?.state).toBe('unreadable')
    expect(body.blocks[0]?.text).toBe(capture().blocks[0]!.text)
    const [first, last] = indexPayload().entries
    const page = decodePromptCaptureIndex(indexPayload({ entries: [
      { ...first, request_cache: direct },
      { ...last, request_cache: direct, client_cache: unknown },
    ] }))
    expect(page.entries[0]?.request_cache).toEqual(direct)
    expect(page.entries[1]?.client_cache?.state).toBe('unreadable')
    expect(page.entries[1]?.request_cache).toBeUndefined()
  })

  it('preserves historical and future totals without attributing unknown Codex start decisions', () => {
    const total = {
      state: 'measured', scope: 'conversation_delta', position: 'fresh', runtime_id: 'r',
      input_tokens: 100, cache_read_input_tokens: 0,
    }
    const read = (codex_start?: unknown) => decodePromptCapture(capture({
      client_cache: { ...total, codex_start },
    })).client_cache
    expect(read()).toEqual(total)
    expect(read('future_reason')).toEqual(total)
    expect(read({})).toEqual(total)
    expect(read('recovery_restart')).toEqual({ ...total, codex_start: 'recovery_restart' })
    const badCounts = { ...total, input_tokens: '100', codex_start: 'future_reason' }
    expect(decodePromptCapture(capture({ client_cache: badCounts })).client_cache)
      .toEqual({ state: 'unreadable' })
  })

  it('isolates an ambiguous resume decision from valid inputs and older or fresh positions', () => {
    const total = {
      state: 'measured', scope: 'conversation_delta', position: 'resumed', runtime_id: 'r',
      input_tokens: 800, cache_read_input_tokens: 560,
    }
    const partial = { id: 'dynamic_context', action: 'partial' }
    const receipt = { system_refresh: 'observations', blocks: [partial] }
    const read = (extra: Record<string, unknown>) =>
      decodePromptCapture(capture({ client_cache: { ...total, ...extra } })).client_cache
    expect(read({ codex_resume: receipt })).toEqual({ ...total, codex_resume: receipt })
    for (const codex_resume of [
      { ...receipt, blocks: [partial, partial] }, { ...receipt, system_refresh: 'other' },
      { ...receipt, blocks: [{ ...partial, action: 'other' }] }, null,
    ]) expect(read({ codex_resume })).toEqual(total)
    expect(read({ codex_start: 'binding_changed' })).toEqual(total)
    expect(read({ codex_resume: receipt, codex_start: 'binding_changed' })).toEqual(total)
    expect(read({ codex_resume: receipt, position: 'fresh' })).toEqual({ ...total, position: 'fresh' })
    expect(read({ codex_resume: receipt, position: undefined })).toEqual({ ...total, position: undefined })
    expect(read({ codex_resume: {}, input_tokens: '800' })).toEqual({ state: 'unreadable' })
  })

  it('keeps the client total when an optional Claude delivery is damaged or contradictory', () => {
    const total = {
      state: 'measured', scope: 'client_turn', runtime_id: 'r',
      input_tokens: 820, cache_read_input_tokens: 630,
    }
    const item = { id: 'memory_os_recall', action: 'held' }
    const resumed = { mode: 'resume', compacted: true, blocks: [item] }
    const read = (delivery: unknown, extra: Record<string, unknown> = {}) =>
      decodePromptCapture(capture({ client_cache: {
        ...total, claude_code_delivery: delivery, ...extra,
      } })).client_cache
    for (const receipt of [resumed, { mode: 'start', compacted: true }, { mode: 'start_unsaved', compacted: false }]) {
      expect(read(receipt)).toEqual({ ...total, claude_code_delivery: receipt })
    }
    for (const invalid of [
      { ...resumed, blocks: [item, item] }, { ...resumed, mode: 'start' }, { ...resumed, compacted: 1 },
      { ...resumed, blocks: [{ ...item, action: 'future' }] }, { mode: 'resume', compacted: false },
      { ...resumed, system_refresh: 'full' }, { mode: 'unknown' }, null,
    ]) expect(read(invalid)).toEqual(total)
    expect(read(resumed, { codex_start: 'recovery_restart' })).toEqual(total)
    expect(read(resumed, { scope: 'conversation_delta', position: 'resumed',
      codex_resume: { blocks: [item], system_refresh: 'none' } }))
      .toEqual({ ...total, scope: 'conversation_delta', position: 'resumed' })
    expect(read(null, { input_tokens: '820' })).toEqual({ state: 'unreadable' })
  })

  it('matches an ACP delivery to a turn total or a positioned delta without guessing from the runtime id', () => {
    const total = {
      state: 'measured', scope: 'client_turn', runtime_id: 'my-route',
      input_tokens: 820, cache_read_input_tokens: 630,
    }
    const item = { id: 'memory_os_recall', action: 'held' }
    const resume = { mode: 'resume', blocks: [item] }
    const start = { mode: 'start' }
    const fresh = { ...total, scope: 'conversation_delta', position: 'fresh' }
    const resumed = { ...fresh, position: 'resumed' }
    const read = (row: Record<string, unknown>, acp_delivery: unknown, extra = {}) =>
      decodePromptCapture(capture({ client_cache: { ...row, acp_delivery, ...extra } })).client_cache
    for (const [row, receipt] of [[total, resume], [total, start], [fresh, start], [resumed, resume]] as const) {
      expect(read(row, receipt)).toEqual({ ...row, acp_delivery: receipt })
    }
    for (const invalid of [
      { ...resume, blocks: [item, item] }, { ...resume, compacted: true }, { ...resume, mode: 'start' },
      { ...resume, blocks: [{ ...item, action: 'future' }] }, { mode: 'resume' }, { mode: 'start_unsaved' }, null,
    ]) expect(read(total, invalid)).toEqual(total)
    expect(read(total, resume, { claude_code_delivery: { ...resume, compacted: false } })).toEqual(total)
    expect(read(fresh, start, { codex_start: 'binding_changed' })).toEqual(fresh)
    expect(read(resumed, resume, { codex_resume: { blocks: [item], system_refresh: 'none' } })).toEqual(resumed)
    expect(read(fresh, resume)).toEqual(fresh)
    expect(read(resumed, start)).toEqual(resumed)
    const legacy = { ...total, scope: 'conversation_delta' }
    expect(read(legacy, resume)).toEqual(legacy)
    expect(read(total, null, { input_tokens: '820' })).toEqual({ state: 'unreadable' })
  })

  it('counts a change of location only for a confirmed pair', () => {
    const source = indexPayload().entries[1]!
    const placed = (destination: string) => decodePromptCaptureIndex(indexPayload({ entries: [{
      ...source,
      blocks: source.blocks.map(b => b.id === 'active_goals' ? { ...b, destination } : b),
    }] })).entries[0]!
    const system = placed('system_prompt')
    const extra = placed('extra_context')
    const unknown = placed('unverified')
    expect(compareIndexEntries(system, extra).changed).toBe(1)
    expect(compareIndexEntries(unknown, system).changed).toBe(0)
    expect(compareIndexEntries(extra, unknown).changed).toBe(0)
    const different = {
      ...unknown,
      blocks: unknown.blocks.map(b => b.id === 'active_goals' ? { ...b, sha256: '9'.repeat(64) } : b),
    }
    expect(compareIndexEntries(unknown, different).changed).toBe(1)
  })

  it('decodes prompt-capture-index.v1 strictly and compares entries by sha256', () => {
    const page = decodePromptCaptureIndex(indexPayload())
    expect(page.entries).toHaveLength(2)
    const delta = compareIndexEntries(page.entries[1]!, page.entries[0]!)
    expect(delta.added).toBe(1)
    expect(delta.removed).toBe(1)
    expect(delta.changed).toBe(1)
    expect(delta.unchanged).toBe(1)
    expect(delta.deltaBytes).toBe(6)
    expect(delta.byBlock.get('keeper_instructions')?.status).toBe('unchanged')
    expect(delta.byBlock.get('memory_os_recall')?.status).toBe('added')
    expect(delta.byBlock.get('active_goals')?.status).toBe('removed')
    expect(delta.byBlock.get('dynamic_context')?.status).toBe('changed')
    expect(delta.leading).toMatchObject({ count: 1, bytes: 12, before: { id: 'active_goals' } })
    const base = page.entries[1]!
    const [fixed, goal, dynamic] = base.blocks
    const swapped = compareIndexEntries(base, { ...base, blocks: [fixed!, dynamic!, goal!] })
    expect(swapped.leading.count).toBe(1)
    expect(swapped.leading.before?.id).toBe('active_goals')
    expect(swapped.leading.after?.id).toBe('dynamic_context')
    expect(compareIndexEntries(base, base).leading).toEqual({
      count: base.blocks.length, bytes: base.total_block_bytes, before: null, after: null,
    })

    expect(() => decodePromptCaptureIndex(indexPayload({ schema: 'wrong' }))).toThrow()
    const entry = indexPayload().entries[0]!
    expect(() => decodePromptCaptureIndex(indexPayload({ entries: [entry, entry] }))).toThrow()
    expect(() => decodePromptCaptureIndex(indexPayload({ entries: [entry, { ...entry, turn_ref: 'other#8' }] }))).toThrow()
    expect(() => decodePromptCaptureIndex(indexPayload({
      entries: [{ ...entry, total_block_bytes: 30 }, indexPayload().entries[1]],
    }))).toThrow()
    expect(() =>
      decodePromptCaptureIndex(
        indexPayload({
          entries: [{ ...indexPayload().entries[0], blocks: [{ id: 'unknown_id', bytes: 1, sha256: 'a', destination: 'extra_context' }] }],
        }),
      ),
    ).toThrow()
  })

  it('allows a fully shared shorter text but refuses impossible common byte counts', () => {
    const read = (prefix: number, after: number) => decodePromptDiff(diffPayload({ assembled: {
      status: 'changed', from_bytes: 4, to_bytes: after, delta_bytes: after - 4, common_prefix_bytes: prefix,
      from_sha256: 'f'.repeat(64), to_sha256: 'e'.repeat(64), added_lines: 1, removed_lines: 1, hunks: [],
    } })).assembled
    expect(read(4, 5)).toMatchObject({ common_prefix_bytes: 4 })
    expect(read(2, 2)).toMatchObject({ common_prefix_bytes: 2 })
    expect(() => read(3, 2)).toThrow()
    expect(() => read(4, 4)).toThrow()
    expect(() => read(-1, 5)).toThrow()
  })

  it('decodes prompt-diff.v1 strictly and refuses unknown status/line kinds', () => {
    const diff = decodePromptDiff(diffPayload())
    expect(diff.summary.delta_bytes).toBe(6)
    expect(diff.blocks.map((b) => b.status)).toEqual(['unchanged', 'added', 'changed', 'removed'])
    expect(() => decodePromptDiff(diffPayload({ schema: 'wrong' }))).toThrow()
    expect(() =>
      decodePromptDiff(diffPayload({ blocks: [{ status: 'renamed', id: 'dynamic_context' }] })),
    ).toThrow()
    expect(() =>
      decodePromptDiff(diffPayload({ system_prompt: { status: 'mystery' } })),
    ).toThrow()
  })
})
