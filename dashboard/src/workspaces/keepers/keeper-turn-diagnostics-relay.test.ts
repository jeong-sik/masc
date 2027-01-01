import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { resetAuthStateForTests } from '../../core/auth'
import {
  parseProviderInputManifestGql,
  parseProviderInputPartGql,
  parseTurnRecordGql,
  parseTurnTranscriptGql,
  providerInputManifestRelayData,
  providerInputManifestRelayNotFound,
  providerInputManifestRelayUnavailable,
  providerInputPartRelayData,
  providerInputPartRelayInvalidIndex,
  providerInputPartRelayNotFound,
  providerInputPartRelayUnavailable,
  turnRecordRelayData,
  turnRecordRelayNotFound,
  turnRecordRelayUnavailable,
  turnTranscriptRelayData,
  turnTranscriptRelayUnavailable,
} from '../../test-support/turn-diagnostics-graphql'
import {
  fetchKeeperProviderInputPartRelay,
  fetchKeeperProviderInputRelay,
  fetchKeeperTurnRecordRelay,
  fetchKeeperTurnTranscriptRelay,
} from './keeper-turn-diagnostics-relay'
import type { ProviderInputPart } from '../../api/dashboard-provider-input'

const fixtureTurnRecord = JSON.parse(
  readFileSync(resolve(__dirname, '../../api/fixtures/turn-record-writer.jsonl'), 'utf8')
    .split('\n')[0]!,
) as Record<string, unknown>

const jsonRes = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })

afterEach(() => {
  resetAuthStateForTests()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('keeper-turn-diagnostics-relay (Query.keeperTurnDiagnostics)', () => {
  it('decodes turnRecord Ready, NotFound (404), Unavailable (503), FORBIDDEN (403), and rejects mismatches', async () => {
    const keeper = 'diag-alpha'
    const turnRef = 'trace-1#7'
    const record = {
      ...fixtureTurnRecord,
      keeper,
      trace_id: 'trace-1',
      absolute_turn: 7,
      turn_ref: turnRef,
      prompt_capture_id: 'c'.repeat(64),
      turn_ref_status: 'multiple',
    }
    const cacheHeaders: Array<RequestCache | undefined> = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      cacheHeaders.push(init?.cache)
      const parsed = parseTurnRecordGql(input, init)
      expect(new URL(String(input), 'http://localhost').searchParams.getAll('keeperInputPreparation'))
        .toEqual(['promptCaptureId'])
      expect(new URL(String(input), 'http://localhost').searchParams.getAll('keeperTurnEvidence'))
        .toEqual(['retained'])
      expect(parsed).toEqual({ keeper, turnRef })
      return jsonRes(turnRecordRelayData(keeper, turnRef, record))
    }))

    const ready = await fetchKeeperTurnRecordRelay(keeper, turnRef)
    expect(ready.ok).toBe(true)
    if (ready.ok) {
      expect(ready.value.keeper).toBe(keeper)
      expect(ready.value.turn_ref).toBe(turnRef)
      expect(ready.value.turn_ref_status).toBe('multiple')
      expect(ready.value.prompt_capture_id).toBe(record.prompt_capture_id)
    }
    expect(cacheHeaders).toEqual(['no-store'])

    vi.stubGlobal('fetch', vi.fn(async () => jsonRes(turnRecordRelayNotFound(keeper, turnRef, 'absent'))))
    const missing = await fetchKeeperTurnRecordRelay(keeper, turnRef)
    expect(missing.ok).toBe(false)
    if (!missing.ok) {
      expect(missing.error.kind).toBe('not_found')
      expect(missing.error.status).toBe(404)
      expect(missing.error.retryable).toBe(false)
    }

    vi.stubGlobal('fetch', vi.fn(async () => jsonRes(turnRecordRelayUnavailable(keeper, turnRef, 'io failed'))))
    const unavail = await fetchKeeperTurnRecordRelay(keeper, turnRef)
    expect(unavail.ok).toBe(false)
    if (!unavail.ok) {
      expect(unavail.error.kind).toBe('server')
      expect(unavail.error.status).toBe(503)
      expect(unavail.error.retryable).toBe(true)
    }

    vi.stubGlobal('fetch', vi.fn(async () => jsonRes({
      data: null,
      errors: [{ message: 'caller is not authorized for this Keeper', extensions: { code: 'FORBIDDEN' } }],
    })))
    const denied = await fetchKeeperTurnRecordRelay(keeper, turnRef)
    expect(denied.ok).toBe(false)
    if (!denied.ok) {
      expect(denied.error.kind).toBe('forbidden')
      expect(denied.error.status).toBe(403)
      expect(denied.error.retryable).toBe(false)
    }

    vi.stubGlobal('fetch', vi.fn(async () => jsonRes(turnRecordRelayData('other-keeper', turnRef, record))))
    const mismatch = await fetchKeeperTurnRecordRelay(keeper, turnRef)
    expect(mismatch.ok).toBe(false)
    if (!mismatch.ok) expect(mismatch.error.kind).toBe('decode')
  })

  it('decodes turnTranscript Ready and Unavailable (503 retryable)', async () => {
    const keeper = 'diag-alpha'
    const turnRef = 'trace-1#8'
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      expect(parseTurnTranscriptGql(input, init)).toEqual({ keeper, turnRef })
      return jsonRes(turnTranscriptRelayData(keeper, turnRef, {
        found: true,
        user: [{ role: 'user', content: 'question', ts: 100 }],
        assistant: [{ role: 'assistant', content: 'answer', ts: 101 }],
      }))
    }))
    const ready = await fetchKeeperTurnTranscriptRelay(keeper, turnRef)
    expect(ready.ok).toBe(true)
    if (ready.ok) {
      expect(ready.value.found).toBe(true)
      expect(ready.value.user[0]?.content).toBe('question')
      expect(ready.value.assistant[0]?.content).toBe('answer')
    }

    vi.stubGlobal('fetch', vi.fn(async () => jsonRes(turnTranscriptRelayUnavailable(keeper, turnRef, 'chat io'))))
    const unavail = await fetchKeeperTurnTranscriptRelay(keeper, turnRef)
    expect(unavail.ok).toBe(false)
    if (!unavail.ok) {
      expect(unavail.error.kind).toBe('server')
      expect(unavail.error.status).toBe(503)
      expect(unavail.error.retryable).toBe(true)
    }
  })

  it('decodes providerInputManifest Ready (without dashboard_surface), NotFound (404), and Unavailable (503)', async () => {
    const keeper = 'diag-alpha'
    const turnRef = 'trace-1#9'
    const manifest = {
      schema: 'masc.provider-input-manifest.v1',
      keeper,
      trace_id: 'trace-1',
      absolute_turn: 9,
      turn_ref: turnRef,
      runtime_profile: 'local',
      captured_at: 1_795_000_000.5,
      wire: {
        phase: 'Pre_dispatch_serialization',
        capture_id: null,
        provider: 'openai-compatible',
        model: 'fixture-model',
        http_codec: 'responses',
        stream: true,
        body_bytes: 512,
        body_sha256: 'a'.repeat(64),
      },
      parts: [{ index: 0, kind: 'system_prompt', bytes: 5, sha256: 'b'.repeat(64) }],
    }
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      expect(parseProviderInputManifestGql(input, init)).toEqual({
        keeper,
        turnRef,
        includeReplyEvidence: true,
      })
      return jsonRes(providerInputManifestRelayData(keeper, turnRef, manifest))
    }))
    const ready = await fetchKeeperProviderInputRelay(keeper, turnRef)
    expect(ready.ok).toBe(true)
    if (ready.ok) {
      expect(ready.value.wire.model).toBe('fixture-model')
      expect(ready.value.parts).toHaveLength(1)
    }

    // GraphQL payload must NOT carry REST-only dashboard_surface key
    vi.stubGlobal('fetch', vi.fn(async () => jsonRes({
      data: {
        keeperTurnDiagnostics: {
          keeper,
          turnRef,
          providerInputManifest: {
            __typename: 'KeeperProviderInputManifestReady',
            manifestJson: JSON.stringify({ ...manifest, dashboard_surface: '/api/v1/keepers/:name/provider-input' }),
          },
        },
      },
    })))
    const unexpectedSurface = await fetchKeeperProviderInputRelay(keeper, turnRef)
    expect(unexpectedSurface.ok).toBe(false)
    if (!unexpectedSurface.ok) expect(unexpectedSurface.error.kind).toBe('decode')

    vi.stubGlobal('fetch', vi.fn(async () => jsonRes(providerInputManifestRelayNotFound(keeper, turnRef))))
    const missing = await fetchKeeperProviderInputRelay(keeper, turnRef)
    expect(missing.ok).toBe(false)
    if (!missing.ok) {
      expect(missing.error.kind).toBe('not_found')
      expect(missing.error.status).toBe(404)
      expect(missing.error.retryable).toBe(false)
    }

    vi.stubGlobal('fetch', vi.fn(async () => jsonRes(providerInputManifestRelayUnavailable(keeper, turnRef))))
    const unavail = await fetchKeeperProviderInputRelay(keeper, turnRef)
    expect(unavail.ok).toBe(false)
    if (!unavail.ok) {
      expect(unavail.error.kind).toBe('server')
      expect(unavail.error.status).toBe(503)
      expect(unavail.error.retryable).toBe(true)
    }
  })

  it('decodes providerInputPart Ready (plain + replyEvidence), InvalidIndex (400), NotFound (404), and Unavailable (503)', async () => {
    const keeper = 'diag-alpha'
    const turnRef = 'trace-1#10'
    const text = 'hello'
    const part: ProviderInputPart = {
      index: 0,
      kind: 'message',
      role: 'tool',
      bytes: new TextEncoder().encode(text).length,
      sha256: 'c'.repeat(64),
    }

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      expect(parseProviderInputPartGql(input, init)).toEqual({
        keeper,
        turnRef,
        index: 0,
        includeReplyEvidence: false,
      })
      return jsonRes(providerInputPartRelayData(keeper, turnRef, {
        schema: 'masc.provider-input-part.v1',
        keeper,
        turn_ref: turnRef,
        part,
        text,
      }))
    }))
    const plain = await fetchKeeperProviderInputPartRelay(keeper, turnRef, part)
    expect(plain.ok).toBe(true)
    if (plain.ok) expect(plain.value).toBe(text)

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      expect(parseProviderInputPartGql(input, init)).toEqual({
        keeper,
        turnRef,
        index: 0,
        includeReplyEvidence: true,
      })
      return jsonRes(providerInputPartRelayData(keeper, turnRef, {
        schema: 'masc.provider-input-part.v1',
        keeper,
        turn_ref: turnRef,
        part,
        text,
        memory_search_tool_use_id: 'toolu_123',
      }))
    }))
    const withEvidence = await fetchKeeperProviderInputPartRelay(keeper, turnRef, part, undefined, true)
    expect(withEvidence.ok).toBe(true)
    if (withEvidence.ok) {
      expect(withEvidence.value).toEqual({ text, memorySearchToolUseId: 'toolu_123' })
    }

    vi.stubGlobal('fetch', vi.fn(async () => jsonRes(providerInputPartRelayInvalidIndex(keeper, turnRef, 'invalid index: -1'))))
    const badIdx = await fetchKeeperProviderInputPartRelay(keeper, turnRef, part)
    expect(badIdx.ok).toBe(false)
    if (!badIdx.ok) {
      expect(badIdx.error.kind).toBe('validation')
      expect(badIdx.error.status).toBe(400)
      expect(badIdx.error.retryable).toBe(false)
    }

    vi.stubGlobal('fetch', vi.fn(async () => jsonRes(providerInputPartRelayNotFound(keeper, turnRef))))
    const missing = await fetchKeeperProviderInputPartRelay(keeper, turnRef, part)
    expect(missing.ok).toBe(false)
    if (!missing.ok) {
      expect(missing.error.kind).toBe('not_found')
      expect(missing.error.status).toBe(404)
      expect(missing.error.retryable).toBe(false)
    }

    vi.stubGlobal('fetch', vi.fn(async () => jsonRes(providerInputPartRelayUnavailable(keeper, turnRef))))
    const unavail = await fetchKeeperProviderInputPartRelay(keeper, turnRef, part)
    expect(unavail.ok).toBe(false)
    if (!unavail.ok) {
      expect(unavail.error.kind).toBe('server')
      expect(unavail.error.status).toBe(503)
      expect(unavail.error.retryable).toBe(true)
    }
  })
})
