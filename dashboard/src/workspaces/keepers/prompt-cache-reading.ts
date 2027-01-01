import type { TurnRecordEntry } from '../../api/dashboard-turn-records'
import { formatSharePercent } from '../../lib/format-metrics'
import { isCount } from '../../lib/type-guards'
import { matchesCapture, type CodexResume, type PromptCacheReading, type PromptCapture, type PromptCaptureIndexEntry } from './prompt-capture-wire'
import { cacheInputCounts, cacheReadPercent, computeTurnCacheHit } from './turn-cache-hit'

type Settled = Extract<PromptCacheReading, { state: 'measured' }>
type CaptureReading = PromptCacheReading
  | { readonly state: 'measurement_conflict'; readonly agreed?: Settled; readonly invalid?: true }
  | { readonly state: 'paired'; readonly reading: Settled; readonly receipt: SessionReceipt | 'conflict' }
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

export type RecordLink = 'standalone' | 'exact' | 'turn' | 'earlier' | 'unlinked' | 'ambiguous' | 'missing'

export const TURN_RECORD_ORIGIN = '이전 형식의 요청 기록입니다. 턴 번호만 일치하며 준비본 ID는 없습니다.'

// A retry can reuse the turn, clock and block digests. Only the handoff
// receipt selects a request. A legacy timestamp can rule a row out but
// never promote it from turn-level history to an exact match.
export function selectPromptRecord<T extends { readonly record: TurnRecordEntry }>(
  entry: PromptCaptureIndexEntry | null | undefined, rows: readonly T[],
): { row: T | null; link: RecordLink } {
  if (!rows.length) return { row: null, link: 'missing' }
  const checked = (row: T, link: 'exact' | 'standalone'): { row: T | null; link: RecordLink } => {
    switch (row.record.prompt_capture_issue) {
      case 'duplicate': return { row: null, link: 'ambiguous' }
      case 'unverified': return { row: null, link: 'unlinked' }
      case undefined: return { row, link }
    }
  }
  if (!entry) return checked(rows[rows.length - 1]!, 'standalone')
  const candidates = rows.filter(({ record }) => record.turn_ref === entry.turn_ref)
  const exact = entry.capture_id === undefined ? [] : candidates.filter(
    ({ record }) => record.prompt_capture_id === entry.capture_id,
  )
  if (exact.length === 1) return checked(exact[0]!, 'exact')
  if (exact.length > 1) return { row: null, link: 'ambiguous' }
  if (candidates.some(({ record }) => record.prompt_capture_id !== undefined)) {
    return { row: null, link: 'unlinked' }
  }
  if (candidates.length !== 1) return { row: null, link: 'ambiguous' }
  const legacy = candidates[0]!
  return legacy.record.ts < entry.captured_at
    ? { row: null, link: 'earlier' }
    : { row: legacy, link: 'turn' }
}

export function preparationUsage(
  record: TurnRecordEntry | null, link: RecordLink, reading: CaptureReading,
) {
  const cache = promptCacheReading(record, reading)
  if (cache.range === 'unmatched') return cache
  if (cache.range === 'conflict') {
    // Only a separately receipted request can stand on its own.
    return { ...cache, last: link === 'exact' ? cache.last : null }
  }
  const explanation = link === 'ambiguous'
    ? '같은 준비본의 턴 기록을 하나로 특정할 수 없어 개별 요청 수치를 제외했습니다.'
    : link === 'unlinked'
      ? '이 준비본에 해당하는 턴 기록을 확인할 수 없어 개별 요청 수치를 제외했습니다.'
      : null
  if (!explanation) return cache
  const note = [explanation, cache.note].filter(Boolean).join(' ')
  if (!cache.main && !cache.record && (link === 'unlinked' || link === 'ambiguous')) {
    return { ...cache, range: 'unmatched' as const, note }
  }
  return { ...cache, note }
}

type SessionReceipt = ReturnType<typeof sessionReceipt>

function sessionReceipt(reading: Settled) {
  return {
    start: reading.scope === 'conversation_delta' && reading.position === 'fresh'
      ? reading.codex_start : undefined,
    delivery: reading.scope === 'client_turn' ? reading.claude_code_delivery ?? reading.acp_delivery
      : reading.scope === 'conversation_delta' && reading.position === 'resumed'
        ? reading.codex_resume ?? reading.acp_delivery
        : reading.scope === 'conversation_delta' && reading.position === 'fresh' ? reading.acp_delivery : undefined,
  }
}

function sameReceipt(a: SessionReceipt, b: SessionReceipt): boolean {
  if (a.start !== b.start) return false
  const left = a.delivery
  const right = b.delivery
  if (!left || !right) return left === right
  if (('system_refresh' in left ? left.system_refresh : undefined)
    !== ('system_refresh' in right ? right.system_refresh : undefined)) return false
  if (('mode' in left ? left.mode : undefined) !== ('mode' in right ? right.mode : undefined)) return false
  if (('compacted' in left ? left.compacted : undefined)
    !== ('compacted' in right ? right.compacted : undefined)) return false
  if (!('blocks' in left) || !('blocks' in right)) return !('blocks' in left || 'blocks' in right)
  // The wire schema enforces unique block IDs. Ordering the list is not a host decision.
  const actions = new Map(right.blocks.map(block => [block.id, block.action] as const))
  return left.blocks.length === actions.size && left.blocks.every(block => actions.get(block.id) === block.action)
}

const RECEIPT_CONFLICT = '목록과 상세의 전달 기록이 달라 시작 사유와 블록 전달 여부를 표시하지 않습니다.'

// Equality cannot validate a settlement. Use the same partition,
// request-series and first-request checks for display and dispute recovery.
// A measured zero input can still carry an independent host receipt.
function validateSettlement(reading: Settled) {
  const counts = cacheInputCounts(reading)
  const attempts = reading.excluded_attempts ?? 0
  const previous = reading.excluded_readings ?? 0
  if (!counts || !reading.runtime_id.trim() || !isCount(attempts) || !isCount(previous)) return null
  const count = reading.scope === 'request_series' ? reading.request_count : null
  const first = reading.first_request ? point('첫 실측 요청', reading.first_request) : null
  if (reading.first_request && (!first || !fits(counts, first))) return null
  if (count !== null && (!isCount(count) || count === 0 || !first
    || (count === 1 ? first.inputTokens !== counts.inputTokens || first.cacheCreate !== counts.cacheCreate
      : counts.inputTokens - first.inputTokens < count - 1))) return null
  return { counts, attempts, previous, count, first }
}

/** Both the card and the open panel use this choice. A settled capture
 * supplies its own denominator. Its turn record may be on a different
 * page, or the request that reads records may have finished earlier. */
export function promptCacheReading(record: TurnRecordEntry | null, source: CaptureReading) {
  const reading = source?.state === 'paired' ? source.reading : source
  const receipt = source?.state === 'paired' ? source.receipt : undefined
  const receiptConflict = receipt === 'conflict'
  const measured = computeTurnCacheHit(record)
  const fallback = measured && {
    ...measured, label: measured.scope === 'per_request' ? '마지막 요청' : '클라이언트 턴 합계',
  }
  const requestOnly = (note?: string) => ({
    record, unreported: reading?.state === 'unreported',
    main: fallback, range: 'record' as const, first: null, last: null, note, start: undefined, delivery: undefined,
  })
  if (reading?.state === 'measurement_conflict') {
    const agreed = reading.agreed
    const session = agreed && (!record || agreed.runtime_id === record.runtime_profile)
      ? sessionReceipt(agreed) : undefined
    return {
      ...requestOnly(reading.invalid
        ? '캐시 집계의 범위나 수치가 유효하지 않아 합계와 첫 요청을 표시하지 않습니다.'
        : '목록과 상세의 캐시 집계가 달라 합계와 첫 요청을 표시하지 않습니다.'),
      ...session, main: null, range: 'conflict' as const,
      last: fallback?.scope === 'per_request' ? fallback : null,
    }
  }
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
  const settlement = validateSettlement(reading)
  if (!settlement) return requestOnly('집계 범위와 입력 수치를 확인할 수 없습니다.')
  const { counts, attempts, previous, count } = settlement
  const session = receipt === 'conflict'
    ? { start: undefined, delivery: undefined }
    : receipt ?? sessionReceipt(reading)
  // Old deltas predate the fresh/resumed field. A confirmed zero increase
  // rules out a positive request in this turn regardless of that field.
  if (counts.inputTokens === 0 && reading.scope !== 'request_series') {
    const note = reading.scope === 'conversation_delta'
      ? '세션의 입력 증가분이 0토큰이라 읽기 비율을 계산할 수 없습니다.'
      : '클라이언트가 보고한 입력이 0토큰이라 읽기 비율을 계산할 수 없습니다.'
    return { ...requestOnly(receiptConflict ? [note, RECEIPT_CONFLICT].join(' ') : note), ...session, main: null, record: null }
  }
  const main = point(scope(reading), reading)
  // A session delta may include an interrupted turn. Only the writer can
  // reconcile its opening frame with the saved cursor. An old receipt or
  // a missing opening proves neither continuity nor a previous interruption.
  const sessionOnly = reading.scope === 'conversation_delta'
    && (reading.turn_boundary !== 'aligned' || !reading.first_request)
  const first = sessionOnly ? null : settlement.first
  const last = !sessionOnly && fallback?.scope === 'per_request' ? fallback : null
  if (!main) return requestOnly('집계 범위와 입력 수치를 확인할 수 없습니다.')
  const exclusions = [
    attempts > 0 && `이전 시도 ${attempts}건`,
    previous > 0 && `앞선 사용량 기록 ${previous}건`,
  ].filter(Boolean)
  const notes = receiptConflict ? [RECEIPT_CONFLICT] : []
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

type ReportedCounts = Pick<Settled, 'input_tokens' | 'cache_read_input_tokens' | 'cache_creation_input_tokens'>

// Omission is not a second claim. Explicit zeroes participate in comparisons.
function disagree<T>(a: T | undefined | null, b: T | undefined | null): boolean {
  return a != null && b != null && a !== b
}

function countsConflict(a: ReportedCounts, b: ReportedCounts): boolean {
  return a.input_tokens !== b.input_tokens || a.cache_read_input_tokens !== b.cache_read_input_tokens
    || disagree(a.cache_creation_input_tokens, b.cache_creation_input_tokens)
}

function settlementConflict(a: Settled, b: Settled): boolean {
  if (a.runtime_id !== b.runtime_id || a.scope !== b.scope || countsConflict(a, b)
    || disagree(a.capture_link, b.capture_link)
    || disagree(a.excluded_attempts, b.excluded_attempts)
    || disagree(a.excluded_readings, b.excluded_readings)) return true
  if (a.first_request && b.first_request && countsConflict(a.first_request, b.first_request)) return true
  if (a.scope === 'request_series' && b.scope === 'request_series') return a.request_count !== b.request_count
  return a.scope === 'conversation_delta' && b.scope === 'conversation_delta'
    && (disagree(a.turn_boundary, b.turn_boundary) || disagree(a.position, b.position))
}

// A pending reading may settle while the body is in flight. Combine
// evidence only within one preparation, regardless of response order.
export function captureReading(
  index: PromptCaptureIndexEntry | null | undefined,
  body?: PromptCapture | null,
): CaptureReading {
  const listed = index?.request_cache ?? index?.client_cache
  if (!body) return listed
  const hydrated = body.request_cache ?? body.client_cache
  if (!index) return hydrated
  if (!matchesCapture(index, body)) return { state: 'capture_unmatched' }
  if (hydrated?.state === 'capture_unmatched' || listed?.state === 'capture_unmatched') {
    return { state: 'capture_unmatched' }
  }
  // Neither transport order nor capture time orders two settlements.
  // An explicit resolution failure is different from an unfinished read.
  if (listed?.state === 'measured' && hydrated?.state === 'measured') {
    if (!validateSettlement(listed) || !validateSettlement(hydrated)) {
      return { state: 'measurement_conflict', invalid: true }
    }
    const left = sessionReceipt(listed)
    const right = sessionReceipt(hydrated)
    const agree = sameReceipt(left, right)
    if (settlementConflict(listed, hydrated)) {
      const common = agree && listed.runtime_id === hydrated.runtime_id && listed.runtime_id.trim() !== ''
        && listed.scope === hydrated.scope && !disagree(listed.capture_link, hydrated.capture_link)
      return common ? { state: 'measurement_conflict', agreed: listed } : { state: 'measurement_conflict' }
    }
    const receipt = !left.start && !left.delivery ? right
      : (!right.start && !right.delivery) || agree ? left : 'conflict'
    return { state: 'paired', reading: listed, receipt }
  }
  if ((listed?.state === 'unresolved' && hydrated?.state === 'measured')
    || (listed?.state === 'measured' && hydrated?.state === 'unresolved')) {
    return { state: 'measurement_conflict' }
  }
  // A failed index read cannot disprove a measurement from the same
  // preparation. Keep the error if the body has no measurement either.
  if (listed?.state === 'unreadable' && hydrated?.state === 'measured') return hydrated
  return listed === undefined || listed.state === 'unreported' ? hydrated ?? listed : listed
}
