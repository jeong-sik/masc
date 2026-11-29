import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  normalizeBoardAttachments,
  asNullableIsoTimestamp,
  normalizePendingConfirmation,
  normalizeKeeperApprovalQueueItem,
} from './board'

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

// ================================================================
// asNullableIsoTimestamp
// ================================================================

describe('asNullableIsoTimestamp', () => {
  it('returns null for null', () => {
    expect(asNullableIsoTimestamp(null)).toBeNull()
  })

  it('returns null for undefined', () => {
    expect(asNullableIsoTimestamp(undefined)).toBeNull()
  })

  it('returns trimmed string for valid ISO string', () => {
    expect(asNullableIsoTimestamp('  2026-04-17T12:00:00Z  ')).toBe('2026-04-17T12:00:00Z')
  })

  it('returns null for empty string', () => {
    expect(asNullableIsoTimestamp('')).toBeNull()
  })

  it('returns null for whitespace-only string', () => {
    expect(asNullableIsoTimestamp('   ')).toBeNull()
  })

  it('converts epoch seconds to ISO', () => {
    const result = asNullableIsoTimestamp(1_700_000_000)
    expect(result).not.toBeNull()
  })

  it('converts epoch milliseconds to ISO', () => {
    const result = asNullableIsoTimestamp(1_700_000_000_000)
    expect(result).not.toBeNull()
  })

  it('returns null for NaN', () => {
    expect(asNullableIsoTimestamp(NaN)).toBeNull()
  })

  it('returns null for Infinity', () => {
    expect(asNullableIsoTimestamp(Infinity)).toBeNull()
  })
})

// ================================================================
// normalizePendingConfirmation (board)
// ================================================================

describe('normalizePendingConfirmation (board)', () => {
  const pendingConfirmation = {
    confirm_token: 'tok-1',
    trace_id: 'trace-1',
    actor: 'agent-1',
    action_type: 'keeper_probe',
    target_type: 'keeper',
    target_id: 'janitor',
    payload: {},
    delegated_tool: 'masc_keeper_status',
    created_at: '2026-04-17T12:00:00Z',
    expires_at: null,
  }

  it('returns null for null', () => {
    expect(normalizePendingConfirmation(null)).toBeNull()
  })

  it('returns null when confirm_token is missing', () => {
    expect(normalizePendingConfirmation({ actor: 'a1' })).toBeNull()
  })

  it('extracts confirm_token', () => {
    const result = normalizePendingConfirmation(pendingConfirmation)
    expect(result!.confirm_token).toBe('tok-1')
  })

  it('extracts the complete item', () => {
    const result = normalizePendingConfirmation(pendingConfirmation)
    expect(result!.actor).toBe('agent-1')
    expect(result!.target_id).toBe('janitor')
    expect(result!.delegated_tool).toBe('masc_keeper_status')
  })
})

// ================================================================
// normalizeKeeperApprovalQueueItem
// ================================================================

describe('normalizeKeeperApprovalQueueItem', () => {
  it('returns null for null', () => {
    expect(normalizeKeeperApprovalQueueItem(null)).toBeNull()
  })

  it('returns null when id is missing', () => {
    expect(normalizeKeeperApprovalQueueItem({ keeper_name: 'k', tool_name: 't' })).toBeNull()
  })

  it('returns null when keeper_name is missing', () => {
    expect(normalizeKeeperApprovalQueueItem({ id: '1', tool_name: 't' })).toBeNull()
  })

  it('returns null when tool_name is missing', () => {
    expect(normalizeKeeperApprovalQueueItem({ id: '1', keeper_name: 'k' })).toBeNull()
  })

  // The server writes exactly these members for a pending row without its
  // input (Keeper_approval_queue.pending_entry_json_fields). A stale member
  // left in the allowed list made every live row a violation.
  const serverPendingRow = {
    origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
    continuation_channel: { kind: 'keeper', keeper_name: 'fixture-origin-recipient' },
    id: 'q-live',
    keeper_name: 'janitor',
    tool_name: 'shell_exec',
    input_hash: 'c'.repeat(64),
    sequence: 1,
    requested_at: 1_776_427_200,
    waiting_s: 4,
    turn_id: 12,
    task_id: null,
    goal_id: null,
    summary_status: 'not_requested',
    exact_attempt: { state: 'unbound' },
    summary_attempt_disposition: { code: 'ready' },
    phase: 'queued',
  }

  it('accepts the pending row the server writes', () => {
    expect(normalizeKeeperApprovalQueueItem(serverPendingRow)?.id).toBe('q-live')
  })

  it('retains the actual origin and continuation instead of inferring them from the input', () => {
    const origin = { source: { kind: 'direct_operation', operation_id: 'actual-operation' }, turn_ref: 'actual-trace#3' }
    const continuation_channel = { kind: 'slack', channel_id: 'actual-channel', user_id: 'actor', thread_ts: '123.456' }
    const parsed = normalizeKeeperApprovalQueueItem({ ...serverPendingRow, origin, continuation_channel, input: { post_id: 'invented' }, input_preview: 'Board invented#9' })
    expect(parsed?.origin).toEqual(origin)
    expect(parsed?.continuation_channel).toEqual(continuation_channel)
  })

  it('refuses missing or malformed provenance instead of accepting a partial request', () => {
    for (const key of ['origin', 'continuation_channel']) {
      const missing = Object.fromEntries(Object.entries(serverPendingRow).filter(([field]) => field !== key))
      expect(normalizeKeeperApprovalQueueItem(missing)).toBeNull()
      expect(normalizeKeeperApprovalQueueItem({ ...serverPendingRow, [key]: { kind: 'unknown' } })).toBeNull()
    }
  })

  it('refuses a pending row with a member the server does not write', () => {
    expect(normalizeKeeperApprovalQueueItem({ ...serverPendingRow, goal_ids: [] })).toBeNull()
  })

  it('extracts all fields', () => {
    const result = normalizeKeeperApprovalQueueItem({
      origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
      continuation_channel: { kind: 'keeper', keeper_name: 'fixture-origin-recipient' },
      id: 'q-1',
      keeper_name: 'janitor',
      tool_name: 'shell_exec',
      input_hash: 'a'.repeat(64),
      requested_at: 1_776_427_200,
      waiting_s: 30,
      sequence: 7,
      turn_id: null,
      task_id: null,
      goal_id: null,
      input: { cmd: 'ls' },
      input_preview: 'ls -la',
      phase: 'queued',
      summary_status: 'not_requested',
      exact_attempt: { state: 'unbound' },
      summary_attempt_disposition: { code: 'ready' },
    })
    expect(result!.id).toBe('q-1')
    expect(result!.keeper_name).toBe('janitor')
    expect(result!.tool_name).toBe('shell_exec')
    expect(result!.waiting_s).toBe(30)
    expect(result!.input_preview).toBe('ls -la')
    expect(result!.phase).toBe('queued')
    expect(result!.exact_attempt).toEqual({ state: 'unbound' })
    expect(result!.summary_attempt_disposition).toEqual({ code: 'ready' })
  })

  it('requires phase to be one of the closed queue progression phases', () => {
    const base = {
      origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
      continuation_channel: { kind: 'keeper', keeper_name: 'fixture-origin-recipient' },
      id: 'q-p',
      keeper_name: 'janitor',
      tool_name: 'shell_exec',
      input_hash: 'a'.repeat(64),
      sequence: 1,
      requested_at: 1_776_427_200,
      waiting_s: 30,
      turn_id: null,
      task_id: null,
      goal_id: null,
      summary_status: 'not_requested',
      exact_attempt: { state: 'unbound' },
      summary_attempt_disposition: { code: 'ready' },
    }
    expect(normalizeKeeperApprovalQueueItem(base)).toBeNull()
    expect(normalizeKeeperApprovalQueueItem({ ...base, phase: 'unknown' })).toBeNull()
    for (const phase of ['queued', 'judging', 'human_required', 'blocked'] as const) {
      const item = normalizeKeeperApprovalQueueItem({ ...base, phase })
      expect(item).not.toBeNull()
      expect(item!.phase).toBe(phase)
    }
  })

  const baseItem = {
    origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
    continuation_channel: { kind: 'keeper', keeper_name: 'fixture-origin-recipient' },
    id: 'q-summary',
    keeper_name: 'janitor',
    tool_name: 'shell_exec',
    input_hash: 'a'.repeat(64),
    sequence: 3,
    requested_at: 1_776_427_200,
    waiting_s: 30,
    turn_id: null,
    task_id: null,
    goal_id: null,
    phase: 'queued' as const,
    exact_attempt: { state: 'unbound' },
    summary_attempt_disposition: { code: 'ready' },
  }

  it('parses an available summary into the typed union', () => {
    const result = normalizeKeeperApprovalQueueItem({
      ...baseItem,
      exact_attempt: {
        state: 'bound',
        approval_id: baseItem.id,
        input_hash: baseItem.input_hash,
        sequence: baseItem.sequence,
        slot_id: 'slot-available',
        call_id: 'run-9',
        plan_fingerprint: 'plan-available',
        request_body_sha256: 'b'.repeat(64),
        status: 'completed',
        quarantine_cause: null,
      },
      summary_attempt_disposition: { code: 'settled' },
      summary_status: {
        status: 'available',
        summary: {
          summary_version: 2,
          generated_at: 1_783_123_200,
          model_run_id: 'run-9',
          context_summary: 'This changes the requested target.',
          key_questions: ['Is there a backup?'],
          judgment: 'require_human',
          rationale: 'The requested target needs Human context.',
        },
      },
    })
    expect(result!.summary_status).toEqual({
      status: 'available',
      summary: {
        summary_version: 2,
        generated_at: '2026-07-04T00:00:00.000Z',
        model_run_id: 'run-9',
        context_summary: 'This changes the requested target.',
        key_questions: ['Is there a backup?'],
        judgment: 'require_human',
        rationale: 'The requested target needs Human context.',
      },
    })
  })

  it('parses bare-string pending / not_requested statuses', () => {
    expect(
      normalizeKeeperApprovalQueueItem({ ...baseItem, summary_status: 'pending' })!.summary_status,
    ).toEqual({ status: 'pending' })
    expect(
      normalizeKeeperApprovalQueueItem({ ...baseItem, summary_status: 'not_requested' })!
        .summary_status,
    ).toEqual({ status: 'not_requested' })
  })

  it('parses only the current terminal failed status', () => {
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        exact_attempt: {
          state: 'bound',
          approval_id: baseItem.id,
          input_hash: baseItem.input_hash,
          sequence: baseItem.sequence,
          slot_id: 'slot-failed',
          call_id: 'call-failed',
          plan_fingerprint: 'plan-failed',
          request_body_sha256: 'b'.repeat(64),
          status: 'quarantined',
          quarantine_cause: 'flow_execution_failed',
        },
        summary_attempt_disposition: { code: 'settled' },
        summary_status: {
          status: 'failed',
          reason: 'Auto Judge exact attempt quarantined: flow_execution_failed',
        },
      })!.summary_status,
    ).toEqual({
      status: 'failed',
      reason: 'Auto Judge exact attempt quarantined: flow_execution_failed',
    })
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        exact_attempt: {
          state: 'bound',
          approval_id: baseItem.id,
          input_hash: baseItem.input_hash,
          sequence: baseItem.sequence,
          slot_id: 'slot-failed',
          call_id: 'call-failed',
          plan_fingerprint: 'plan-failed',
          request_body_sha256: 'b'.repeat(64),
          status: 'quarantined',
          quarantine_cause: 'flow_execution_failed',
        },
        summary_attempt_disposition: { code: 'settled' },
        summary_status: {
          status: 'failed',
          reason: 'Auto Judge exact attempt quarantined: cancellation',
        },
      }),
    ).toBeNull()
    // `retryable` left the wire contract with #26094: the OCaml producer no
    // longer writes it, so any occurrence — either value — is a stale or
    // hand-edited payload and rejects the row.
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        summary_status: { status: 'failed', reason: 'provider down', retryable: false },
      }),
    ).toBeNull()
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        summary_status: { status: 'failed', reason: 'provider down', retryable: true },
      }),
    ).toBeNull()
  })

  it('parses exact attempt and blocked disposition without defaults', () => {
    const result = normalizeKeeperApprovalQueueItem({
      ...baseItem,
      exact_attempt: {
        state: 'bound',
        approval_id: baseItem.id,
        input_hash: baseItem.input_hash,
        sequence: 3,
        slot_id: 'slot-3',
        call_id: 'call-3',
        plan_fingerprint: 'plan-3',
        request_body_sha256: 'b'.repeat(64),
        status: 'released_recovery_required',
        quarantine_cause: null,
      },
      summary_attempt_disposition: {
        code: 'persistence_uncertain',
        operator_detail: 'Exact-output terminalization durability is not confirmed.',
      },
      summary_status: 'pending',
    })
    expect(result!.exact_attempt).toMatchObject({
      state: 'bound',
      slot_id: 'slot-3',
      status: 'released_recovery_required',
    })
    expect(result!.summary_attempt_disposition).toEqual({
      code: 'persistence_uncertain',
      operator_detail: 'Exact-output terminalization durability is not confirmed.',
    })
  })

  it('preserves the exact durable pre-worker block code and detail', () => {
    const result = normalizeKeeperApprovalQueueItem({
      ...baseItem,
      summary_attempt_disposition: {
        code: 'pre_worker_unavailable',
        reason_code: 'auto_judge_unavailable',
        operator_detail: 'Auto Judge unavailable: server root switch is not installed',
      },
      summary_status: 'pending',
    })

    expect(result!.summary_attempt_disposition).toEqual({
      code: 'pre_worker_unavailable',
      reason_code: 'auto_judge_unavailable',
      operator_detail: 'Auto Judge unavailable: server root switch is not installed',
    })
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        summary_attempt_disposition: {
          code: 'pre_worker_unavailable',
          reason_code: 'unknown',
          operator_detail: 'lost authority',
        },
        summary_status: 'pending',
      }),
    ).toBeNull()
  })

  it('rejects unknown queue-row authority fields', () => {
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        summary_status: 'pending',
        summary_attempt_authority: 'ready',
      }),
    ).toBeNull()
  })

  it('rejects restart-only exact states from in-flight rows', () => {
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        exact_attempt: {
          state: 'bound',
          approval_id: baseItem.id,
          input_hash: baseItem.input_hash,
          sequence: baseItem.sequence,
          slot_id: 'slot-restart-only',
          call_id: 'call-restart-only',
          plan_fingerprint: 'plan-restart-only',
          request_body_sha256: 'b'.repeat(64),
          status: 'released_recovery_required',
          quarantine_cause: null,
        },
        summary_attempt_disposition: { code: 'in_flight' },
        summary_status: 'pending',
      }),
    ).toBeNull()
  })

  it('rejects absent or malformed current queue state without fabricating defaults', () => {
    expect(normalizeKeeperApprovalQueueItem({ ...baseItem, summary_status: undefined })).toBeNull()
    expect(
      normalizeKeeperApprovalQueueItem({ ...baseItem, summary_status: 'garbage' }),
    ).toBeNull()
    expect(
      normalizeKeeperApprovalQueueItem({ ...baseItem, summary_status: { status: 'weird' } }),
    ).toBeNull()
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        exact_attempt: {
          state: 'bound',
          approval_id: baseItem.id,
          input_hash: baseItem.input_hash,
          sequence: baseItem.sequence,
          slot_id: 'slot-old-summary',
          call_id: 'run-old-summary',
          plan_fingerprint: 'plan-old-summary',
          request_body_sha256: 'b'.repeat(64),
          status: 'completed',
          quarantine_cause: null,
        },
        summary_attempt_disposition: { code: 'settled' },
        summary_status: {
          status: 'available',
          summary: {
            summary_version: 1,
            generated_at: 1_783_123_200,
            model_run_id: 'run-old-summary',
            context_summary: 'Old schema.',
            key_questions: [],
            judgment: 'require_human',
            rationale: 'Old schema.',
          },
        },
      }),
    ).toBeNull()
    // available with an empty summary body carries no operator value -> null
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        summary_status: { status: 'available', summary: { context_summary: '  ' } },
      }),
    ).toBeNull()
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        summary_status: {
          status: 'failed',
          reason: 'summary generation failed',
          retryable: false,
          unknown_status_field: true,
        },
      }),
    ).toBeNull()
    expect(
      normalizeKeeperApprovalQueueItem({
        ...baseItem,
        summary_status: {
          status: 'available',
          summary: {
            summary_version: 2,
            generated_at: 1_783_123_200,
            model_run_id: 'run-summary-drift',
            context_summary: 'Current summary.',
            key_questions: [],
            judgment: 'require_human',
            rationale: 'Current rationale.',
            unknown_summary_field: true,
          },
        },
      }),
    ).toBeNull()
  })
})

describe('normalizeBoardAttachments', () => {
  it('decodes video and YouTube URLs and rejects an unknown kind', () => {
    const video = { kind: 'video', url: 'https://cdn.example.com/b.mp4' }
    const youtube = { kind: 'youtube', url: 'https://youtu.be/abc123def45' }
    const unknown = { kind: 'hologram', url: 'https://cdn.example.com/a.png' }

    expect(normalizeBoardAttachments([video, youtube, unknown])).toEqual([
      { ok: true, attachment: { kind: 'video', source: { kind: 'url', url: video.url } } },
      { ok: true, attachment: { kind: 'youtube', source: { kind: 'url', url: youtube.url } } },
      { ok: false, raw: unknown },
    ])
  })

  it('distinguishes a malformed attachments field from an absent one', () => {
    expect(normalizeBoardAttachments('not-a-list')).toEqual([{ ok: false, raw: 'not-a-list' }])
    expect(normalizeBoardAttachments(undefined)).toBeUndefined()
  })

  it('decodes a typed HTTPS image and an artifact reference', () => {
    const sha256 = 'a'.repeat(64)
    expect(normalizeBoardAttachments([
      { kind: 'image', url: 'https://cdn.example.com/a.png' },
      { kind: 'external_link', artifact: { _blob: {
        sha256, bytes: 12, mime: 'application/octet-stream', preview: '',
      } } },
    ])).toEqual([
      { ok: true, attachment: { kind: 'image', source: {
        kind: 'url', url: 'https://cdn.example.com/a.png',
      } } },
      { ok: true, attachment: { kind: 'external_link', source: {
        kind: 'artifact', sha256, bytes: 12, mime: 'application/octet-stream',
      } } },
    ])
  })

  it('shows a failure card for old untyped entries, including HTTPS ones', () => {
    const old = {
      id: 'a-old', kind: 'image', origin_url: 'https://cdn.example.com/old.png',
      origin_name: 'old.png', origin_size_bytes: 12, created_at: 1,
    }
    expect(normalizeBoardAttachments([
      old,
      { ...old, origin_url: 'http://example.com/old.png' },
    ])).toEqual([
      { ok: false, raw: old },
      { ok: false, raw: { ...old, origin_url: 'http://example.com/old.png' } },
    ])
  })

  it('passes an optional name through on url and artifact entries', () => {
    const sha256 = 'a'.repeat(64)
    expect(normalizeBoardAttachments([
      { kind: 'image', url: 'https://cdn.example.com/a.png', name: 'a.png' },
      { kind: 'external_link', name: 'trace.log', artifact: { _blob: {
        sha256, bytes: 12, mime: 'text/plain', preview: '',
      } } },
    ])).toEqual([
      { ok: true, attachment: { kind: 'image', source: {
        kind: 'url', url: 'https://cdn.example.com/a.png', name: 'a.png',
      } } },
      { ok: true, attachment: { kind: 'external_link', source: {
        kind: 'artifact', sha256, bytes: 12, mime: 'text/plain', name: 'trace.log',
      } } },
    ])
  })

  it('reads the file, audio, score and midi kinds the handler stores', () => {
    const artifact = { _blob: { sha256: 'b'.repeat(64), bytes: 3, mime: 'audio/midi', preview: '' } }
    const kinds = ['file', 'audio', 'score', 'midi']
    expect(
      normalizeBoardAttachments(kinds.map((kind) => ({ kind, artifact })))
        ?.map((entry) => (entry.ok ? entry.attachment.kind : null)),
    ).toEqual(kinds)
  })

  it('shows a failure card for an entry whose name is not a string', () => {
    const entry = { kind: 'image', url: 'https://cdn.example.com/a.png', name: 42 }
    expect(normalizeBoardAttachments([entry])).toEqual([{ ok: false, raw: entry }])
  })
})
