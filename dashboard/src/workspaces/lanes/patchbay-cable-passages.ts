/**
 * A cable's passage log on the cable strip: what the patchbay did with the newest events on a saved cable.
 *
 * The server reads the lines from the passage record by the patch, the cable, and both of its current jacks
 * (`Query.patchbayCablePassages`), matching the rack's per-route counts so reusing a cable id for different jacks
 * never shows an earlier wiring's lines or waiting rows.
 * A line is one delivery the patchbay made or withheld: a row for a Keeper's queue, an Add-on refresh or
 * action, or a delivery it did not make and why. The record is the server's, so nothing is stored for the list.
 * The record drops a day's lines after its retention window, so the list says what is left, not everything
 * the cable ever did.
 * A line that added a row to a Keeper's queue also says whether the queue held the row at that read
 * (`patchbay-queued-rows.ts`).
 * The list is read when the reader opens it and on 다시 불러오기. It does not refresh by itself.
 * The rack's read of the whole record says from when the record holds lines and how many lines it could not
 * read; the list says both, since its counts depend on them.
 */

import { useEffect, useRef, useState } from 'react'
import { graphql } from 'relay-runtime'
import type { PatchbayCablePassagesQuery$data } from '../../__generated__/PatchbayCablePassagesQuery.graphql'
import type { ApiError } from '../../core/transport'
import { sessionEpoch } from '../../core/auth'
import { useEpochAdvance } from '../../lib/use-epoch-advance'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { err, ok, type Result } from '../../lib/result'
import { decodeTurn, PassageTurnDetail, type PassageTurn } from './patchbay-passage-turn'
import { channelText, type ChannelNames } from './patchbay-channel-filter'
import { formatRelativeTimeKo, parseInJack, type PatchbayCableWaiting } from './patchbay-model'
import { QUEUED_ROWS_TEXT, queuedBeyondLogText, unreadQueuesText } from './patchbay-queued-rows'
import {
  decodeUndeliveredReason,
  isUndeliveredFault,
  undeliveredText,
  type CableUndeliveredReason,
} from './patchbay-undelivered'
import './patchbay-cable-passages.css'

export const patchbayCablePassagesQuery = graphql`
  query PatchbayCablePassagesQuery(
    $patchId: String!
    $cableId: String!
    $fromJack: String!
    $toJack: String!
    $limit: Int!
  ) {
    patchbayCablePassages(
      patchId: $patchId
      cableId: $cableId
      fromJack: $fromJack
      toJack: $toJack
      limit: $limit
      readTurns: true
    ) {
      __typename
      ... on PatchbayCablePassageLines {
        total
        newest {
          at
          subjectKey
          channelId
          keeperName
          outcome
          undelivered
          refusalDetail
          inQueue
          eventRef
          turnOpenedAt
          turnClosedAt
          turnCallsUntil
          turnRef
          turnOutcome
          turnLogUnreadable
        }
        waiting {
          rowCount
          oldestAt
        }
        unreadQueues
      }
      ... on PatchbayCablePassageLinesUnreadable {
        detail
      }
    }
  }
`

/** How many of a cable's lines the strip lists. */
export const CABLE_PASSAGES_SHOWN = 10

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

/** What the record the log reads is called, wherever the screen names it. */
export const PASSAGE_RECORD_WORD = '통과 기록'

/** Said when the server could not read the passage record. */
export const PASSAGE_RECORD_FAILED = `${PASSAGE_RECORD_WORD}을 읽지 못했습니다`

export const CABLE_PASSAGES_TEXT = {
  open: PASSAGE_RECORD_WORD,
  region: `이 케이블의 ${PASSAGE_RECORD_WORD}`,
  reading: `${PASSAGE_RECORD_WORD}을 읽는 중…`,
  reread: '다시 불러오기',
  none: `이 케이블의 ${PASSAGE_RECORD_WORD}이 남아 있지 않습니다.`,
} as const

export function cablePassagesFailedText(reason: string): string {
  return `${PASSAGE_RECORD_FAILED}: ${reason}`
}

/** The record's lines the server could not read: no count includes them. */
export function unreadableLinesText(count: number): string {
  return `읽지 못한 줄 ${count}개는 세지 않았습니다.`
}

/** The oldest line the record still holds: older days were removed. */
export function recordSinceText(oldestAt: number): string {
  return `기록은 ${formatDateTimeKo(oldestAt)}부터 남아 있습니다.`
}

export function cablePassagesCountText(shown: number, total: number): string {
  return `최근 ${shown}건 · 남아 있는 ${total}건`
}

type Tone = 'ok' | 'info' | 'warn' | 'err'

/**
 * What the cable runs into, as its log names a delivery. A Gate or a Switch takes nothing: its line says the event
 * went on through it. A cable into a Fusion seat leaves no line, so it needs no word of its own here.
 */
export type CablePassageEnd = 'condition' | 'receiver'

export function cablePassageEndOf(toJack: string): CablePassageEnd {
  return parseInJack(toJack)?.port.kind === 'utility_trigger' ? 'condition' : 'receiver'
}

/** A refusal is the receiver's error. A closed condition did what the patch asked, so it is no warning. */
function undeliveredTone(reason: CableUndeliveredReason): Tone {
  if (reason === 'receiver_refused') return 'err'
  return isUndeliveredFault(reason) ? 'warn' : 'info'
}

/** What a line says became of the delivery, and the tone it shows in. */
export function passageOutcomeLabel(outcome: CablePassageOutcome, end: CablePassageEnd): readonly [string, Tone] {
  switch (outcome.kind) {
    case 'delivered':
      return [end === 'condition' ? '조건·분기를 지나감' : '전함', 'ok']
    case 'already_held':
      return ['이미 받은 건', 'info']
    case 'undelivered':
      return [undeliveredText(outcome.reason), undeliveredTone(outcome.reason)]
  }
}

function lineTitle(line: CablePassageLine): string {
  const at = new Date(line.at * 1000).toLocaleString('ko-KR')
  const detail = line.outcome.kind === 'undelivered' ? line.outcome.detail : null
  // A post's line is named by its channel, so its id is said here.
  const said = [at, line.channelId === null ? null : line.subjectKey, detail].filter((part) => part !== null).join(' · ')
  return line.inQueue === true ? `${QUEUED_ROWS_TEXT.hint} · ${said}` : said
}

type CablePassageLines = Extract<CablePassagesOutcome, { readonly kind: 'lines' }>

/**
 * What the log says about the queues besides the marks on its lines, one line each: whose queue could not be
 * read, how many of the cable's queued rows belong to lines older than the ones shown, and what a mark means.
 */
function queuedNotes(outcome: CablePassageLines): readonly string[] {
  const marked = outcome.newest.filter((line) => line.inQueue === true).length
  const beyond = outcome.waiting === null ? 0 : outcome.waiting.rowCount - marked
  return [
    ...(outcome.unreadQueues.length === 0 ? [] : [unreadQueuesText(outcome.unreadQueues)]),
    ...(beyond > 0 ? [queuedBeyondLogText(beyond)] : []),
    ...(marked > 0 || beyond > 0 ? [QUEUED_ROWS_TEXT.untilTurnEnds] : []),
  ]
}

type LogState =
  | { readonly kind: 'closed' }
  | { readonly kind: 'reading' }
  | { readonly kind: 'read'; readonly outcome: CablePassagesOutcome }
  | { readonly kind: 'failed'; readonly error: ApiError }

export interface CablePassageLogProps {
  readonly patchId: string
  readonly cableId: string
  /** The cable's emitting jack. */
  readonly fromJack: string
  /** The cable's receiving jack. */
  readonly toJack: string
  /** Unix seconds: the oldest line the whole record holds. Null when it holds none, or was not read. */
  readonly recordOldestAt: number | null
  /** The record's lines the server could not read. Null when it did not read the record. */
  readonly unreadableLines: number | null
  readonly read: ReadCablePassages
  /** The names of the channels the lines' posts came from, as far as the reader may know them. */
  readonly channelNames?: ChannelNames
  readonly nowSec: number
}

/** The strip's 통과 기록 button and, while open, the list under the strip's controls.
 *  Mount it with the log key from savedPassageRoute so a different session,
 *  patch, cable or pair of jacks starts closed. */
export function CablePassageLog(props: CablePassageLogProps) {
  const [state, setState] = useState<LogState>({ kind: 'closed' })
  const [event, selectEvent] = useState<string | null>(null)
  const pending = useRef<AbortController | null>(null)
  useEpochAdvance(sessionEpoch.value, () => {
    pending.current?.abort()
    selectEvent(null)
    setState({ kind: 'closed' })
  })
  // A read still out when the strip closes must not answer into a closed strip.
  useEffect(() => () => pending.current?.abort(), [])

  const readNow = () => {
    selectEvent(null)
    pending.current?.abort()
    const controller = new AbortController()
    pending.current = controller
    setState({ kind: 'reading' })
    void props.read(
      props.patchId,
      props.cableId,
      props.fromJack,
      props.toJack,
      CABLE_PASSAGES_SHOWN,
      controller.signal,
    ).then((res) => {
      if (controller.signal.aborted) return
      setState(res.ok ? { kind: 'read', outcome: res.value } : { kind: 'failed', error: res.error })
    })
  }
  const toggle = () => {
    if (state.kind === 'closed') {
      readNow()
      return
    }
    pending.current?.abort()
    setState({ kind: 'closed' })
  }

  const end = cablePassageEndOf(props.toJack)
  const recordNotes = [
    ...(props.unreadableLines !== null && props.unreadableLines > 0 ? [unreadableLinesText(props.unreadableLines)] : []),
    ...(props.recordOldestAt === null ? [] : [recordSinceText(props.recordOldestAt)]),
  ]
  const recordNoteLines = recordNotes.map((note) => html`
    <p key=${note} className="pb-cable-passages-note" data-testid="pb-cable-passages-record-note">${note}</p>
  `)

  const body = (() => {
    switch (state.kind) {
      case 'closed':
        return null
      case 'reading':
        return html`<p className="pb-cable-passages-note" role="status">${CABLE_PASSAGES_TEXT.reading}</p>`
      case 'failed':
        return html`<p className="pb-cable-passages-note" role="alert">${cablePassagesFailedText(state.error.message)}</p>`
      case 'read': {
        const outcome = state.outcome
        if (outcome.kind === 'unreadable') {
          return html`<p className="pb-cable-passages-note" role="alert">${cablePassagesFailedText(outcome.detail)}</p>`
        }
        if (outcome.newest.length === 0) {
          return html`<p className="pb-cable-passages-note">${CABLE_PASSAGES_TEXT.none}</p>${recordNoteLines}`
        }
        return html`
          ${recordNoteLines}
          ${outcome.total > outcome.newest.length && html`
            <p className="pb-cable-passages-note">${cablePassagesCountText(outcome.newest.length, outcome.total)}</p>
          `}
          ${queuedNotes(outcome).map((note) => html`
            <p key=${note} className="pb-cable-passages-note" role="status" data-testid="pb-cable-passages-queued-note">
              ${note}
            </p>
          `)}
          ${event !== null && html`
            <div className="pb-passage-selection">
              <strong>이 케이블에서 같은 사건을 받은 기록</strong>
              <button type="button" className="pb-btn" onClick=${() => selectEvent(null)}>전체 기록 보기</button>
              <span>불러온 기록에서 같은 사건만 모았습니다. 대기열을 떠난 사건은 열람할 수 있는 최근 턴 한 페이지에서 확인합니다.</span>
              <details><summary>사건 참조값 보기</summary><code>${event}</code></details>
            </div>
          `}
          <ol className="pb-cable-passages-list">
            ${outcome.newest.filter((line) => event === null || line.event?.ref === event).map((line, index) => {
              const [outcomeLabel, outcomeTone] = passageOutcomeLabel(line.outcome, end)
              // The record says the row was added. While the queue still holds it the line says so, in the
              // tone of work under way: a running turn may be reading it.
              const queued = line.inQueue === true
              return html`
                <li
                  key=${index}
                  className="pb-cable-passage"
                  title=${lineTitle(line)}
                  data-testid="pb-cable-passage"
                  data-queued=${queued ? 'true' : 'false'}
                >
                  ${line.event && event === null ? html`
                    <button type="button" className="pb-cable-passage-subject"
                      title="이 사건의 전달과 처리 보기" onClick=${() => selectEvent(line.event!.ref)}>
                      ${line.channelId === null ? line.subjectKey : channelText(line.channelId, props.channelNames)}
                    </button>
                  ` : html`
                    <span className="pb-cable-passage-subject">
                      ${line.channelId === null ? line.subjectKey : channelText(line.channelId, props.channelNames)}
                    </span>
                  `}
                  <span className="pb-cable-passage-keeper">${line.keeperName ?? ''}</span>
                  <span className="pb-cable-passage-outcome" data-tone=${queued ? 'info' : outcomeTone}>
                    ${queued ? QUEUED_ROWS_TEXT.inQueue : outcomeLabel}
                  </span>
                  <span className="pb-cable-passage-at">${formatRelativeTimeKo(line.at, props.nowSec)}</span>
                  ${event !== null && line.event && html`
                    <div className="pb-passage-trace">
                      <code>${props.fromJack} → ${props.toJack}</code>
                      <span>${formatDateTimeKo(line.at)} · ${outcomeLabel}</span>
                      ${line.keeperName && line.outcome.kind === 'delivered' && html`
                        <${PassageTurnDetail} turn=${line.event.turn} queued=${queued} />
                      `}
                    </div>
                  `}
                </li>
              `
            })}
          </ol>
        `
      }
    }
  })()

  const open = state.kind !== 'closed'
  return html`
    <button
      type="button"
      className="pb-btn pb-btn--sm"
      data-testid="pb-cable-passages-btn"
      aria-expanded=${open}
      onClick=${toggle}
    >
      ${CABLE_PASSAGES_TEXT.open}
    </button>
    ${open && html`
      <div className="pb-cable-passages" data-testid="pb-cable-passages" role="region" aria-label=${CABLE_PASSAGES_TEXT.region}>
        ${body}
        <button
          type="button"
          className="pb-btn pb-btn--sm pb-cable-passages-reread"
          data-testid="pb-cable-passages-reread"
          disabled=${state.kind === 'reading'}
          onClick=${readNow}
        >
          ${CABLE_PASSAGES_TEXT.reread}
        </button>
      </div>
    `}
  `
}
