import { isRecord } from '../../lib/type-guards'
import type { ConnectorTimelineTarget } from '../../routes/paths'

export interface FailureRange {
  readonly kind: 'failures'
  readonly keeper: string
  readonly from: number
  readonly until: number
}

/** A failed call names its turn, but cannot tell us when it began or ended.
 * Its original search is for returning to the list, never a turn boundary. */
export type TimelinePeriod =
  | { readonly from: number; readonly until: number; readonly kind?: never }
  | Extract<ConnectorTimelineTarget, { kind: 'turn' }>
  | FailureRange
  | { readonly kind: 'failure-turn'; readonly keeper: string; readonly turnRef: string; readonly back: FailureRange }

/** The calls of a Keeper's connected services in a period. Read to fill the
 *  folded list, never chosen as a filter. */
export interface ConnectorCallRange {
  readonly kind: 'calls'
  readonly keeper: string
  readonly from: number
  readonly until: number
}

export type CallRange = TimelinePeriod | ConnectorCallRange

export const NOT_KEPT = '기간 시작부터 보관된 기록이 없습니다.'

const selections = { failures: 'connector_failures', calls: 'connector_calls' } as const

export function callWindowParams(keeper: string, period?: CallRange): Record<string, string> {
  if (!period) return {}
  if (period.kind && keeper !== period.keeper) throw new Error('조회 대상과 Keeper가 일치하지 않습니다.')
  if (period.kind === 'turn' || period.kind === 'failure-turn') {
    if (!period.turnRef) throw new Error('턴 식별자가 없습니다.')
    return { turn_ref: period.turnRef }
  }
  return { from: String(period.from), until: String(period.until),
    ...(period.kind && { selection: selections[period.kind] }) }
}

/** A successful response without the requested selection could be the latest
 * calls. In a personal summary the rows themselves carry no execution IDs. */
export function readCallWindow(raw: unknown, period?: CallRange) {
  if (!isRecord(raw) || typeof raw.truncated !== 'boolean') {
    if (period) throw new Error('도구 호출 응답에 조회 범위가 없습니다.')
    return undefined
  }
  if (period?.kind === 'turn' || period?.kind === 'failure-turn') {
    if (raw.scope !== 'turn' || typeof raw.from !== 'number' || !Number.isFinite(raw.from)
      || typeof raw.until !== 'number' || !Number.isFinite(raw.until) || raw.until < raw.from
      || (period.kind === 'turn' && (raw.from !== period.from || raw.until !== period.until))) {
      throw new Error('도구 호출 응답의 턴 범위가 다릅니다.')
    }
    if (typeof raw.clock_reversed !== 'boolean') throw new Error('턴의 시각을 확인할 수 없습니다.')
    return { truncated: raw.truncated, clockReversed: raw.clock_reversed }
  }
  if (period?.kind) {
    const scope = selections[period.kind]
    if (raw.scope !== scope || raw.from !== period.from || raw.until !== period.until) {
      throw new Error('커넥터 호출 조회 범위가 다릅니다.')
    }
    const ledgerFrom = typeof raw.ledger_from === 'number' ? raw.ledger_from : undefined
    return { truncated: raw.truncated, scope, ledgerFrom, partial: ledgerFrom !== undefined && ledgerFrom > period.from }
  }
  return { truncated: raw.truncated }
}
