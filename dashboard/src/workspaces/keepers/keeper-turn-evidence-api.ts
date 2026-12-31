/** What a turn left behind: its records, tool calls, provider input, reply evidence, raw traces and checkpoints. */

import { callWindowParams, readCallWindow, type TimelinePeriod } from './connector-call-window'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import {
  decodeKeeperReplyEvidence,
  decodeKeeperReplyEvidencePart,
  decodeProviderInputPart,
  decodeProviderInputSnapshot,
  decodeReplyProviderInputPart,
  keeperProviderInputManifestPath,
  keeperProviderInputPartPath,
  type ProviderInputPart,
  type ProviderInputSnapshot,
  type ReplyEvidence,
  type ReplyProviderInputPart,
} from '../../api/dashboard-provider-input'
import type { Result } from '../../lib/result'
import {
  decodeTurnRecordLookup,
  decodeTurnRecordsResponse,
  type TurnRecordEntry,
  type TurnRecordsResponse,
} from '../../api/dashboard-turn-records'
import { type ApiError, apiGet, apiReadOnce } from '../../core/transport'
import { readRecordedToolOutcome } from '../../lib/recorded-tool-outcome'
import { decodeTelemetryFreshnessMetadata } from '../../api/dashboard-shared'
import type {
  CheckpointInventoryData,
  KeeperRetainedProjection,
  KeeperToolCallEntry,
  PostObservation,
  KeeperToolCallsData,
  KeeperToolSource,
  KeeperToolStatsData,
  RawTraceTurnItem,
} from './types'
import { isRecord } from '../../lib/type-guards'
import { asCount, asFiniteNumber, asNonEmptyString } from '../../lib/json-coerce'

export function fetchKeeperTurnRecordsApi(keeper: string, limit = 60, signal?: AbortSignal): Promise<Result<TurnRecordsResponse, ApiError>> {
  return apiGet<TurnRecordsResponse>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/turn-records?limit=${limit}`,
    {
      signal,
      // The turn inspector's decoder: one reading of the record the server
      // writes, with its usage scope and input provenance.
      decode: (raw) => {
        const decoded = decodeTurnRecordsResponse(raw)
        if (!decoded || decoded.keeper !== keeper) throw new Error('유효하지 않은 keeper turn record payload')
        return decoded
      },
    },
  )
}

export function fetchKeeperTurnRecordApi(keeper: string, turnRef: string, signal?: AbortSignal): Promise<Result<TurnRecordEntry, ApiError>> {
  return apiGet<TurnRecordEntry>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/turn-records?turn_ref=${encodeURIComponent(turnRef)}`,
    {
      signal,
      cache: 'no-store',
      decode: (raw) => {
        const record = decodeTurnRecordLookup(raw, keeper, turnRef)
        if (!record) throw new Error('유효하지 않은 keeper turn record lookup payload')
        return record
      },
    },
  )
}

function retainedProjection(raw: Record<string, unknown>): KeeperRetainedProjection | null {
  const diagnostics = raw.projection_diagnostics
  if (!isRecord(diagnostics) || diagnostics.cache_state !== 'stale') return null
  return { lastSuccessAt: asNonEmptyString(diagnostics.last_success_at), reason: asNonEmptyString(diagnostics.stale_reason) }
}

function decodeToolSource(raw: Record<string, unknown>): KeeperToolSource {
  const freshness = decodeTelemetryFreshnessMetadata(raw)
  return { ...freshness, health: freshness.health ?? 'unknown', retained: retainedProjection(raw) }
}

// Only the workspace route projects a connector receipt. Tool output,
// input and nearby activity cannot stand in for that projection.
function postObservation(item: Record<string, unknown>): PostObservation | undefined {
  if (item.tool !== 'keeper_surface_post' || item.record_kind !== 'tool_call') return undefined
  if (item.outcome === 'failed') {
    switch (item.post_failure_effect) {
      case 'proven_pre_effect': return { kind: 'not_sent' }
      case 'proven_post_effect': return { kind: 'applied_with_failure' }
      case 'effect_outcome_unknown': return { kind: 'unconfirmed' }
      default: return undefined
    }
  }
  const observed = item.post_observation
  if (item.outcome !== 'succeeded' || !isRecord(observed)
    || (observed.service !== 'slack' && observed.service !== 'discord')
    || typeof observed.has_receipt !== 'boolean') return undefined
  const ref = item.post_approval_ref
  return { kind: 'posted', service: observed.service, hasReceipt: observed.has_receipt,
    approvalRef: typeof ref === 'string' && /^[a-f0-9]{64}$/.test(ref) ? ref : undefined }
}

function recordedDuration(value: unknown): number | null {
  const ms = asFiniteNumber(value)
  return ms !== null && ms >= 0 ? ms : null
}

export function fetchKeeperToolCallsApi(
  keeper: string, limit = 50, signal?: AbortSignal, scope: 'single' | 'workspace' = 'single',
  period?: TimelinePeriod,
  projection?: 'patchbay',
): Promise<Result<KeeperToolCallsData, ApiError>> {
  const query = new URLSearchParams({ limit: String(limit), ...callWindowParams(keeper, period) })
  if (projection) query.set('projection', projection)
  return apiGet<KeeperToolCallsData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/tool-calls?${query}`,
    {
      signal,
      ...(period?.kind && { cache: 'no-store' as const }),
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      decode: (raw) => {
        if (!isRecord(raw) || !Array.isArray(raw.entries)) throw new Error('도구 호출 응답에 entries가 없습니다.')
        const rec = raw
        const list = raw.entries
        const owner = asNonEmptyString(rec.keeper)
        if ((owner !== null && rec.keeper !== keeper) || (scope === 'workspace' && owner === null)) {
          throw new Error('Keeper 또는 도구 기록의 출처가 일치하지 않습니다.')
        }
        const entries: KeeperToolCallEntry[] = []
        for (const item of list) {
          if (!isRecord(item)) throw new Error('도구 기록 행을 읽을 수 없습니다.')
          const source = asNonEmptyString(item.keeper)
          const kind = item.record_kind === 'tool_call' || item.record_kind === 'lifecycle_event'
            ? item.record_kind : 'unknown'
          if ((source !== null && item.keeper !== keeper)
            || (scope === 'workspace' && (source === null || kind === 'unknown'))) {
            throw new Error('Keeper 또는 도구 기록의 출처가 일치하지 않습니다.')
          }
          const post = source === keeper ? postObservation(item) : undefined
          entries.push({
            ts: asFiniteNumber(item.ts),
            record_kind: kind,
            ...(post && { post }),
            keeper: source,
            tool: asNonEmptyString(item.tool) ?? 'unknown',
            duration_ms: recordedDuration(item.duration_ms),
            outcome: readRecordedToolOutcome(item.outcome),
            failure_class: asNonEmptyString(item.failure_class) ?? undefined,
            execution_id: asNonEmptyString(item.execution_id) ?? undefined,
            ...(item.has_mcp_view === true && { hasMcpView: true }),
            trace_id: asNonEmptyString(item.trace_id) ?? undefined,
            turn: asFiniteNumber(item.turn) ?? undefined,
            keeper_turn_id: typeof item.keeper_turn_id === 'number' && Number.isSafeInteger(item.keeper_turn_id)
              ? item.keeper_turn_id : undefined,
            input_fingerprint: asNonEmptyString(item.input_fingerprint) ?? undefined,
            task_id: asNonEmptyString(item.task_id) ?? undefined,
            model: asNonEmptyString(item.model) ?? undefined,
            result_bytes: asFiniteNumber(item.result_bytes) ?? undefined,
            truncated_to: asFiniteNumber(item.truncated_to) ?? undefined,
            input: item.input,
            output: item.output,
          })
        }
        const window = readCallWindow(rec.window, period)
        if (period?.kind === 'failures' && entries.some(entry => entry.record_kind !== 'tool_call'
          || entry.outcome !== 'failed' || entry.ts === null || entry.ts < period.from || entry.ts >= period.until)) {
          throw new Error('기간 내 실패한 호출과 일치하지 않습니다.')
        }
        if (period?.kind === 'failure-turn' && entries.some(entry => entry.record_kind !== 'tool_call'
          || entry.trace_id !== period.trace || entry.keeper_turn_id !== period.turn)) {
          throw new Error('실패한 호출과 같은 턴의 기록이 아닙니다.')
        }
        return {
          keeper,
          count: asFiniteNumber(rec.count) ?? entries.length,
          ...decodeToolSource(rec),
          entries,
          ...(window && { window }),
        }
      },
    },
  )
}

export function fetchKeeperToolStatsApi(keeper: string, windowHours = 24, signal?: AbortSignal): Promise<Result<KeeperToolStatsData, ApiError>> {
  return apiGet<KeeperToolStatsData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/tool-stats?window_hours=${windowHours}`,
    {
      signal,
      decode: (raw) => {
        if (!isRecord(raw) || !Array.isArray(raw.tools)) throw new Error('도구 통계 응답에 tools가 없습니다.')
        const rec = raw
        const source = asNonEmptyString(rec.keeper)
        if (source !== null && rec.keeper !== keeper) throw new Error('도구 통계의 Keeper가 일치하지 않습니다.')
        const hours = asCount(rec.window_hours)
        const tools = raw.tools.map((t) => {
          if (!isRecord(t)) throw new Error('도구별 통계 행을 읽을 수 없습니다.')
          const count = asCount(t.call_count)
          const success = asCount(t.success_count)
          const failure = asCount(t.failure_count)
          const deferred = asCount(t.deferred_count)
          const unknown = asCount(t.unknown_count)
          if (count !== null && success !== null && failure !== null && deferred !== null && unknown !== null
            && count !== success + failure + deferred + unknown) {
            throw new Error('호출 수와 처리 상태별 합계가 다릅니다.')
          }
          return {
            name: asNonEmptyString(t.name) ?? '이름 미보고',
            call_count: count,
            success_count: success,
            failure_count: failure,
            deferred_count: deferred,
            unknown_count: unknown,
            avg_duration_ms: recordedDuration(t.avg_duration_ms),
            p95_duration_ms: recordedDuration(t.p95_duration_ms),
          }
        })
        return {
          keeper,
          window_hours: hours !== null && hours > 0 ? hours : null,
          total_entries: asCount(rec.total_entries),
          ...decodeToolSource(rec),
          tools,
        }
      },
    },
  )
}

export function fetchKeeperProviderInputApi(
  keeper: string,
  turnRef: string,
  signal?: AbortSignal,
): Promise<Result<ProviderInputSnapshot, ApiError>> {
  // The same turn URL can now name a later tool round or a new attempt.
  return apiReadOnce<ProviderInputSnapshot>(
    { method: 'GET', path: keeperProviderInputManifestPath(keeper, turnRef), cache: 'no-store' },
    {
      signal,
      decode: (raw) => {
        const snapshot = decodeProviderInputSnapshot(raw)
        if (snapshot === null || snapshot.keeper !== keeper || snapshot.turnRef !== turnRef) {
          throw new Error('provider-input manifest does not match the requested keeper and turn')
        }
        return snapshot
      },
    },
  )
}

const replyMessageOriginHeaders = {
  accept: 'application/vnd.masc.reply-message-origin+json, application/json',
}

const exactReplyManifestHeaders = {
  Accept: `application/vnd.masc.reply-wire-message-rows+json, ${replyMessageOriginHeaders.accept}`,
}

export function fetchKeeperReplyEvidenceApi(
  keeper: string,
  replyId: string,
  signal?: AbortSignal,
): Promise<Result<ReplyEvidence, ApiError>> {
  const query = new URLSearchParams({ reply_id: replyId })
  return apiGet(`/api/v1/keepers/${encodeURIComponent(keeper)}/reply-evidence?${query}`, {
    signal,
    headers: exactReplyManifestHeaders,
    decode: raw => {
      const evidence = decodeKeeperReplyEvidence(raw, keeper, replyId)
      if (evidence === null) throw new Error('the request evidence does not match the selected reply')
      return evidence
    },
  })
}

export function fetchKeeperReplyEvidencePartApi(
  keeper: string,
  replyId: string,
  turnRef: string,
  part: ProviderInputPart,
  signal?: AbortSignal,
): Promise<Result<ReplyProviderInputPart, ApiError>> {
  const query = new URLSearchParams({ reply_id: replyId, index: String(part.index) })
  return apiGet(`/api/v1/keepers/${encodeURIComponent(keeper)}/reply-evidence/part?${query}`, {
    signal,
    headers: replyMessageOriginHeaders,
    decode: raw => {
      const content = decodeKeeperReplyEvidencePart(raw, { keeper, replyId, turnRef, part })
      if (content === null) throw new Error('the saved input does not match the selected reply')
      return content
    },
  })
}

/** One part's text; the decoder checks it is the part the manifest named, byte for byte. */
export function fetchKeeperProviderInputPartApi(
  keeper: string,
  turnRef: string,
  part: ProviderInputPart,
  signal?: AbortSignal,
): Promise<Result<string, ApiError>>

export function fetchKeeperProviderInputPartApi(
  keeper: string,
  turnRef: string,
  part: ProviderInputPart,
  signal: AbortSignal | undefined,
  replyEvidence: true,
): Promise<Result<ReplyProviderInputPart, ApiError>>

export function fetchKeeperProviderInputPartApi(
  keeper: string,
  turnRef: string,
  part: ProviderInputPart,
  signal?: AbortSignal,
  replyEvidence = false,
): Promise<Result<string | ReplyProviderInputPart, ApiError>> {
  return apiGet<string | ReplyProviderInputPart>(
    keeperProviderInputPartPath(keeper, turnRef, part.index, replyEvidence),
    {
      signal,
      decode: (raw) => {
        const expected = { keeper, turnRef, part }
        const content = replyEvidence ? decodeReplyProviderInputPart(raw, expected) : decodeProviderInputPart(raw, expected)
        if (content === null) throw new Error(`provider-input part ${part.index} does not match the manifest`)
        return content
      },
    },
  )
}

export function fetchKeeperRawTracesApi(keeper: string, limit = 15): Promise<Result<readonly RawTraceTurnItem[], ApiError>> {
  return apiGet<readonly RawTraceTurnItem[]>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/raw-traces?limit=${limit}`,
    {
      decode: (raw) => {
        const list = isRecord(raw) && Array.isArray(raw.turns) ? raw.turns : []
        return list.filter(isRecord).map((t) => {
          const census = isRecord(t.census) ? t.census : null
          return {
            file: asNonEmptyString(t.file) ?? '',
            trace_id: asNonEmptyString(t.trace_id),
            bytes: asFiniteNumber(t.bytes) ?? 0,
            records: census && census.state === 'whole_file' ? asFiniteNumber(census.records) : null,
            modified_at: asFiniteNumber(t.modified_at) ?? 0,
          }
        }).filter((t) => t.file.length > 0)
      },
    },
  )
}

export function fetchKeeperRawTracePageApi(keeper: string, file: string, limit = 30, signal?: AbortSignal) {
  const qs = new URLSearchParams({ file, limit: String(limit) })
  return apiGet<Record<string, unknown>>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/raw-trace?${qs.toString()}`,
    signal ? { signal } : undefined,
  )
}

/** A superseded checkpoint comes with the two versions, and every other one with a text. */
function checkpointErrorText(error: Record<string, unknown>): string {
  const detail = asNonEmptyString(error.detail)
    ?? (error.kind === 'superseded_version' ? `expected ${asFiniteNumber(error.expected)}, found ${asFiniteNumber(error.found)}` : null)
  return [asNonEmptyString(error.kind), detail].filter((part) => part !== null).join(': ')
}

export function fetchKeeperCheckpointsApi(keeper: string): Promise<Result<CheckpointInventoryData, ApiError>> {
  return apiGet<CheckpointInventoryData>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/checkpoints`,
    {
      decode: (raw) => {
        const rec = isRecord(raw) ? raw : {}
        const mapSnap = (s: unknown) => {
          if (!isRecord(s)) return null
          const sid = asNonEmptyString(s.snapshot_id)
          if (!sid) return null
          return {
            snapshot_id: sid,
            message_count: asFiniteNumber(s.message_count) ?? 0,
            created_at: asFiniteNumber(s.created_at) ?? 0,
            latest_preview: asNonEmptyString(s.latest_preview),
          }
        }
        const st = rec.current_status
        if (!Array.isArray(rec.history_errors)) throw new Error('checkpoints: history_errors is not a list')
        return {
          keeper: asNonEmptyString(rec.keeper) ?? keeper,
          trace_id: asNonEmptyString(rec.trace_id) ?? '',
          current_status: st === 'available' || st === 'unavailable' ? st : 'missing',
          current_error: isRecord(rec.current_error) ? checkpointErrorText(rec.current_error) : null,
          current: mapSnap(rec.current),
          history: Array.isArray(rec.history)
            ? rec.history.map(mapSnap).filter((x): x is NonNullable<typeof x> => x !== null)
            : [],
          unreadable_history: rec.history_errors.length,
        }
      },
    },
  )
}
