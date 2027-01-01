import { describe, expect, it } from 'vitest'
import {
  decodeKeeperReplyEvidence,
  decodeProviderInputPart,
  decodeReplyProviderInputPart,
  decodeProviderInputSnapshot,
  type ProviderInputPart,
} from './dashboard-provider-input'

const systemPrompt = 'exact system prompt'

function payload(overrides: Record<string, unknown> = {}) {
  return {
    dashboard_surface: '/api/v1/keepers/:name/provider-input',
    schema: 'masc.provider-input-manifest.v1',
    keeper: 'albini',
    trace_id: 'trace-one',
    absolute_turn: 7,
    turn_ref: 'trace-one#7',
    runtime_profile: 'local',
    captured_at: 1_788_220_000.125,
    wire: {
      phase: 'Pre_dispatch_serialization',
      capture_id: 'capture-7',
      provider: 'openai-compatible',
      model: 'model-seven',
      http_codec: 'responses',
      stream: true,
      body_bytes: 8192,
      body_sha256: 'a'.repeat(64),
    },
    parts: [
      {
        index: 0,
        kind: 'system_prompt',
        bytes: new TextEncoder().encode(systemPrompt).length,
        sha256: 'b'.repeat(64),
      },
      { index: 1, kind: 'message', role: 'user', bytes: 42, sha256: 'c'.repeat(64) },
      { index: 2, kind: 'tool_schema', name: 'masc_status', bytes: 64, sha256: 'd'.repeat(64) },
    ],
    ...overrides,
  }
}

const promptPart: ProviderInputPart = {
  kind: 'system_prompt',
  index: 0,
  bytes: new TextEncoder().encode(systemPrompt).length,
  sha256: 'b'.repeat(64),
}

function partPayload(overrides: Record<string, unknown> = {}) {
  return {
    dashboard_surface: '/api/v1/keepers/:name/provider-input/part',
    schema: 'masc.provider-input-part.v1',
    keeper: 'albini',
    turn_ref: 'trace-one#7',
    part: { index: 0, kind: 'system_prompt', bytes: promptPart.bytes, sha256: 'b'.repeat(64) },
    text: systemPrompt,
    ...overrides,
  }
}

describe('keeper provider input', () => {
  it('decodes the exact turn, wire digest, and the listed parts', () => {
    expect(decodeProviderInputSnapshot(payload())).toMatchObject({
      keeper: 'albini',
      traceId: 'trace-one',
      absoluteTurn: 7,
      turnRef: 'trace-one#7',
      wire: {
        provider: 'openai-compatible',
        model: 'model-seven',
        bodyBytes: 8192,
        bodySha256: 'a'.repeat(64),
      },
      parts: [
        { kind: 'system_prompt', index: 0 },
        { kind: 'message', index: 1, role: 'user' },
        { kind: 'tool_schema', index: 2, name: 'masc_status' },
      ],
    })
  })

  it('recognizes only a well-formed binding to the generating request', () => {
    expect(decodeProviderInputSnapshot(payload())?.replyRequest).toBeNull()
    expect(decodeProviderInputSnapshot(payload({ reply_request: { node_id: 'request-3' } }))?.replyRequest)
      .toEqual({ nodeId: 'request-3' })
    expect(decodeProviderInputSnapshot(payload({ reply_request: { node_id: '' } }))).toBeNull()
    expect(decodeProviderInputSnapshot(payload({ reply_request: { node_id: 'request-3', guessed: true } }))).toBeNull()
  })

  it('accepts serialized row evidence only from an exact captured reply', () => {
    const [system, message, tool] = payload().parts
    const parts = [system, message, { ...message, index: 2, role: 'tool' }, { ...tool, index: 3 }]
    const manifest = payload({ parts, wire: { ...payload().wire, http_codec: 'anthropic-messages' },
      reply_request: { node_id: 'request-3' } })
    const exact = (input: ReturnType<typeof payload>) => decodeKeeperReplyEvidence({
      schema: 'masc.keeper-reply-evidence.v1',
      keeper: manifest.keeper,
      reply_id: 'reply-9',
      turn_ref: manifest.turn_ref,
      status: 'captured',
      manifest: input,
    }, manifest.keeper, 'reply-9')
    const withRows = (wire_message_rows: unknown) => ({ ...manifest, wire_message_rows })

    expect(exact(withRows([[0, 1]]))).toMatchObject({ snapshot: { wireMessageRows: [[0, 1]] } })
    expect(exact(withRows([[0], [1]]))).toMatchObject({ snapshot: { wireMessageRows: [[0], [1]] } })
    expect(exact(withRows([]))).toMatchObject({ snapshot: { wireMessageRows: [] } })
    expect(decodeProviderInputSnapshot(withRows([[0, 1]]))).toBeNull()
    const layout = { history_length: 2, system_prefix: true, source_by_row: [0, 1, 1] }
    for (const http_codec of ['openai-chat', 'glm-chat']) {
      const chat = (data: unknown) => exact({
        ...withRows(data), wire: { ...manifest.wire, http_codec },
      })
      expect(chat({ chat: layout })).toMatchObject({ snapshot: { wireMessageRows: [[], [0], [1], [1]] } })
      expect(chat({ chat: { ...layout, system_prefix: false, source_by_row: [1, 1] } }))
        .toMatchObject({ snapshot: { wireMessageRows: [[1], [1]] } })
      for (const invalid of [
        [[0], [1]], { chat: { ...layout, history_length: 3 } }, { other: layout }, { chat: layout, extra: true },
        { chat: { ...layout, extra: true } }, { chat: { ...layout, system_prefix: 1 } },
        ...[[0, 0], [1, 0], [2], [-1], [0.5], ['1']].map(source_by_row => ({ chat: { ...layout, source_by_row } })),
      ]) {
        const decoded = chat(invalid)
        expect(decoded?.status).toBe('captured')
        expect(decoded?.status === 'captured' && decoded.snapshot).not.toHaveProperty('wireMessageRows')
      }
    }
    const malformed = [{ chat: layout }, null, {}, [0], [[]], [[0, 0]], [[0], [0]], [[1], [0]], [[-1]], [[1.5]], [[2]]]
    for (const input of [manifest, ...malformed.map(withRows)]) {
      const decoded = exact(input)
      expect(decoded?.status).toBe('captured')
      expect(decoded?.status === 'captured' && decoded.snapshot).not.toHaveProperty('wireMessageRows')
    }
  })

  it('keeps recorded message origin separate from role and checks it on exact part read', () => {
    const [prompt, legacyMessage, schema] = payload().parts
    const runtimeMessage = { ...legacyMessage!, origin: 'system_context' }
    const snapshot = decodeProviderInputSnapshot(payload({ parts: [prompt, runtimeMessage, schema] }))
    expect(snapshot?.parts[1]).toMatchObject({ role: 'user', origin: 'system_context' })
    expect(decodeProviderInputSnapshot(payload())?.parts[1]).not.toHaveProperty('origin')
    expect(decodeProviderInputSnapshot(payload({
      parts: [prompt, { ...runtimeMessage, origin: 'guessed' }, schema],
    }))).toBeNull()
    expect(decodeProviderInputSnapshot(payload({
      parts: [{ ...prompt, origin: 'system_context' }, runtimeMessage, schema],
    }))).toBeNull()

    const part = snapshot!.parts[1]!
    const text = 'a'.repeat(part.bytes)
    const expected = { keeper: snapshot!.keeper, turnRef: snapshot!.turnRef, part }
    expect(decodeProviderInputPart(partPayload({ part: runtimeMessage, text }), expected)).toBe(text)
    expect(decodeProviderInputPart(partPayload({ part: legacyMessage, text }), expected)).toBeNull()
    expect(decodeProviderInputPart(partPayload({ part: { ...runtimeMessage, origin: 'outside_context' }, text }), expected)).toBeNull()
  })

  it('decodes bound automatic memory with exact identities and treats absent proof as unknown', () => {
    const reply_request = { node_id: 'request-3' }
    const memoryId = 'sha256:' + 'e'.repeat(64)
    const factVersion = 'sha256:' + 'f'.repeat(64)
    const digest = { part_index: 1, snapshot_revision: 42, facts: [{ memory_id: memoryId, fact_version: factVersion }] }

    expect(decodeProviderInputSnapshot(payload({ reply_request }))?.automaticMemoryDigest).toBeNull()
    expect(decodeProviderInputSnapshot(payload({ reply_request, automatic_memory_digest: null }))?.automaticMemoryDigest).toBeNull()
    expect(decodeProviderInputSnapshot(payload({ reply_request, automatic_memory_digest: digest }))?.automaticMemoryDigest)
      .toEqual({ partIndex: 1, snapshotRevision: 42, facts: [{ memoryId, factVersion }] })
    expect(decodeProviderInputSnapshot(payload({ automatic_memory_digest: digest }))).toBeNull()
    for (const malformed of [
      { ...digest, snapshot_revision: -1 },
      { ...digest, part_index: -1 },
      { ...digest, part_index: 0 },
      { ...digest, part_index: 1.5 },
      { ...digest, part_index: 2 },
      { ...digest, part_index: 3 },
      { ...digest, facts: [] },
      { ...digest, facts: [{ memory_id: memoryId, fact_version: 'unknown' }] },
      { ...digest, facts: [{ memory_id: memoryId, fact_version: factVersion, turn_ref: 'fabricated#2' }] },
    ]) {
      expect(decodeProviderInputSnapshot(payload({ reply_request, automatic_memory_digest: malformed }))).toBeNull()
    }
    const parts = payload().parts
    expect(decodeProviderInputSnapshot(payload({
      reply_request,
      automatic_memory_digest: digest,
      parts: [parts[0], { ...parts[1], role: 'assistant' }, parts[2]],
    }))).toBeNull()
    expect(decodeProviderInputSnapshot(payload({
      reply_request,
      automatic_memory_digest: { snapshot_revision: 42, facts: digest.facts },
    }))).toBeNull()
  })

  it('decodes only ordered identity rows on a bound World recall input part', () => {
    const reply_request = { node_id: 'request-3' }
    const facts = [
      { fact_id: 'wf-' + 'f'.repeat(24), revision: 3, updated_seq: 89 },
      { fact_id: 'wf-' + 'b'.repeat(24), revision: 5, updated_seq: 120 },
    ]
    const recall = { part_index: 1, facts }
    expect(decodeProviderInputSnapshot(payload({ reply_request }))?.automaticWorldRecall).toBeNull()
    expect(decodeProviderInputSnapshot(payload({ reply_request, automatic_world_recall: null }))?.automaticWorldRecall).toBeNull()
    expect(decodeProviderInputSnapshot(payload({ reply_request, automatic_world_recall: recall }))?.automaticWorldRecall)
      .toEqual({ partIndex: 1, facts: [
        { factId: facts[0]?.fact_id, revision: 3, updatedSeq: 89 },
        { factId: facts[1]?.fact_id, revision: 5, updatedSeq: 120 },
      ] })
    expect(decodeProviderInputSnapshot(payload({ automatic_world_recall: recall }))).toBeNull()
    for (const malformed of [
      { ...recall, part_index: 0 },
      { ...recall, part_index: 2 },
      { ...recall, facts: [] },
      { ...recall, facts: [facts[0], { ...facts[0], revision: 4 }] },
      { ...recall, facts: [{ ...facts[0], fact_id: 'private-identifier' }] },
      { ...recall, facts: [{ ...facts[0], updated_seq: 0 }] },
      { ...recall, facts: [{ ...facts[0], revision: 2.5 }] },
      { ...recall, facts: [{ ...facts[0], claim: 'A historical claim does not belong in the manifest.' }] },
    ]) {
      expect(decodeProviderInputSnapshot(payload({ reply_request, automatic_world_recall: malformed }))).toBeNull()
    }
    expect(decodeProviderInputSnapshot(payload({
      reply_request, automatic_world_recall: recall,
      automatic_memory_digest: {
        part_index: 1, snapshot_revision: 42,
        facts: [{ memory_id: 'sha256:' + 'e'.repeat(64), fact_version: 'sha256:' + 'f'.repeat(64) }],
      },
    }))).toBeNull()
  })

  it('rejects a parts list with a missing index or a part carrying text', () => {
    const parts = payload().parts
    expect(decodeProviderInputSnapshot(payload({ parts: [parts[0], parts[2]] }))).toBeNull()
    expect(decodeProviderInputSnapshot(payload({
      parts: [{ ...parts[0], text: systemPrompt }, parts[1], parts[2]],
    }))).toBeNull()
  })

  it('rejects a turn_ref that disagrees with trace_id and absolute_turn', () => {
    expect(decodeProviderInputSnapshot(payload({ turn_ref: 'trace-one#8' }))).toBeNull()
  })

  it('rejects unknown fields and a malformed wire digest', () => {
    expect(decodeProviderInputSnapshot(payload({ fabricated_context: 'no' }))).toBeNull()
    expect(decodeProviderInputSnapshot(payload({
      wire: {
        ...(payload().wire as Record<string, unknown>),
        body_sha256: 'short',
      },
    }))).toBeNull()
  })

  it('reads one part as the bytes the list named', () => {
    const expected = { keeper: 'albini', turnRef: 'trace-one#7', part: promptPart }
    expect(decodeProviderInputPart(partPayload(), expected)).toBe(systemPrompt)
    expect(decodeProviderInputPart(partPayload({ text: 'exact system prompt!' }), expected)).toBeNull()
    expect(decodeProviderInputPart(partPayload({ turn_ref: 'trace-one#8' }), expected)).toBeNull()
    expect(decodeProviderInputPart(partPayload({ keeper: 'other' }), expected)).toBeNull()
    expect(decodeProviderInputPart(partPayload({
      part: { index: 1, kind: 'message', role: 'user', bytes: promptPart.bytes, sha256: 'b'.repeat(64) },
    }), expected)).toBeNull()
  })

  it('reads opt-in search evidence only for the named tool part', () => {
    const toolPart: ProviderInputPart = { ...promptPart, kind: 'message', role: 'tool' }
    const body = partPayload({ part: toolPart, memory_search_tool_use_id: 'search-call' })
    const expected = { keeper: 'albini', turnRef: 'trace-one#7', part: toolPart }
    expect(decodeReplyProviderInputPart(body, expected)).toEqual({ text: systemPrompt, memorySearchToolUseId: 'search-call' })
    expect(decodeReplyProviderInputPart(partPayload({ part: toolPart }), expected))
      .toEqual({ text: systemPrompt, memorySearchToolUseId: null })
    expect(decodeProviderInputPart(body, expected)).toBeNull()
    expect(decodeReplyProviderInputPart({ ...body, turn_ref: 'trace-one#8' }, expected)).toBeNull()
    expect(decodeReplyProviderInputPart({ ...body, memory_search_tool_use_id: ' ' }, expected)).toBeNull()
    expect(decodeReplyProviderInputPart({ ...body, part: promptPart }, { ...expected, part: promptPart })).toBeNull()
  })
})
