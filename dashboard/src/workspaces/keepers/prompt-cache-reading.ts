import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import { formatSharePercent } from '../../lib/format-metrics'
import { isCount } from '../../lib/type-guards'
import type { CodexResume, PromptCacheReading, PromptCapture, PromptCaptureIndexEntry } from './prompt-capture-wire'
import { cacheInputCounts, cacheReadPercent, computeTurnCacheHit } from './turn-cache-hit'

type Settled = Extract<PromptCacheReading, { state: 'measured' }>
type Counts = NonNullable<ReturnType<typeof cacheInputCounts>>
export type CachePoint = Counts & { hitPct: number; label: string }

export type BlockAction = CodexResume['blocks'][number]['action']
export const blockActionLabel: Readonly<Record<BlockAction, string>> = {
  whole: '전체 전달',
  partial: '일부 전달',
  held: '이전 전달로 생략',
}

const unresolvedReasons = {
  baseline_missing: '세션의 직전 누적값이 없어 증가분을 계산할 수 없습니다.',
  counter_regressed: '세션 누적값이 줄어 증가분을 계산할 수 없습니다.',
  invalid_observation: '클라이언트가 보고한 사용량을 검증하지 못했습니다.',
  scope_unavailable: '클라이언트 사용량의 집계 범위를 알 수 없습니다.',
  incomplete_requests: '일부 요청에 입력 또는 캐시 읽기 기록이 없어 합계를 계산할 수 없습니다.',
}

function scope(reading: Settled): string {
  switch (reading.scope) {
    case 'conversation_delta':
      switch (reading.position) {
        case 'fresh': return '새 세션 증가분'
        case 'resumed': return '재개 세션 증가분'
        case undefined: return '세션 증가분'
      }
    case 'client_turn': return '클라이언트 턴 합계'
    case 'request_series': return `응답 ${reading.request_count.toLocaleString('ko-KR')}건 합계`
  }
}

function point(label: string, record: Parameters<typeof cacheInputCounts>[0]): CachePoint | null {
  const counts = cacheInputCounts(record)
  if (!counts) return null
  const hitPct = cacheReadPercent(counts.cacheRead, counts.inputTokens)
  return hitPct === null ? null : { ...counts, hitPct, label }
}

function fits(sum: Counts, part: Counts) {
  return part.cacheRead <= sum.cacheRead
    && part.inputTokens - part.cacheRead <= sum.inputTokens - sum.cacheRead
    && (part.cacheCreate === null || sum.cacheCreate === null
      || (part.cacheCreate <= sum.cacheCreate && part.uncachedInput !== null
        && sum.uncachedInput !== null && part.uncachedInput <= sum.uncachedInput))
}

// A direct call has a known request count. The server checked its own
// closing request (Keeper_prompt_cache_window.valid_series). The record
// loaded separately must fit alongside the first one, not just on its own.
function fitsLast(sum: Counts, first: Counts | null, last: Counts, count: number | null) {
  if (count === null) return fits(sum, last)
  if (count === 1) return last.inputTokens === sum.inputTokens && fits(sum, last)
  if (!first) return false
  const rest = cacheInputCounts({
    input_tokens: sum.inputTokens - first.inputTokens,
    cache_read_input_tokens: sum.cacheRead - first.cacheRead,
    cache_creation_input_tokens: sum.cacheCreate !== null && first.cacheCreate !== null
      ? sum.cacheCreate - first.cacheCreate : null,
  })
  if (!rest || !fits(rest, last)) return false
  const middle = rest.inputTokens - last.inputTokens
  return count === 2 ? middle === 0 : middle >= count - 2
}

export function describeCachePoint(p: CachePoint): string {
  return `${p.label} · ${formatSharePercent(p.hitPct)} · 읽기 ${p.cacheRead.toLocaleString('ko-KR')} / 입력 ${p.inputTokens.toLocaleString('ko-KR')} tok`
}

/** Both the card and the open panel use this choice. A settled capture
 * supplies its own denominator. Its turn record may be on a different
 * page, or the request that reads records may have finished earlier. */
export function promptCacheReading(record: TurnRecordEntry | null, reading: PromptCacheReading) {
  const measured = computeTurnCacheHit(record)
  const fallback = measured && {
    ...measured, label: measured.scope === 'per_request' ? '마지막 요청' : '클라이언트 턴 합계',
  }
  const requestOnly = (note?: string) => ({
    record, unreported: reading?.state === 'unreported',
    main: fallback, range: 'record' as const, first: null, last: null, note, start: undefined, delivery: undefined,
  })
  if (reading?.state === 'capture_unmatched') {
    // A measurement for a different preparation cannot supply a last
    // request, context window, or latency for the displayed prompt either.
    return { ...requestOnly('이 준비본과 정산 기록을 연결할 수 없어 캐시 비율을 표시하지 않습니다.'),
      record: null, main: null, range: 'unmatched' as const }
  }
  if (reading?.state === 'unresolved') return requestOnly(unresolvedReasons[reading.reason])
  if (reading?.state === 'unreadable') return requestOnly('집계 기록을 확인할 수 없습니다.')
  if (reading?.state === 'unreported' && measured?.scope === 'per_request') {
    return requestOnly('턴 합계 기록이 없어 마지막 요청만 표시합니다.')
  }
  if (reading?.state !== 'measured') return requestOnly()
  if (!reading.runtime_id.trim() || (record && reading.runtime_id !== record.runtime_profile)) {
    return requestOnly('집계와 턴 기록의 런타임을 확인할 수 없습니다.')
  }
  // Legacy payloads embed the delivery receipt in the measured row.
  // Reject an impossible partition as a corrupt row. A valid 0 / 0
  // still carries the host's decision, even though it has no ratio.
  const counts = cacheInputCounts(reading)
  if (!counts) return requestOnly('집계 범위와 입력 수치를 확인할 수 없습니다.')
  const session = {
    start: reading.scope === 'conversation_delta' && reading.position === 'fresh'
      ? reading.codex_start : undefined,
    delivery: reading.scope === 'client_turn' ? reading.claude_code_delivery ?? reading.acp_delivery
      : reading.scope === 'conversation_delta' && reading.position === 'resumed'
        ? reading.codex_resume ?? reading.acp_delivery
        : reading.scope === 'conversation_delta' && reading.position === 'fresh' ? reading.acp_delivery : undefined,
  }
  // Old deltas predate the fresh/resumed field. A confirmed zero increase
  // rules out a positive request in this turn regardless of that field.
  if (counts.inputTokens === 0 && reading.scope !== 'request_series') {
    const note = reading.scope === 'conversation_delta'
      ? '세션의 입력 증가분이 0토큰이라 읽기 비율을 계산할 수 없습니다.'
      : '클라이언트가 보고한 입력이 0토큰이라 읽기 비율을 계산할 수 없습니다.'
    return { ...requestOnly(note), ...session, main: null, record: null }
  }
  const main = point(scope(reading), reading)
  // A session delta may include an interrupted turn. Only the writer can
  // reconcile its opening frame with the saved cursor. An old receipt or
  // a missing opening proves neither continuity nor a previous interruption.
  const sessionOnly = reading.scope === 'conversation_delta'
    && (reading.turn_boundary !== 'aligned' || !reading.first_request)
  const first = !sessionOnly && reading.first_request ? point('첫 실측 요청', reading.first_request) : null
  const last = !sessionOnly && fallback?.scope === 'per_request' ? fallback : null
  const count = reading.scope === 'request_series' ? reading.request_count : null
  const attempts = reading.excluded_attempts ?? 0
  const previous = reading.excluded_readings ?? 0
  if (!main || !isCount(attempts) || !isCount(previous)
    || (!sessionOnly && reading.first_request && (!first || !fits(main, first)))
    || (count !== null && (!isCount(count) || count === 0 || !first
      || (count === 1 ? first.inputTokens !== main.inputTokens || first.cacheCreate !== main.cacheCreate
        : main.inputTokens - first.inputTokens < count - 1)))) {
    return requestOnly('집계 범위와 입력 수치를 확인할 수 없습니다.')
  }
  const exclusions = [
    attempts > 0 && `이전 시도 ${attempts}건`,
    previous > 0 && `앞선 사용량 기록 ${previous}건`,
  ].filter(Boolean)
  const notes = []
  if (reading.capture_link === 'turn') {
    notes.push('이전 형식의 턴 정산입니다. 어느 프롬프트 준비본에 해당하는지는 기록되지 않았습니다.')
  }
  if (sessionOnly) {
    notes.push(reading.turn_boundary === 'discontinuous'
      ? '첫 요청과 직전 누적값이 맞지 않아 세션 증가분만 표시합니다. 이 턴의 캐시 비율은 알 수 없습니다.'
      : '턴 시작 시점의 누적값을 확인할 수 없어 세션 증가분만 표시합니다.')
  }
  if (!record) notes.push('현재 목록에는 이 집계에 대응하는 턴 기록이 없습니다.')
  if (exclusions.length) notes.push(`이번 집계에서 ${exclusions.join(', ')} 제외`)
  // With separate reads the last request can still belong to an earlier
  // preparation. It cannot explain more reads or new input than the total.
  const incompatible = last && !fitsLast(main, first, last, count)
  if (incompatible) notes.push('마지막 요청과 집계가 맞지 않아 해당 요청의 수치를 제외했습니다.')
  const oneRequest = count === 1
  return {
    // A stale request cannot supply this turn's context fill or latency either.
    record: incompatible ? null : record, unreported: false,
    main, range: sessionOnly ? 'session' as const : 'aggregate' as const,
    ...session,
    first: oneRequest ? null : first,
    last: oneRequest || incompatible ? null : last,
    note: notes.length ? notes.join(' ') : undefined,
  }
}

/** A pending index entry may settle before the body arrives. A retry
 * can have both the same turn reference and the same clock reading. */
export function captureReading(
  index: PromptCaptureIndexEntry | null | undefined,
  body?: PromptCapture | null,
): PromptCacheReading {
  const listed = index?.request_cache ?? index?.client_cache
  if (!body || (index && (body.turn_ref !== index.turn_ref || body.captured_at < index.captured_at))) return listed
  const hydrated = body.request_cache ?? body.client_cache
  if (!index || body.captured_at > index.captured_at) return hydrated
  if (index.capture_id !== body.capture_id) return { state: 'capture_unmatched' }
  if (hydrated?.state === 'capture_unmatched' || listed?.state === 'capture_unmatched') {
    return { state: 'capture_unmatched' }
  }
  // A failed index read cannot disprove a measurement from the same
  // preparation. Keep the error if the body has no measurement either.
  if (listed?.state === 'unreadable' && hydrated?.state === 'measured') return hydrated
  return listed === undefined || listed.state === 'unreported' ? hydrated ?? listed : listed
}
