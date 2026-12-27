/**
 * Shared Keeper diagnostic decoders and formatters (SSOT across Pulse, Keepers, and Work).
 */

import { observedAbsent, observedValue, type Observed } from '../core/resource-cache'
import { type ApiError, decodeFailed } from '../core/transport'
import { isRecord } from '../lib/type-guards'
import { asFiniteNumber, asNonEmptyString } from '../lib/json-coerce'
import { err, ok, type Result } from '../lib/result'

/** `unassigned`: the Keeper has no runtime of its own. `not_loaded`: the
 *  server has loaded no runtime for any Keeper. */
export type KeeperPathRestStatus = 'serving' | 'resting' | 'unassigned' | 'not_loaded'

export interface SharedKeeperPathRest {
  readonly status: KeeperPathRestStatus
  readonly runtime_id: string | null
  readonly release_at: string | null
  readonly release_basis: string | null
}

export interface SharedKeeperLaneFailure {
  readonly runtime_id: string | null
  readonly summary: string
  readonly fault_kind: string | null
  readonly attempt: number | null
  readonly dispatch: string | null
  readonly failure_kind: string | null
  readonly failure_detail: string | null
  readonly provider: string | null
  readonly network_kind: string | null
}

function formatUnixOrIso(v: unknown): string | null {
  const s = asNonEmptyString(v)
  if (s) return s
  const n = asFiniteNumber(v)
  if (n === null) return null
  const ms = n < 1_000_000_000_000 ? n * 1000 : n
  const d = new Date(ms)
  return Number.isNaN(d.getTime()) ? null : d.toISOString()
}

export function decodeKeeperPathRest(raw: unknown): SharedKeeperPathRest | null {
  if (!isRecord(raw)) return null
  const st = asNonEmptyString(raw.status)?.toLowerCase()
  if (st !== 'serving' && st !== 'resting' && st !== 'unassigned' && st !== 'not_loaded') return null
  return {
    status: st,
    runtime_id: asNonEmptyString(raw.runtime_id),
    release_at: formatUnixOrIso(raw.release_at) ?? formatUnixOrIso(raw.release_at_unix),
    release_basis: asNonEmptyString(raw.release_basis),
  }
}

export function keeperPathRestStatus(
  raw: 'SERVING' | 'RESTING' | 'UNASSIGNED' | 'NOT_LOADED' | '%future added value',
): Result<KeeperPathRestStatus, ApiError> {
  switch (raw) {
    case 'SERVING':
      return ok('serving')
    case 'RESTING':
      return ok('resting')
    case 'UNASSIGNED':
      return ok('unassigned')
    case 'NOT_LOADED':
      return ok('not_loaded')
    default: {
      const unknownStatus: '%future added value' = raw
      return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperPathRestStatus 값: ${String(unknownStatus)}`, 'invalid_keeper_roster'))
    }
  }
}

export function keeperContextProvenance(
  raw: 'MEASURED' | 'ESTIMATED' | 'UNAVAILABLE' | '%future added value',
): Result<'measured' | 'estimated' | 'unavailable', ApiError> {
  switch (raw) {
    case 'MEASURED':
      return ok('measured')
    case 'ESTIMATED':
      return ok('estimated')
    case 'UNAVAILABLE':
      return ok('unavailable')
    default: {
      const unknownProv: '%future added value' = raw
      return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperContextProvenance 값: ${String(unknownProv)}`, 'invalid_keeper_roster'))
    }
  }
}

interface KeeperRestSource {
  readonly runtime_path_rest?: SharedKeeperPathRest | null
  readonly paused: boolean
  readonly keepalive_running: boolean
}

/** A Keeper that runs and has no model to call until a rest ends. */
export function isKeeperPathResting(row: KeeperRestSource): boolean {
  return row.runtime_path_rest?.status === 'resting' && row.keepalive_running && !row.paused
}

export function decodeSingleKeeperLaneFailure(row: unknown): SharedKeeperLaneFailure | null {
  if (!isRecord(row)) return null
  const failureCause = isRecord(row.failure) && isRecord(row.failure.cause) ? row.failure.cause : null
  const summary = asNonEmptyString(row.summary)
    ?? (failureCause ? asNonEmptyString(failureCause.detail) : null)
    ?? asNonEmptyString(row.detail)
  if (!summary) return null
  const faultKind = isRecord(row.api_candidate_fault)
    ? asNonEmptyString(row.api_candidate_fault.fact) ?? asNonEmptyString(row.api_candidate_fault.kind)
    : failureCause
      ? asNonEmptyString(failureCause.kind)
      : null
  return {
    runtime_id: asNonEmptyString(row.runtime_id),
    summary,
    fault_kind: faultKind,
    attempt: typeof row.attempt === 'number' && Number.isFinite(row.attempt) ? Math.trunc(row.attempt) : null,
    dispatch: asNonEmptyString(row.dispatch),
    failure_kind: failureCause ? asNonEmptyString(failureCause.kind) : null,
    failure_detail: failureCause ? asNonEmptyString(failureCause.detail) : null,
    provider: failureCause ? asNonEmptyString(failureCause.provider) : null,
    network_kind: failureCause ? asNonEmptyString(failureCause.network_kind) : null,
  }
}

export function decodeKeeperLaneFailures(raw: unknown): readonly SharedKeeperLaneFailure[] {
  if (!isRecord(raw)) return []
  const evidence = isRecord(raw.evidence) ? raw.evidence : raw
  const failuresRaw = Array.isArray(evidence.failures) ? evidence.failures : []
  const out: SharedKeeperLaneFailure[] = []
  for (const row of failuresRaw) {
    const parsed = decodeSingleKeeperLaneFailure(row)
    if (parsed) out.push(parsed)
  }
  if (isRecord(evidence.terminal) && asNonEmptyString(evidence.terminal.kind) === 'candidate') {
    const term = decodeSingleKeeperLaneFailure(evidence.terminal)
    if (term && !out.some((f) => f.runtime_id === term.runtime_id && f.summary === term.summary)) {
      out.push(term)
    }
  }
  return out
}

export interface KeeperTerminalFailure {
  readonly kind: string
  readonly runtime: string
  readonly endedAt: string
}

/** The receipt's final candidate, never an earlier attempt that fell back
 *  successfully. This describes one past request, not current attention. */
export function decodeKeeperTerminalFailure(raw: unknown): KeeperTerminalFailure | null {
  if (!isRecord(raw) || raw.state !== 'observed' || !isRecord(raw.turn) || !isRecord(raw.evidence)) return null
  const terminal = raw.evidence.terminal
  if (!isRecord(terminal) || terminal.kind !== 'candidate') return null
  const failure = terminal.failure
  if (!isRecord(failure) || !isRecord(failure.cause)) return null
  const kind = asNonEmptyString(failure.cause.kind)
  const runtime = asNonEmptyString(terminal.runtime_id)
  const endedAt = asNonEmptyString(raw.turn.ended_at)
  if (!kind || !runtime || !endedAt || !Number.isFinite(Date.parse(endedAt))) return null
  return { kind, runtime, endedAt }
}

/**
 * Exact decimal-string formatting for milli-Candle values (integers or fractional decayed milli strings).
 * Keeps integer strings exact beyond IEEE-754 MAX_SAFE_INTEGER and distinguishes `"0"` from absent (`"없음"`).
 */
export function formatMilliCandleObserved(raw: string | number | null | undefined): Observed<string> {
  if (raw === null || raw === undefined) return observedAbsent()
  let text: string
  if (typeof raw === 'number') {
    if (!Number.isFinite(raw)) return observedAbsent('invalid_milli')
    text = String(Math.round(raw))
  } else {
    const trimmed = raw.trim()
    if (/^-?\d+$/.test(trimmed)) {
      text = trimmed
    } else if (/^-?\d+\.\d+$/.test(trimmed)) {
      const parsed = Number(trimmed)
      if (!Number.isFinite(parsed)) return observedAbsent('invalid_milli')
      text = String(Math.round(parsed))
    } else {
      return observedAbsent('invalid_milli')
    }
  }
  const negative = text.startsWith('-')
  const digits = negative ? text.slice(1) : text
  const padded = digits.padStart(4, '0')
  const wholeRaw = padded.slice(0, padded.length - 3)
  const frac = padded.slice(padded.length - 3)
  const wholeFormatted = wholeRaw.replace(/\B(?=(\d{3})+(?!\d))/g, ',')
  return observedValue(`${negative ? '-' : ''}${wholeFormatted}.${frac}`)
}

export type ContextSeverityTone = 'ok' | 'warn' | 'bad' | 'absent'

/** Canonical context-fill thresholds shared across Pulse, Keeper Header, and Keeper Chat. */
export function contextSeverityTone(pct: number | null): ContextSeverityTone {
  if (pct === null || !Number.isFinite(pct)) return 'absent'
  if (pct >= 85) return 'bad'
  if (pct >= 65) return 'warn'
  return 'ok'
}

/** What every Keeper surface says about a Keeper's fault. The server decides
 *  it once on the Keeper row (`attention`), so no surface decides it again
 *  from health, the blocker sentence, the failure cause or the disposition.
 *
 *  `retrying`: the fault ended one attempt and the Keeper's next wake tries
 *  again on its own. Its cause belongs to the provider path the attempt ran
 *  on, shown where that path is shown, so a Keeper surface says only this.
 *  `blocked`: the fault stays until a person acts; `summary` says what. */
export type KeeperAttention =
  | { readonly state: 'clear' }
  | { readonly state: 'retrying' }
  | { readonly state: 'blocked'; readonly summary: string }

/** What a Keeper surface says while its rows read `not_loaded`. */
export const NO_MODEL_SETTINGS = '서버에 사용할 수 있는 모델 설정이 없어 Keeper가 응답하지 않습니다.'
export const NO_MODEL_SETTINGS_STEP = '모델 화면에서 확인하세요.'

export const EFFECT_REVIEW = 'effect_review_required'
export const EFFECT_REVIEW_STEP = '다시 요청하기 전에 대상에 결과가 반영됐는지 확인해 주세요.'

interface KeeperActionSource {
  readonly last_failure: { readonly cause: string } | null
  readonly operator_disposition?: string | null
  readonly operator_disposition_reason?: string | null
}

/** The registry can report a failed write before a receipt is committed.
 *  Never attach the reason from an earlier receipt to that observation. */
export function keeperOperatorAction(row: KeeperActionSource) {
  const currentReview = row.last_failure?.cause === EFFECT_REVIEW
  const kind = currentReview ? EFFECT_REVIEW : row.operator_disposition
  if (kind == null || kind === 'pass') return null
  return {
    kind,
    label: kind === EFFECT_REVIEW ? '실행 결과 확인' : kind.trim() || 'unknown',
    reason: currentReview ? null : asNonEmptyString(row.operator_disposition_reason),
  }
}

export const KEEPER_RETRYING_LABEL = '재시도 중'
const KEEPER_ATTENTION_UNREADABLE = '이 Keeper의 상태를 읽지 못했습니다'

/** A row whose `attention` this dashboard cannot read is shown as blocked:
 *  a fault nobody can name is the one a person has to look at. */
export function decodeKeeperAttention(raw: unknown): KeeperAttention {
  if (isRecord(raw)) {
    switch (raw.state) {
      case 'clear':
        return { state: 'clear' }
      case 'retrying':
        return { state: 'retrying' }
      case 'blocked':
        if (typeof raw.summary === 'string' && raw.summary.trim() !== '') {
          return { state: 'blocked', summary: raw.summary }
        }
        break
    }
  }
  return { state: 'blocked', summary: KEEPER_ATTENTION_UNREADABLE }
}

export function keeperRosterAttention(
  raw: { readonly state: 'CLEAR' | 'RETRYING' | 'BLOCKED' | '%future added value'; readonly summary: string | null | undefined },
): Result<KeeperAttention, ApiError> {
  switch (raw.state) {
    case 'CLEAR':
      return ok(decodeKeeperAttention({ state: 'clear', summary: raw.summary }))
    case 'RETRYING':
      return ok(decodeKeeperAttention({ state: 'retrying', summary: raw.summary }))
    case 'BLOCKED':
      return ok(decodeKeeperAttention({ state: 'blocked', summary: raw.summary }))
    default: {
      const unknownState: '%future added value' = raw.state
      return err(decodeFailed(`Query.keepers: 알 수 없는 KeeperAttentionState 값: ${String(unknownState)}`, 'invalid_keeper_roster'))
    }
  }
}
