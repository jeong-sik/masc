/** Decode the answer for the exact patch, cable and pair of jacks the caller requested. */
import type {
  KeeperTurnOutcome, PatchbayCablePassagesQuery$data, PatchbayCableTurnActivity,
  PatchbayEarlierTurnsInput, PatchbayPassagePageInput,
} from '../__generated__/PatchbayCablePassagesQuery.graphql'
import type { ApiError } from '../core/transport'
import { unixSecondsToDate } from '../lib/format-time'
import { isCount } from '../lib/type-guards'
import { decodeUndeliveredReason, type CableUndeliveredReason } from '../lib/patchbay-delivery'
import { err, ok, type Result } from '../lib/result'
import type { PatchbayCableWaiting } from './patchbay-model'

export type CablePassageOutcome =
  | { readonly kind: 'delivered' }
  /**
   * Nothing was added: the Keeper's queue already held the event, or a turn had taken it; or the event had
   * already started the Add-on action or the panel deliberation.
   */
  | { readonly kind: 'already_held' }
  /** `detail` is what the receiver said when it refused. Null for every other reason. */
  | { readonly kind: 'undelivered'; readonly reason: CableUndeliveredReason; readonly detail: string | null }

export interface CablePassageLine {
  /** Earlier pages the reader explicitly opened, local to this selection. */
  readonly expanded?: readonly { readonly cursor: string; readonly page: PassageTurnHistory }[]
  /** Only server rows that identify their event can participate in a trace. */
  readonly event?: {
    readonly ref: string
    readonly verificationId: string | null
    readonly history: PassageTurnHistory | null
  }
  /** Unix seconds. */
  readonly at: number
  /** Version of the patch selecting this line, independent of the event or Task. */
  readonly patchRevision?: string | null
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
      readonly pinnedKeeperReadable?: boolean
      readonly currentCursor?: string | null
      readonly nextCursor?: string | null
      /** The cable's rows a queue still held at the read, lines older than `newest` included. Null when unknown. */
      readonly waiting: PatchbayCableWaiting | null
      /** The Keepers the cable added a row for whose queue the server could not read. */
      readonly unreadQueues: readonly string[]
    }
  | { readonly kind: 'unreadable'; readonly detail: string }

export interface PassageReadOptions {
  readonly pinnedKeeper?: string
  readonly page?: PatchbayPassagePageInput
  readonly earlier?: PatchbayEarlierTurnsInput
}

export type ReadCablePassages = (
  patchId: string,
  cableId: string,
  fromJack: string,
  toJack: string,
  limit: number,
  signal: AbortSignal,
  historyForEvent?: string,
  options?: PassageReadOptions,
) => Promise<Result<CablePassagesOutcome, ApiError>>

type Payload = PatchbayCablePassagesQuery$data['patchbayCablePassages']
type WireLine = Extract<Payload, { readonly __typename: 'PatchbayCablePassageLines' }>['newest'][number]

export interface PassageAttempt {
  readonly start: number
  readonly end: number
  readonly until: number
  readonly ref: string
  readonly outcome: Exclude<KeeperTurnOutcome, '%future added value'>
}

export interface WaitOverlap {
  readonly turn: PassageAttempt
  readonly activity: Exclude<PatchbayCableTurnActivity, '%future added value'>
}

export interface ObservedTurn {
  readonly ref: string
  readonly start: number
  readonly source: 'DIRECT_REQUEST' | 'CADENCE' | 'QUEUED_INPUT'
  readonly pendingTools: number
}

export type QueueSample =
  | { readonly kind: 'waiting'; readonly observedAt: number; readonly other: ObservedTurn | null }
  | { readonly kind: 'receiving'; readonly observedAt: number; readonly pendingTools: number }

export interface PassageTurnHistory {
  readonly sample?: QueueSample | null
  readonly before?: string | null
  readonly overlaps?: readonly WaitOverlap[]
  readonly waitCoverage?: Exclude<NonNullable<WireLine['turnHistory']>['waitCoverage'], '%future added value'>
  readonly keeper: string
  readonly running: { readonly ref: string; readonly start: number } | null
  readonly attempts: readonly PassageAttempt[]
  readonly boundary: Exclude<NonNullable<WireLine['turnHistory']>['boundary'], '%future added value'>
}

function validTurnTime(at: number): boolean {
  return Number.isFinite(at) && Number.isFinite(unixSecondsToDate(at).getTime())
}

function decodeHistory(line: WireLine): Result<PassageTurnHistory | null, string> {
  const malformed = '신호를 받은 턴의 상태를 확인할 수 없습니다.'
  if (typeof line.eventRef !== 'string' || !line.eventRef.trim()) return err(malformed)
  if (line.turnHistory === null) return ok(null)
  if (!line.turnHistory || !line.keeperName || line.outcome !== 'DELIVERED') return err(malformed)
  return decodeTurnHistory(line.keeperName, line.inQueue === true, line.turnHistory)
}

type WireHistory = NonNullable<WireLine['turnHistory']>
type WaitFields = 'overlaps' | 'before' | 'waitCoverage' | 'queueSample'
type TurnHistoryFields = Omit<WireHistory, WaitFields> & Partial<Pick<WireHistory, WaitFields>>

function attemptOf(raw: WireHistory['attempts'][number], seen: Set<string>): PassageAttempt | null {
  const { turnRef: ref, openedAt: start, closedAt: end, callsUntil: until, outcome } = raw
  if (!ref?.trim() || seen.has(ref) || !validTurnTime(start) || !validTurnTime(end) || !validTurnTime(until)
    || until <= Math.max(start, end) || !outcome || outcome === '%future added value') return null
  seen.add(ref)
  return { ref, start, end, until, outcome }
}

export function decodeTurnHistory(keeper: string, queued: boolean, history: TurnHistoryFields):
  Result<PassageTurnHistory, string> {
  const malformed = '신호를 받은 턴의 상태를 확인할 수 없습니다.'
  const { runningSince, runningRef, boundary, attempts, waitCoverage } = history
  if (waitCoverage !== undefined && waitCoverage !== 'REACHED_DELIVERY' && waitCoverage !== 'EARLIER_NEEDED'
    && waitCoverage !== 'CLOCK_CONFLICT' && waitCoverage !== 'NOT_MEASURED') return err(malformed)
  if (boundary !== 'LOG_START' && boundary !== 'WINDOW_LIMIT' && boundary !== 'READ_ERROR') return err(malformed)
  if (runningSince === undefined || runningRef === undefined || (runningSince === null) !== (runningRef === null)) {
    return err(malformed)
  }
  const running = runningSince === null || runningRef === null ? null : { ref: runningRef, start: runningSince }
  if (running && (!running.ref?.trim() || !validTurnTime(running.start) || !queued)) return err(malformed)
  const seen = new Set(running ? [running.ref] : [])
  const turns: PassageAttempt[] = []
  for (const raw of attempts) {
    const turn = attemptOf(raw, seen)
    if (!turn) return err(malformed)
    turns.push(turn)
  }
  const overlaps: WaitOverlap[] = []
  for (const { turn: raw, activity } of history.overlaps ?? []) {
    const turn = attemptOf(raw, seen)
    if (!turn || turn.end <= turn.start || !activity || activity === '%future added value') return err(malformed)
    overlaps.push({ turn, activity })
  }
  const before = history.before ?? null
  if (before !== null && (!before.trim() || boundary !== 'WINDOW_LIMIT')) return err(malformed)
  let sample: QueueSample | null = null
  if (history.queueSample) {
    const { current, observedAt } = history.queueSample
    if (!queued || !validTurnTime(observedAt) || boundary === 'READ_ERROR') return err(malformed)
    if (current === null) {
      if (running) return err(malformed)
      sample = { kind: 'waiting', observedAt, other: null }
    } else {
      if (!current) return err(malformed)
      const { turnRef: ref, startedAt: start, wakeSource: source, pendingTools } = current
      if (!ref?.trim() || !validTurnTime(start) || !isCount(pendingTools)
        || (source !== 'DIRECT_REQUEST' && source !== 'CADENCE' && source !== 'QUEUED_INPUT')) return err(malformed)
      if (running) {
        if (source !== 'QUEUED_INPUT' || ref !== running.ref || start !== running.start) return err(malformed)
        sample = { kind: 'receiving', observedAt, pendingTools }
      } else {
        if (seen.has(ref)) return err(malformed)
        sample = { kind: 'waiting', observedAt, other: { ref, start, source, pendingTools } }
      }
    }
  }
  return ok({ keeper, running, boundary, attempts: turns, before, overlaps, waitCoverage, sample })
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
        const history = decodeHistory(line)
        if (!history.ok) return history
        newest.push({
          patchRevision: line.patchRevision ?? null,
          event: { ref: line.eventRef, verificationId: line.verificationId ?? null, history: history.value },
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
        pinnedKeeperReadable: payload.pinnedKeeperReadable === true,
        currentCursor: payload.currentCursor ?? null,
        nextCursor: payload.nextCursor ?? null,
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

function joinPage(recent: PassageTurnHistory, previous: PassageTurnHistory): PassageTurnHistory | null {
  if (previous.keeper !== recent.keeper || !recent.before || previous.before === recent.before) return null
  // Preserve the retry cursor if the scan failed at its first line. A
  // partial interval stays partial. Never overwrite an already covered
  // interval with an optional extension that failed partway through.
  if (previous.boundary === 'READ_ERROR' && (recent.waitCoverage === 'REACHED_DELIVERY'
    || (!previous.attempts.length && !previous.overlaps?.length))) return recent
  const attempts = [...previous.attempts, ...recent.attempts]
  const overlaps = [...(previous.overlaps ?? []), ...(recent.overlaps ?? [])]
  const refs = [...attempts.map(a => a.ref), ...overlaps.map(o => o.turn.ref)]
  if (recent.running) refs.push(recent.running.ref)
  if (recent.sample?.kind === 'waiting' && recent.sample.other) refs.push(recent.sample.other.ref)
  if (new Set(refs).size !== refs.length) return null
  // A later successful page cannot remove a known clock conflict or
  // read failure. Only a page that reaches delivery can close the gap.
  const scopes = [previous.waitCoverage, recent.waitCoverage]
  const waitCoverage: PassageTurnHistory['waitCoverage'] = scopes.includes('CLOCK_CONFLICT') ? 'CLOCK_CONFLICT'
    : scopes.includes('NOT_MEASURED') || recent.boundary === 'READ_ERROR' ? 'NOT_MEASURED'
    : scopes.includes('REACHED_DELIVERY') ? 'REACHED_DELIVERY' : previous.waitCoverage
  return { ...previous, attempts, overlaps, waitCoverage, running: recent.running, sample: recent.sample }
}

export function withEarlier(
  lines: Extract<CablePassagesOutcome, { kind: 'lines' }>, line: CablePassageLine, outcome: CablePassagesOutcome,
): CablePassagesOutcome {
  if (outcome.kind !== 'lines') return outcome
  const recent = line.event?.history
  const previous = outcome.newest.find(item => item.event?.ref === line.event?.ref && item.keeperName === line.keeperName
    && item.at === line.at && item.outcome.kind === line.outcome.kind)?.event?.history
  const lost = { kind: 'unreadable', detail: '이전 턴의 기준 기록을 확인할 수 없습니다. 최신 기록부터 다시 열어 주세요.' } as const
  if (!recent || !previous || !line.event
    || !lines.currentCursor || lines.currentCursor !== outcome.currentCursor) return lost
  const history = joinPage(recent, previous)
  if (!history) return lost
  if (history === recent) return lines
  const expanded = recent.before && previous.boundary !== 'READ_ERROR'
    ? [...(line.expanded ?? []), { cursor: recent.before, page: previous }] : undefined
  const updated = { ...line, expanded, event: { ...line.event, history } }
  return { ...lines, pinnedKeeperReadable: outcome.pinnedKeeperReadable,
    newest: lines.newest.map(item => item === line ? updated : item) }
}

// A recipient switch always reads the current page, including permissions.
// Only extend an unchanged, closed delivery. The server binds each cursor
// to the log, Keeper, event and first turn of the newer page.
export function retainEarlier(
  prior: CablePassagesOutcome, fresh: CablePassagesOutcome,
): CablePassagesOutcome {
  if (prior.kind !== 'lines' || fresh.kind !== 'lines'
    || !fresh.currentCursor || fresh.currentCursor !== prior.currentCursor) return fresh
  const newest = fresh.newest.map(line => {
    let history = line.event?.history
    if (!line.event || !history?.before || line.inQueue !== false || history.boundary !== 'WINDOW_LIMIT') return line
    const saved = prior.newest.find(row => row.event?.ref === line.event?.ref && row.keeperName === line.keeperName
      && row.at === line.at && row.outcome.kind === line.outcome.kind && row.inQueue === false)
    if (!saved?.expanded?.length) return line
    for (const { cursor, page } of saved.expanded) {
      if (history.before !== cursor) return line
      const combined = joinPage(history, page)
      if (!combined) return line
      history = combined
    }
    return { ...line, expanded: saved.expanded, event: { ...line.event, history } }
  })
  return { ...fresh, newest }
}
