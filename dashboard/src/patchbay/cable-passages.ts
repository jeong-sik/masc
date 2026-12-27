/** Decode the answer for the exact patch, cable and pair of jacks the caller requested. */
import type { KeeperTurnOutcome, PatchbayCablePassagesQuery$data } from '../__generated__/PatchbayCablePassagesQuery.graphql'
import type { ApiError } from '../core/transport'
import { decodeUndeliveredReason, type CableUndeliveredReason } from '../lib/patchbay-delivery'
import { err, ok, type Result } from '../lib/result'
import type { PatchbayCableWaiting } from './patchbay-model'

export type CablePassageOutcome =
  | { readonly kind: 'delivered' }
  /**
   * Nothing was added: the Keeper's queue already held the event, or a turn had taken it; or the event had
   * already started the Add-on action or the Fusion deliberation.
   */
  | { readonly kind: 'already_held' }
  /** `detail` is what the receiver said when it refused. Null for every other reason. */
  | { readonly kind: 'undelivered'; readonly reason: CableUndeliveredReason; readonly detail: string | null }

export interface CablePassageLine {
  /** Only server rows that identify their event can participate in a trace. */
  readonly event?: { readonly ref: string; readonly turn: PassageTurn }
  /** Unix seconds. */
  readonly at: number
  readonly subjectKey: string
  /** The channel of a post that called the Keeper's owner. Null for every other event. */
  readonly channelId: string | null
  /** Null when the line is for an Add-on, or when the patchbay stopped before it chose a Keeper. */
  readonly keeperName: string | null
  readonly outcome: CablePassageOutcome
  /**
   * Whether the row this line added was in the Keeper's queue at the read. Null when the line added no row to
   * a Keeper's queue, or the server could not read that queue.
   */
  readonly inQueue: boolean | null
}

export type CablePassagesOutcome =
  | {
      readonly kind: 'lines'
      readonly newest: readonly CablePassageLine[]
      readonly total: number
      /** The cable's rows a queue still held at the read, lines older than `newest` included. Null when unknown. */
      readonly waiting: PatchbayCableWaiting | null
      /** The Keepers the cable added a row for whose queue the server could not read. */
      readonly unreadQueues: readonly string[]
    }
  | { readonly kind: 'unreadable'; readonly detail: string }

export type ReadCablePassages = (
  patchId: string,
  cableId: string,
  fromJack: string,
  toJack: string,
  limit: number,
  signal: AbortSignal,
) => Promise<Result<CablePassagesOutcome, ApiError>>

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

function decodeTurn(line: WireLine): Result<PassageTurn, string> {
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

function undeliveredReason(raw: WireLine['undelivered']): Result<CableUndeliveredReason, string> {
  if (raw === null || raw === undefined) return err('An undelivered passage line names no reason')
  return decodeUndeliveredReason(raw)
}

function passageOutcome(line: WireLine): Result<CablePassageOutcome, string> {
  switch (line.outcome) {
    case 'DELIVERED':
      return ok({ kind: 'delivered' })
    case 'ALREADY_HELD':
      return ok({ kind: 'already_held' })
    case 'UNDELIVERED': {
      const reason = undeliveredReason(line.undelivered)
      if (!reason.ok) return reason
      return ok({ kind: 'undelivered', reason: reason.value, detail: line.refusalDetail ?? null })
    }
    default: {
      const unnamed: '%future added value' = line.outcome
      return err(`Unknown PatchbayPassageOutcome: ${unnamed}`)
    }
  }
}

export function decodeCablePassages(payload: Payload): Result<CablePassagesOutcome, string> {
  switch (payload.__typename) {
    case 'PatchbayCablePassageLines': {
      const newest: CablePassageLine[] = []
      for (const line of payload.newest) {
        const outcome = passageOutcome(line)
        if (!outcome.ok) return outcome
        const turn = decodeTurn(line)
        if (!turn.ok) return turn
        newest.push({
          event: { ref: line.eventRef, turn: turn.value },
          at: line.at,
          subjectKey: line.subjectKey,
          channelId: line.channelId ?? null,
          keeperName: line.keeperName ?? null,
          outcome: outcome.value,
          inQueue: line.inQueue ?? null,
        })
      }
      const waiting = payload.waiting ?? null
      return ok({
        kind: 'lines',
        newest,
        total: payload.total,
        waiting: waiting === null ? null : { rowCount: waiting.rowCount, oldestAt: waiting.oldestAt ?? null },
        unreadQueues: [...payload.unreadQueues],
      })
    }
    case 'PatchbayCablePassageLinesUnreadable':
      return ok({ kind: 'unreadable', detail: payload.detail })
    default:
      return err(`Unknown PatchbayCablePassageLinesResult: ${payload.__typename}`)
  }
}
