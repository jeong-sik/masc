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
 * Opening or reloading reads the list. Selecting an event also reads its recipients' turn histories.
 * The rack's read of the whole record says from when the record holds lines and how many lines it could not
 * read; the list says both, since its counts depend on them.
 */

import { useCallback, useEffect, useId, useRef, useState } from 'react'
import type {
  CablePassageLine, CablePassageOutcome, CablePassagesOutcome, ReadCablePassages,
} from '../../patchbay/cable-passages'
import { accessLost, type ApiError } from '../../core/transport'
import type { RunSample } from '../../patchbay/run-comparison'
import { PinNotice } from './patchbay-comparison'
import { PickPassage } from './patchbay-study-reference'
import { referenceOf } from '../../patchbay/study-reference'
import { retainEarlier, withEarlier } from '../../patchbay/cable-passages'
import type { PassageEvidence } from '../../patchbay/passage-evidence'
import { useFollowedReads } from '../../core/followed-reads'
import { PassagePages, PassageSearch, newestPage, type PassagePage } from './patchbay-passage-search'
import { sessionEpoch } from '../../core/auth'
import { useEpochAdvance } from '../../lib/use-epoch-advance'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { PassageTurnDetail } from './patchbay-passage-turn'
import { passageChoice, RunTrace } from './patchbay-run-trace'
import { channelText, type ChannelNames } from '../../patchbay/patchbay-channel-filter'
import { formatRelativeTimeKo, parseInJack } from '../../patchbay/patchbay-model'
import { QUEUED_ROWS_TEXT, queuedBeyondLogText } from './patchbay-queued-rows'
import {
  unreadQueuesText,
  isUndeliveredFault,
  undeliveredText,
  type CableUndeliveredReason,
} from '../../lib/patchbay-delivery'
import './patchbay-cable-passages.css'

/** How many of a cable's lines the strip lists. */
export const CABLE_PASSAGES_SHOWN = 10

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
 * went on through it. A cable into a panel seat leaves no line, so it needs no word of its own here.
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
  | {
      readonly kind: 'read'
      readonly outcome: CablePassagesOutcome
      readonly stale?: string
      readonly recipient?: 'checking' | 'retry'
    }
  | { readonly kind: 'failed'; readonly error: ApiError }

export interface CablePassageLogProps {
  readonly patchId: string
  /** Last server read for this saved patch. Never the locally edited draft. */
  readonly savedRevision?: string | null
  readonly cableId: string
  /** The cable's emitting jack. */
  readonly fromJack: string
  /** The cable's receiving jack. */
  readonly toJack: string
  readonly fromLabel?: string
  readonly toLabel?: string
  /** The reader picked a stored cable through the rack's trace control. */
  readonly startOpen?: boolean
  /** The enclosing disclosure opens and unmounts the log. */
  readonly embedded?: boolean
  /** Unix seconds: the oldest line the whole record holds. Null when it holds none, or was not read. */
  readonly recordOldestAt: number | null
  /** The record's lines the server could not read. Null when it did not read the record. */
  readonly unreadableLines: number | null
  readonly read: ReadCablePassages
  readonly evidence?: PassageEvidence
  /** The names of the channels the lines' posts came from, as far as the reader may know them. */
  readonly channelNames?: ChannelNames
  readonly nowSec: number
}

type Selection = ReturnType<typeof passageChoice>

type Load =
  | { readonly kind: 'open'; readonly cursor?: string | null }
  | { readonly kind: 'follow' | 'recipient'; readonly cursor: string; readonly scope: 'membership' | 'history' }
  | { readonly kind: 'older'; readonly lines: CablePassageLines; readonly line: CablePassageLine }

// A Gate request may be the first notice after receipt. Recheck the
// queued event on the same coalesced read before looking up approvals.
const turnReads = ['connector_turns', 'patchbay', 'gate_queue', 'cable_queue_sample', 'cable_queue_membership'] as const
const noSelection = [] as const

/** The strip's 통과 기록 button and, while open, the list under the strip's controls.
 *  Mount it with the log key from savedPassageRoute so a different session,
 *  patch, cable or pair of jacks starts closed. */
export function CablePassageLog(props: CablePassageLogProps) {
  const { patchId, cableId, fromJack, toJack, read } = props
  const startOpen = props.embedded || props.startOpen
  const [state, setState] = useState<LogState>({ kind: 'closed' })
  const [page, setPage] = useState(newestPage)
  const [choice, choose] = useState<Selection>(null)
  const [live, setLive] = useState(true)
  const [pinned, setPinned] = useState<RunSample | null>(null)
  const baseline = useRef<RunSample | null>(null)
  // Capture the pin with the request without reopening the list on each pin.
  const pin = useCallback((value: RunSample | null) => {
    baseline.current = value
    setPinned(value)
  }, [])
  const event = choice?.event ?? null
  const listId = useId()
  const pending = useRef<AbortController | null>(null)
  const dirty = useRef(false)

  function close() {
    pending.current?.abort()
    pending.current = null
    dirty.current = false
    choose(null)
    pin(null)
    setPage(newestPage)
    setLive(true)
    setState({ kind: 'closed' })
  }
  useEpochAdvance(sessionEpoch.value, close)
  useEffect(() => () => pending.current?.abort(), [])

  const readNow = useCallback((selection: Selection = null, target = newestPage, load: Load = { kind: 'open' }) => {
    const cursor = (load.kind === 'older' ? load.lines.currentCursor : load.cursor) ?? target.cursors.at(-1)
    const prior = load.kind === 'older' ? load.line.event?.history : undefined
    const earlier = prior?.before ? { before: prior.before, keeperName: prior.keeper } : undefined
    const checked = baseline.current
    const page = cursor || earlier || Object.keys(target.filters).length ? { ...target.filters, cursor } : undefined
    const request = page || checked ? { page, earlier, pinnedKeeper: checked?.keeper } : undefined
    if (load.kind === 'recipient') {
      // Keep the recipient picker mounted, including its keyboard focus.
      // Selecting a peer does not change whether the reader follows updates.
      choose(selection)
      setState(old => old.kind === 'read' ? { ...old, recipient: 'checking' } : old)
    } else if (load.kind !== 'follow') {
      choose(selection)
      // Keep the first page's anchor across both selection and follow-up
      // failures. Only an explicit return to newest should let it move.
      setPage(selection && cursor && !target.cursors.length ? { ...target, cursors: [cursor] } : target)
      setLive(load.kind !== 'older')
      setState({ kind: 'reading' })
    }
    dirty.current = false
    pending.current?.abort()
    const controller = new AbortController()
    pending.current = controller
    const args = [patchId, cableId, fromJack, toJack, CABLE_PASSAGES_SHOWN, controller.signal] as const
    // A cable can be visible without this recipient's turn history.
    // Omitting historyForEvent makes the server skip every turn log.
    const receipt = 'scope' in load && load.scope === 'membership' ? undefined : selection?.event
    const reading = request ? read(...args, receipt, request)
      : receipt ? read(...args, receipt) : read(...args)
    void reading.then(res => {
      if (controller.signal.aborted) return
      pending.current = null
      if (!res.ok) {
        const error = res.error
        const temporary = !accessLost(error) && (error.kind === 'network' || error.kind === 'timeout'
          || (error.kind === 'server' && error.retryable))
        if (!temporary) pin(null)
        setState(old => {
          if (temporary && load.kind === 'recipient' && old.kind === 'read') {
            return { ...old, recipient: 'retry', stale: error.message }
          }
          if (temporary && load.kind === 'follow' && old.kind === 'read') return { ...old, stale: error.message }
          if (temporary && load.kind === 'older') return { kind: 'read', outcome: load.lines, stale: error.message }
          return { kind: 'failed', error }
        })
        return
      }
      const outcome = load.kind === 'older' ? withEarlier(load.lines, load.line, res.value) : res.value
      if (outcome.kind === 'unreadable') pin(null)
      else if (checked && baseline.current === checked && res.value.kind === 'lines'
        && !res.value.pinnedKeeperReadable) pin(null)
      else if (selection?.kind === 'delivered') {
        // A visible cable can outlive access to its recipient's turn log.
        const visible = outcome.newest.some(line => line.event?.ref === selection.event
          && line.keeperName === selection.keeper && line.at === selection.at && line.event?.history)
        if (!visible && baseline.current?.keeper === selection.keeper) pin(null)
      }
      const stale = load.kind === 'older' && outcome === load.lines
        ? '이전 턴을 읽지 못했습니다. 확인된 구간은 유지했습니다. 이전 턴 더 찾기로 다시 시도할 수 있습니다.' : undefined
      setState(old => ({
        kind: 'read', stale,
        outcome: load.kind === 'recipient' && old.kind === 'read' ? retainEarlier(old.outcome, outcome) : outcome,
      }))
    })
  }, [read, patchId, cableId, fromJack, toJack, pin])
  useEffect(() => { if (startOpen) readNow() }, [startOpen, readNow])
  const current = state.kind === 'read' && state.outcome.kind === 'lines' ? state.outcome : null
  const anchor = page.cursors.at(-1) ?? current?.currentCursor
  const recipient = state.kind === 'read' ? state.recipient : undefined
  const selected = choice && !recipient ? current?.newest.find(line => line.event?.ref === choice.event
    && line.keeperName === choice.keeper && line.at === choice.at && line.outcome.kind === choice.kind) : null
  const waiting = selected?.inQueue === true
  const membershipOnly = selected?.keeperName != null && selected.outcome.kind === 'delivered' && !selected.event?.history
  // Keep the page pinned across appends. A burst during an in-flight read
  // needs one trailing read, not a stream of aborts or a lost close.
  const follow = useCallback(() => {
    if (!live || !choice || !anchor) return
    if (pending.current) { dirty.current = true; return }
    if (!waiting) { dirty.current = false; return }
    if (document.visibilityState === 'hidden') dirty.current = true
    else readNow(choice, page, { kind: 'follow', cursor: anchor, scope: membershipOnly ? 'membership' : 'history' })
  }, [live, choice, anchor, waiting, membershipOnly, readNow, page])
  useFollowedReads(live && choice?.keeper ? turnReads : noSelection, follow, choice?.keeper,
    due => !membershipOnly || due.includes('cable_queue_membership') || due.includes('patchbay'))
  useEffect(() => {
    if (dirty.current) follow()
    const resume = () => { if (dirty.current && document.visibilityState !== 'hidden') follow() }
    document.addEventListener('visibilitychange', resume)
    return () => document.removeEventListener('visibilitychange', resume)
  }, [follow, state])

  const readRecipient = (next: NonNullable<Selection>, cursor: string) => readNow(next, page, {
    kind: 'recipient', cursor, scope: next.kind === 'delivered' && next.keeper ? 'history' : 'membership',
  })
  const selectReceipt = (next: Selection) => {
    // Notices follow only the selected Keeper. Even a visible peer may
    // have finished while we were looking at a different recipient.
    if (next && choice && anchor && (next.keeper !== choice.keeper || next.at !== choice.at || next.kind !== choice.kind)) {
      readRecipient(next, anchor)
    } else choose(next)
  }
  const openPage = (next: PassagePage) => readNow(null, next)
  const toggle = () => state.kind === 'closed' ? readNow() : close()
  const reload = () => readNow(choice, page, { kind: 'open', cursor: choice && anchor })

  const end = cablePassageEndOf(props.toJack)
  const recordNotes = [
    ...(props.unreadableLines !== null && props.unreadableLines > 0 ? [unreadableLinesText(props.unreadableLines)] : []),
    ...(props.recordOldestAt === null ? [] : [recordSinceText(props.recordOldestAt)]),
  ]
  const recordNoteLines = recordNotes.map((note) => html`
    <p key=${note} className="pb-cable-passages-note" data-testid="pb-cable-passages-record-note">${note}</p>
  `)

  const reread = html`
    <button type="button"
      className="pb-btn pb-btn--sm pb-cable-passages-reread"
      data-testid="pb-cable-passages-reread"
      disabled=${state.kind === 'reading'}
      onClick=${recipient && choice && anchor ? () => readRecipient(choice, anchor) : reload}
    >${CABLE_PASSAGES_TEXT.reread}</button>
  `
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
        if (event === null && outcome.newest.length === 0) {
          return html`
            ${page.cursors.length > 0 && html`
              <${PassagePages} page=${page} cursor=${outcome.currentCursor} next=${outcome.nextCursor} open=${openPage} />
            `}
            <p className="pb-cable-passages-note" role="status">${page.cursors.length > 0
              ? '이 페이지에 표시할 통과 기록이 없습니다.'
              : Object.keys(page.filters).length
                ? '조건에 맞는 통과 기록이 없습니다.'
                : CABLE_PASSAGES_TEXT.none}</p>
            ${recordNoteLines}
          `
        }
        const visible = event === null ? outcome.newest : outcome.newest.filter(line => line.event?.ref === event)
        return html`
          ${recordNoteLines}
          ${!recipient && state.stale && html`<p role="alert">갱신 실패 · 직전 조회 결과를 표시 중입니다. ${state.stale}</p>`}
          ${event === null && html`
            <${PassagePages} page=${page} cursor=${outcome.currentCursor} next=${outcome.nextCursor} open=${openPage} />
          `}
          ${outcome.total > outcome.newest.length && html`
            <p className="pb-cable-passages-note">${page.cursors.length || Object.keys(page.filters).length
              ? `이 페이지 ${outcome.newest.length}건 · 케이블 전체 ${outcome.total}건`
              : cablePassagesCountText(outcome.newest.length, outcome.total)}</p>
          `}
          ${queuedNotes(outcome).map((note) => html`
            <p key=${note} className="pb-cable-passages-note" role="status" data-testid="pb-cable-passages-queued-note">
              ${note}
            </p>
          `)}
          ${event !== null && html`
            <div className="pb-passage-selection">
              <strong>이 케이블에서 같은 사건을 받은 기록</strong>
              <button type="button" className="pb-btn" onClick=${() => {
                pending.current?.abort()
                pending.current = null
                dirty.current = false
                if (recipient) setState({ kind: 'read', outcome, stale: state.stale })
                choose(null)
              }}>전체 기록 보기</button>
              ${anchor && html`
                <button type="button" className="pb-btn" aria-pressed=${live} disabled=${recipient === 'checking'} onClick=${() => {
                  if (!live) { reload(); return }
                  pending.current?.abort()
                  pending.current = null
                  dirty.current = false
                  setLive(false)
                }}>${live ? '자동 갱신 켜짐' : '최신 턴부터 다시 추적'}</button>
              `}
              ${reread}
              ${visible.length === 0
                ? html`<span role="status">이 사건이 최근 통과 기록 목록을 벗어났습니다.</span>`
                : recipient === 'checking' ? html`<span role="status">선택한 수신자의 기록을 읽는 중…</span>`
                : recipient === 'retry' ? html`<span role="alert">
                    수신자 목록은 직전 조회 기준입니다. 선택한 기록은 ‘다시 불러오기’로 확인하세요. ${state.stale}
                  </span>`
                : membershipOnly ? html`<span role="status">${waiting && live && anchor
                  ? '대기열 상태만 자동 갱신합니다. 턴 이력은 ‘다시 불러오기’로 확인하세요.'
                  : '턴 이력을 확인할 수 없습니다. 대기열 상태만으로 처리 결과를 알 수 없습니다.'}</span>`
                : html`<span>대기 시간은 마지막 조회 기준입니다. 이 사건을 받은 턴의 승인 요청과 판정은 6단계에서 확인합니다.</span>`}
              <details><summary>사건 참조값 보기</summary><code>${event}</code></details>
            </div>
          `}
          ${props.evidence && event === null && html`
            <p className="pb-cable-passages-note pb-run-pick">사건을 선택하면 해당 턴의 승인과 실행 결과까지 볼 수 있습니다.</p>
          `}
          ${props.evidence && choice && visible.length > 0 && html`
            <${RunTrace} key=${choice.event} read=${props.evidence} lines=${visible} from=${fromJack}
              choice=${choice} choose=${selectReceipt} showTurn=${!recipient} live=${live} board=${{ pinned, pin }}
              earlier=${anchor ? (line: CablePassageLine) => readNow(choice, page, { kind: 'older', lines: outcome, line }) : undefined}
              label=${props.fromLabel ?? fromJack} names=${props.channelNames} />
          `}
          <ol className="pb-cable-passages-list">
            ${visible.map((line, index) => {
              const [outcomeLabel, outcomeTone] = passageOutcomeLabel(line.outcome, end)
              // The record says the row was added. While the queue still holds it the line says so, in the
              // tone of work under way: a running turn may be reading it.
              const queued = line.inQueue === true
              const reference = event !== null && line.event ? referenceOf(props, line) : null
              const id = `${listId}-${index}`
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
                      title="이 사건의 전달과 처리 보기" aria-describedby=${`${id}-keeper ${id}-state ${id}-at`}
                      onClick=${() => readNow(passageChoice(line), page, { kind: 'open', cursor: outcome.currentCursor })}>
                      ${line.channelId === null ? line.subjectKey : channelText(line.channelId, props.channelNames)}
                    </button>
                  ` : html`
                    <span className="pb-cable-passage-subject">
                      ${line.channelId === null ? line.subjectKey : channelText(line.channelId, props.channelNames)}
                    </span>
                  `}
                  <span id=${id + '-keeper'} className="pb-cable-passage-keeper">${line.keeperName ?? ''}</span>
                  <span id=${id + '-state'} className="pb-cable-passage-outcome" data-tone=${queued ? 'info' : outcomeTone}>
                    ${queued ? QUEUED_ROWS_TEXT.inQueue : outcomeLabel}
                  </span>
                  <span id=${id + '-at'} className="pb-cable-passage-at">${props.evidence
                    ? formatDateTimeKo(line.at, true) : formatRelativeTimeKo(line.at, props.nowSec)}</span>
                  ${event !== null && line.event && html`
                    <div className="pb-passage-trace">
                      <div className="pb-passage-path" title=${`${fromJack} → ${toJack}`}>
                        <strong>${props.fromLabel ?? fromJack}</strong>
                        <span data-tone=${outcomeTone}>${outcomeLabel}</span>
                        <strong>${props.toLabel ?? toJack}</strong>
                      </div>
                      <time>${formatDateTimeKo(line.at)}</time>
                      ${line.patchRevision ? html`
                        <details className="pb-passage-revision">
                          <summary>${!props.savedRevision ? '배선 판본 · 저장본 비교 불가'
                            : line.patchRevision === props.savedRevision
                              ? '배선 판본 · 최근 읽은 저장본과 같음'
                              : '배선 판본 · 최근 읽은 저장본과 다름'}</summary>
                          <span>경로를 정할 때 사용한 패치</span>
                          <code>${line.patchRevision}</code>
                          <small>패치 전체를 비교합니다. 이름이나 설명이 바뀌어도 판본이 달라집니다.</small>
                        </details>
                      ` : html`<span>배선 판본 미기록</span>`}
                      ${line.event.verificationId && html`<code>제출 ${line.event.verificationId}</code>`}
                      ${reference && html`<${PickPassage} item=${reference} />`}
                      ${!recipient && line.keeperName && line.outcome.kind === 'delivered' && html`
                        <${PassageTurnDetail} history=${line.event.history} queued=${queued} receivedAt=${line.at} />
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
    ${!props.embedded && html`<button
      type="button"
      className="pb-btn pb-btn--sm"
      data-testid="pb-cable-passages-btn"
      aria-expanded=${open}
      onClick=${toggle}
    >
      ${CABLE_PASSAGES_TEXT.open}
    </button>`}
    ${open && html`
      <div className="pb-cable-passages" data-testid="pb-cable-passages" role="region" aria-label=${CABLE_PASSAGES_TEXT.region}>
        ${event === null && html`<${PassageSearch} page=${page} open=${openPage} />`}
        ${current && pinned && html`<${PinNotice} pinned=${pinned} pin=${pin} />`}
        ${body}
        ${event !== null && (state.kind === 'failed' || (state.kind === 'read' && state.outcome.kind === 'unreadable')) && html`
          <button type="button" className="pb-btn" onClick=${() => readNow()}>전체 기록 보기</button>
        `}
        ${(event === null || !current || !current.newest.length) && reread}
      </div>
    `}
  `
}
