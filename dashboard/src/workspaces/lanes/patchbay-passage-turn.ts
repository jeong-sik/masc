import type { KeeperTurnOutcome, PatchbayCablePassagesQuery$data } from '../../__generated__/PatchbayCablePassagesQuery.graphql'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { err, ok, type Result } from '../../lib/result'
import { connectorTimelinePath } from '../../routes/paths'
import { turnOutcomeLabel } from '../keepers/turn-outcome'

type Payload = PatchbayCablePassagesQuery$data['patchbayCablePassages']
type WireLine = Extract<Payload, { readonly __typename: 'PatchbayCablePassageLines' }>['newest'][number]

export type PassageTurn =
  | { readonly kind: 'unobserved' }
  | { readonly kind: 'unreadable' }
  | { readonly kind: 'running'; readonly at: number }
  | {
      readonly kind: 'finished'
      readonly keeper: string
      readonly start: number
      readonly end: number
      readonly until: number
      readonly ref: string
      readonly outcome: Exclude<KeeperTurnOutcome, '%future added value'>
    }

export function decodeTurn(line: WireLine): Result<PassageTurn, string> {
  const { turnOpenedAt: start, turnClosedAt: end, turnCallsUntil: until, turnRef: ref, turnOutcome: outcome,
    turnLogUnreadable: unreadable, keeperName: keeper } = line
  const malformed = '신호를 받은 턴의 상태를 확인할 수 없습니다.'
  if (typeof line.eventRef !== 'string' || !line.eventRef.trim() || typeof unreadable !== 'boolean') return err(malformed)
  const noClose = end === null && until === null && ref === null && outcome === null
  if (start === null && noClose && !unreadable) return ok({ kind: 'unobserved' })
  if (!keeper || line.outcome !== 'DELIVERED') return err(malformed)
  if (unreadable) return start === null && noClose ? ok({ kind: 'unreadable' }) : err(malformed)
  if (start == null || !Number.isFinite(start)) return err(malformed)
  if (noClose) return line.inQueue === true ? ok({ kind: 'running', at: start }) : err(malformed)
  if (end == null || !Number.isFinite(end) || until == null || !Number.isFinite(until) || until <= Math.max(start, end)
    || !ref || !outcome || outcome === '%future added value' || line.inQueue === true) return err(malformed)
  return ok({ kind: 'finished', start, end, until, ref, keeper, outcome })
}

export function PassageTurnDetail({ turn, queued }: { readonly turn: PassageTurn; readonly queued: boolean }) {
  switch (turn.kind) {
    // The row already says it is in the queue. No finished log is scanned
    // while that is true, and no opening time may be visible to this reader.
    case 'unobserved': return queued ? null : html`<span role="note">최근 턴에서 처리 결과 미확인</span>`
    case 'unreadable': return html`<span>턴 기록 읽기 실패</span>`
    case 'running': return html`<span>턴 진행 중 · ${formatDateTimeKo(turn.at)} 시작</span>`
    case 'finished': {
      const href = connectorTimelinePath({ kind: 'turn', keeper: turn.keeper, turnRef: turn.ref, from: turn.start, until: turn.until })
      return html`
        <span>턴 ${turnOutcomeLabel(turn.outcome)} · ${formatDateTimeKo(turn.end)}</span>
        <a className="pb-btn" href=${'#' + href}>이 턴의 기록</a>
      `
    }
  }
}
