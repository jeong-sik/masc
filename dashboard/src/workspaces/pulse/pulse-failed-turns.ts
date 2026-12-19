// The failed turns behind a group's `✕ N fail` chip (RFC #60658 §3.5).
//
// The server reads them from each Keeper's decision logs over the chip's
// window (GraphQL Query.keeperFailedTurns), with the live Pulse failure count
// of the same moment to hold the rows against. The panel reads only when it
// is opened, and again on the Keeper notices the chip follows; the Pulse
// page's first reads stay as they are. A row opens that turn's runtime trace
// in place.

import { Suspense, useEffect, useState } from 'react'
import { RelayEnvironmentProvider, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import { graphql } from 'relay-runtime'
import { html } from '../../lib/html'
import { sessionEpoch } from '../../core/auth'
import { createStoreRead, useStoreRead, type StoreRead, type UnansweredRead } from '../../core/relay-store-read'
import { StoreReadBoundary } from '../../core/store-read-boundary'
import { isRecord } from '../../lib/type-guards'
import { followReads } from '../../core/observer-notice'
import { PULSE_KEEPER_READS, PULSE_NOTICE_DELAY_MS } from './pulse-data'
import { KeeperRuntimeTrace } from '../keepers/keeper-runtime-trace'
import './pulse-failed-turns.css'
import failedTurnsRequest, {
  type KeeperTurnFailureCause,
  type pulseFailedTurnsQuery,
} from '../../__generated__/pulseFailedTurnsQuery.graphql'

const pulseFailedTurnsQueryNode = graphql`
  query pulseFailedTurnsQuery($keepers: [String!]!) {
    keeperFailedTurns(keepers: $keepers) {
      windowStart
      turns {
        keeper
        at
        traceId
        turnId
        cause
        executedRuntimeId
        error
      }
      unreadableRows
      failedRowsWithoutCause
      pulseFailedTurns
      knownSince {
        keeper
        knownSince
      }
      hiddenKeepers
    }
  }
`

/** How long an answer is taken as current: the chip's slots are half an hour. */
export const FAILED_TURNS_TTL_MS = 60_000

const reads = new Map<string, StoreRead<pulseFailedTurnsQuery>>()

/** One read per set of Keepers, so a group's answer is its own. */
export function failedTurnsReadOf(keepers: readonly string[]): StoreRead<pulseFailedTurnsQuery> {
  const names = [...new Set(keepers)].sort()
  const key = `pulse:failed-turns:${JSON.stringify(names)}`
  const known = reads.get(key)
  if (known !== undefined) return known
  const read = createStoreRead<pulseFailedTurnsQuery>({
    key,
    node: failedTurnsRequest,
    variables: { keepers: names },
    ttlMs: FAILED_TURNS_TTL_MS,
    topics: [],
  })
  reads.set(key, read)
  return read
}

type KnownCause = Exclude<KeeperTurnFailureCause, '%future added value'>

const CAUSE_LABEL: Readonly<Record<KnownCause, string>> = {
  AUTHORIZATION_REFUSED: '권한 거절',
  PAYMENT_REQUIRED: '결제 필요',
  QUOTA_EXHAUSTED: '한도 소진',
  RATE_LIMITED: '요청 제한',
  ACCOUNT_BUSY: '계정 사용 중',
  RUNTIME_EXHAUSTED: '런타임 소진',
  PROVIDER_UNAVAILABLE: '공급자 장애',
  CONTEXT_OVERFLOW: '컨텍스트 초과',
  INVALID_REQUEST: '잘못된 요청',
  RESPONSE_UNREADABLE: '응답 해석 실패',
  PROVIDER_REPORTED: '공급자 오류 응답',
  NETWORK: '네트워크',
  TIMED_OUT: '시간 초과',
  LOCAL_ADMISSION_TIMEOUT: '대기열 시간 초과',
  CONFIG_INVALID: '설정 오류',
  TOOL_OR_AGENT: '도구·에이전트',
  SESSION_REFUSED: '세션 거절',
  HOST_STOPPED: '호스트 중지',
  FAILED_AFTER_EFFECT: '실행 뒤 실패',
  INTERNAL: '내부 오류',
  OPAQUE_INTERNAL: '알 수 없는 내부 오류',
}

function isKnownCause(value: string): value is KnownCause {
  return Object.hasOwn(CAUSE_LABEL, value)
}

/** A cause this dashboard was built before is shown by its name. */
export function causeLabel(cause: string): string {
  return isKnownCause(cause) ? CAUSE_LABEL[cause] : cause
}

export interface FailedTurn {
  readonly keeper: string
  readonly at: number
  readonly traceId: string | null
  readonly turnId: number | null
  readonly cause: string
  readonly executedRuntimeId: string | null
  readonly error: string | null
}

export interface FailedTurnsReading {
  readonly windowStart: number
  /** Newest first. */
  readonly turns: readonly FailedTurn[]
  readonly unreadableRows: number
  readonly failedRowsWithoutCause: number
  /** The live Pulse's failures for the Keepers read, at the answer's moment. */
  readonly pulseFailedTurns: number
  readonly knownSince: readonly { readonly keeper: string; readonly knownSince: number }[]
  readonly hiddenKeepers: number
}

const BAD = '응답 칸을 읽을 수 없습니다'

function count(raw: Record<string, unknown>, key: string): number {
  const value = raw[key]
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 0) throw new Error(`${BAD}: ${key}`)
  return value
}

function time(raw: Record<string, unknown>, key: string): number {
  const value = raw[key]
  if (typeof value !== 'number' || !Number.isFinite(value)) throw new Error(`${BAD}: ${key}`)
  return value
}

function text(raw: Record<string, unknown>, key: string): string {
  const value = raw[key]
  if (typeof value !== 'string') throw new Error(`${BAD}: ${key}`)
  return value
}

function optionalText(raw: Record<string, unknown>, key: string): string | null {
  const value = raw[key]
  if (value === null) return null
  if (typeof value !== 'string') throw new Error(`${BAD}: ${key}`)
  return value
}

function list(raw: Record<string, unknown>, key: string): readonly Record<string, unknown>[] {
  const value = raw[key]
  if (!Array.isArray(value) || !value.every(isRecord)) throw new Error(`${BAD}: ${key}`)
  return value
}

/** Reads the answer strictly: a value of the wrong shape fails the read. */
export function mapFailedTurns(raw: unknown): FailedTurnsReading {
  if (!isRecord(raw)) throw new Error(BAD)
  return {
    windowStart: time(raw, 'windowStart'),
    turns: list(raw, 'turns').map((turn) => {
      const turnId = turn.turnId
      if (turnId !== null && (typeof turnId !== 'number' || !Number.isInteger(turnId))) {
        throw new Error(`${BAD}: turnId`)
      }
      return {
        keeper: text(turn, 'keeper'),
        at: time(turn, 'at'),
        traceId: optionalText(turn, 'traceId'),
        turnId,
        cause: text(turn, 'cause'),
        executedRuntimeId: optionalText(turn, 'executedRuntimeId'),
        error: optionalText(turn, 'error'),
      }
    }),
    unreadableRows: count(raw, 'unreadableRows'),
    failedRowsWithoutCause: count(raw, 'failedRowsWithoutCause'),
    pulseFailedTurns: count(raw, 'pulseFailedTurns'),
    knownSince: list(raw, 'knownSince').map((k) => ({ keeper: text(k, 'keeper'), knownSince: time(k, 'knownSince') })),
    hiddenKeepers: count(raw, 'hiddenKeepers'),
  }
}

/** Cause counts, most first; a tie keeps the server's newest-first order. */
export function causeCounts(turns: readonly FailedTurn[]): readonly { readonly cause: string; readonly count: number }[] {
  const counts = new Map<string, number>()
  for (const turn of turns) counts.set(turn.cause, (counts.get(turn.cause) ?? 0) + 1)
  return [...counts].map(([cause, n]) => ({ cause, count: n })).sort((a, b) => b.count - a.count)
}

const SECONDS = 1000
const CLOCK = new Intl.DateTimeFormat('ko-KR', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
const DATED_CLOCK = new Intl.DateTimeFormat('ko-KR', {
  month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
})

/** The list spans a day, so a time not of today's date carries its date. */
export function failedTurnClock(unixSeconds: number, now: Date): string {
  const at = new Date(unixSeconds * SECONDS)
  return at.toDateString() === now.toDateString() ? CLOCK.format(at) : DATED_CLOCK.format(at)
}

/**
 * What the list leaves out of the live Pulse's count, a line each. Both come
 * from one answer, so they are of one moment. A failure the Pulse counted
 * with no row at all (a swallowed cycle exception, a turn that ended before
 * its row) is the difference left over; while a Keeper's log was read only
 * from a later time, the rows before it are in the difference too, so it is
 * named only as left out of the list.
 */
export function failedTurnsNotes(reading: FailedTurnsReading, now: Date): readonly string[] {
  const notes: string[] = []
  const partial = reading.knownSince.filter((k) => k.knownSince > reading.windowStart)
  const unlisted = reading.pulseFailedTurns - reading.turns.length - reading.failedRowsWithoutCause
  if (unlisted > 0) notes.push(partial.length === 0 ? `기록 없는 실패 ${unlisted}` : `목록에 없는 실패 ${unlisted}`)
  if (unlisted < 0) notes.push(`Pulse 에 안 잡힌 실패 줄 ${-unlisted}`)
  if (reading.failedRowsWithoutCause > 0) notes.push(`원인 없이 기록된 실패 ${reading.failedRowsWithoutCause}`)
  if (reading.unreadableRows > 0) notes.push(`읽지 못한 줄 ${reading.unreadableRows}`)
  for (const k of partial) notes.push(`${k.keeper} 기록은 ${failedTurnClock(k.knownSince, now)}부터`)
  if (reading.hiddenKeepers > 0) notes.push(`볼 권한이 없는 Keeper ${reading.hiddenKeepers}`)
  return notes
}

/** A row with a trace is named by it, so a newer row on top keeps an open trace open. */
function rowKey(turn: FailedTurn, index: number): string {
  return turn.traceId !== null && turn.turnId !== null
    ? `trace:${turn.traceId}:${turn.turnId}`
    : `row:${turn.keeper}:${turn.at}:${index}`
}

function FailedTurnRow(props: { readonly turn: FailedTurn; readonly epoch: number; readonly now: Date }) {
  const { turn, epoch, now } = props
  const [open, setOpen] = useState(false)
  const traceable = turn.traceId !== null && turn.turnId !== null
  const head = html`
    <span className="pulse-failed-turn-time">${failedTurnClock(turn.at, now)}</span>
    <span className="pulse-failed-turn-keeper">${turn.keeper}</span>
    <span className="pulse-pill" data-tone="bad">${causeLabel(turn.cause)}</span>
    ${turn.executedRuntimeId !== null && html`<span className="pulse-failed-turn-runtime">${turn.executedRuntimeId}</span>`}
    ${turn.error !== null && html`<span className="pulse-failed-turn-error" title=${turn.error}>${turn.error}</span>`}
  `
  if (!traceable) return html`<li className="pulse-failed-turn" data-testid="pulse-failed-turn">${head}</li>`
  return html`
    <li className="pulse-failed-turn" data-testid="pulse-failed-turn">
      <button
        type="button"
        className="pulse-failed-turn-head"
        aria-expanded=${open ? 'true' : 'false'}
        onClick=${() => setOpen((was) => !was)}
      >${head}</button>
      ${open && turn.traceId !== null && turn.turnId !== null && html`
        <div className="pulse-failed-turn-trace">
          <${KeeperRuntimeTrace} keeper=${turn.keeper} trace=${turn.traceId} turn=${turn.turnId} epoch=${epoch} />
        </div>
      `}
    </li>
  `
}

function FailedTurnsBody(props: {
  readonly queryRef: PreloadedQuery<pulseFailedTurnsQuery>
  readonly refreshError: string | null
}) {
  const data = usePreloadedQuery<pulseFailedTurnsQuery>(pulseFailedTurnsQueryNode, props.queryRef)
  const reading = mapFailedTurns(data.keeperFailedTurns)
  const epoch = sessionEpoch.value
  const now = new Date()
  const notes = failedTurnsNotes(reading, now)
  const counts = causeCounts(reading.turns)
  return html`
    ${props.refreshError !== null && html`
      <div className="ap-error" role="status">새로고침 실패: ${props.refreshError}</div>
    `}
    ${counts.length > 0 && html`
      <div className="pulse-failed-turns-causes" data-testid="pulse-failed-turns-causes">
        ${counts.map((c) => `${causeLabel(c.cause)} ${c.count}`).join(' · ')}
      </div>
    `}
    ${notes.map((note) => html`<div className="pulse-empty" key=${note} data-testid="pulse-failed-turns-note">${note}</div>`)}
    ${reading.turns.length > 0 && html`
      <ul className="pulse-failed-turns-list">
        ${reading.turns.map((turn, i) => html`
          <${FailedTurnRow} key=${rowKey(turn, i)} turn=${turn} epoch=${epoch} now=${now} />
        `)}
      </ul>
    `}
  `
}

const UNNAMED_FAILURE = '실패 턴을 읽지 못했습니다'

function unansweredDetail(read: UnansweredRead): string {
  switch (read.kind) {
    case 'failed':
      return read.error.message
    case 'absent':
    case 'unreported':
      return read.reason ?? UNNAMED_FAILURE
  }
}

function failure(reason: string) {
  return html`<div className="ap-error" role="alert">${UNNAMED_FAILURE}: ${reason}</div>`
}

const LOADING = html`<div className="pulse-empty">불러오는 중…</div>`

export function PulseFailedTurnsPanel(props: { readonly keepers: readonly string[]; readonly id: string }) {
  const read = failedTurnsReadOf(props.keepers)
  const opening = useStoreRead(read)
  const epoch = sessionEpoch.value
  // The chip is recounted on these notices; the open list reads again on them.
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null
    const stopFollowing = followReads(PULSE_KEEPER_READS, () => {
      read.invalidate()
      if (timer) return
      timer = setTimeout(() => {
        timer = null
        void read.refresh('sse')
      }, PULSE_NOTICE_DELAY_MS)
    })
    return () => {
      stopFollowing()
      if (timer) clearTimeout(timer)
    }
  }, [read])
  const body = () => {
    switch (opening.kind) {
      case 'not_permitted':
        return html`<div className="pulse-empty">워크스페이스 구성원만 조회할 수 있습니다.</div>`
      case 'reading':
        return LOADING
      case 'unreadable':
        return failure(unansweredDetail(opening.read))
      case 'readable':
        return html`
          <${RelayEnvironmentProvider} environment=${opening.environment}>
            <${StoreReadBoundary} key=${`${epoch}:${read.key}`} read=${read} unnamed=${UNNAMED_FAILURE} fallback=${failure}>
              <${Suspense} fallback=${LOADING}>
                <${FailedTurnsBody} queryRef=${opening.queryRef} refreshError=${opening.refreshError} />
              <//>
            <//>
          <//>
        `
    }
  }
  return html`<div className="pulse-failed-turns" id=${props.id} data-testid="pulse-failed-turns">${body()}</div>`
}
