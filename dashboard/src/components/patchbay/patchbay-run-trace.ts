import { useEffect, useReducer, useState, type ChangeEvent } from 'react'
import type { TurnApprovals } from '../../api/patchbay-turn-approvals'
import { useFollowedReads } from '../../core/followed-reads'
import { formatDateTimeKo, formatTimeHms } from '../../lib/format-time'
import { html } from '../../lib/html'
import { undeliveredText } from '../../lib/patchbay-delivery'
import type { CablePassageLine } from '../../patchbay/cable-passages'
import type { PassageEvidence } from '../../patchbay/passage-evidence'
import type { PinBoard } from '../../patchbay/run-comparison'
import { bringsOwnerMentions } from '../../patchbay/patchbay-model'
import { channelText, type ChannelNames } from '../../patchbay/patchbay-channel-filter'
import { turnOutcomeLabel } from '../../workspaces/keepers/turn-outcome'
import { timeAfterDelivery } from './patchbay-passage-turn'
import { WaitBreakdown } from './patchbay-wait'
import { RunOrder, runInput } from './patchbay-run-order'
import { approvalSummary, TurnEvents, type Turn } from './patchbay-turn-events'
import { callSummary, useTurnCalls } from './patchbay-turn-calls'

const queueReads = ['gate_queue'] as const
const turnReads = ['connector_turns'] as const

// A passage can fan out to many recipients. The time distinguishes lines of
// the same event in this list only. A turn is always read by its own ref.
export function passageChoice(line: CablePassageLine, attempt: string | null = null, followUp: string | null = null) {
  if (!line.event) return null
  return { event: line.event.ref, keeper: line.keeperName, at: line.at, kind: line.outcome.kind, attempt, followUp }
}

type PassageChoice = NonNullable<ReturnType<typeof passageChoice>>

interface TraceProps {
  readonly lines: readonly CablePassageLine[]
  readonly live: boolean
  readonly showTurn: boolean
  readonly board?: PinBoard
  readonly earlier?: (line: CablePassageLine) => void
  readonly choice: PassageChoice
  readonly choose: (choice: PassageChoice | null) => void
  readonly from: string
  readonly label: string
  readonly names?: ChannelNames
  readonly read: PassageEvidence
}

// A delivery can still be queued after an earlier attempt ended.
// These labels describe only the last read of this page.
function deliveryProgress(line: CablePassageLine) {
  if (line.outcome.kind === 'already_held') return '이미 받은 건'
  if (line.outcome.kind === 'undelivered') return '전달 안 됨'
  const history = line.event?.history
  if (history?.running) return '진행 중'
  if (line.inQueue === true) return '대기열에 있음'
  const last = history?.attempts.at(-1)
  return last && line.inQueue === false && history?.boundary !== 'READ_ERROR'
    ? turnOutcomeLabel(last.outcome) : '턴 미확인'
}

// Only the selected recipient and attempt open any evidence. Changing
// either unmounts the reader, including when a retry reuses the event.
export function RunTrace(props: TraceProps) {
  const { choice, choose } = props
  const index = props.lines.findIndex(item => item.keeperName === choice.keeper
    && item.at === choice.at && item.outcome.kind === choice.kind)
  const line = props.lines[index]
  return html`
    <section className="pb-run" aria-label="실행 기록">
      <header>
        <strong>실행 순서</strong>
        <span>${line ? `수신 턴 기준 · 전달 ${formatDateTimeKo(line.at, true)}` : '선택한 전달이 최근 기록에서 벗어났습니다.'}</span>
        ${(!line || props.lines.length > 1) && html`
          <label>전달 기록 · 마지막 조회
            <select className="pb-dsl-select" aria-label="전달 기록" value=${index}
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
                const next = props.lines[Number(e.currentTarget.value)]
                if (next) choose(passageChoice(next))
              }}>
              ${!line && html`<option value="-1" disabled>전달 선택</option>`}
              ${props.lines.map((item, i) => html`
                <option key=${i} value=${i}>
                  ${i + 1} · ${item.keeperName ?? '수신자 없음'} · ${props.showTurn && item.keeperName && deliveryProgress(item) + ' · '}${formatTimeHms(item.at)}
                </option>
              `)}
            </select>
          </label>
        `}
      </header>
      ${line && props.showTurn && html`<${Recipient} key=${JSON.stringify([choice.keeper, choice.at, choice.kind])} ...${props} line=${line} />`}
    </section>
  `
}

type RecipientProps = TraceProps & { readonly line: CablePassageLine }

function Recipient(props: RecipientProps) {
  const history = props.line.event?.history
  const turns: Turn[] = (history?.attempts ?? []).map(turn => ({ ref: turn.ref, start: turn.start, closed: turn }))
  if (history?.running) turns.push({ ...history.running, closed: null })
  const picked = props.choice.attempt
  // Queue membership survives both a failed read and an earlier attempt.
  // Never substitute a closed attempt for a missing current observation.
  const queued = props.line.inQueue === true && !history?.running
  const turn = picked === null ? (queued ? undefined : turns.at(-1)) : turns.find(t => t.ref === picked)
  const missing = picked !== null && !turn
  const options = turns.length + Number(queued) + Number(missing)
  const chosen = missing ? '' : turn?.ref ?? 'queued'
  return html`
    ${missing && html`<p role="status">선택한 시도를 현재 기록에서 확인할 수 없습니다.</p>`}
    ${options > 1 && html`
      <label>처리 시도
        <select className="pb-dsl-select" value=${chosen}
          onChange=${(e: ChangeEvent<HTMLSelectElement>) => {
            const next = turns.find(t => t.ref === e.currentTarget.value)
            if (next || queued) props.choose(passageChoice(props.line, next?.ref ?? null))
          }}>
          ${missing && html`<option value="" disabled>시도 선택</option>`}
          ${queued && html`<option value="queued">대기열 상태 · ${history?.sample ? '마지막 조회' : '미확인'}</option>`}
          ${turns.map((item, i) => html`
            <option key=${item.ref} value=${item.ref}>
              ${i + 1} · ${formatDateTimeKo(item.start, true)} · ${item.closed ? turnOutcomeLabel(item.closed.outcome) : '진행 중'}
            </option>
          `)}
        </select>
      </label>
    `}
    ${history?.before && props.earlier && html`
      <header>
        <button type="button" className="pb-btn" onClick=${() => props.earlier?.(props.line)}>이전 턴 더 찾기</button>
        <span>${history.attempts.length ? '이전 처리 시도도 찾을 수 있습니다.' : '이전 기록에도 이 사건을 받은 턴이 있을 수 있습니다.'}</span>
      </header>
    `}
    <${RunAttempt} key=${turn?.ref} ...${props} turn=${turn} />
  `
}

function RunAttempt({ line, from, label, names, read, turn, choice, choose, live, board }: RecipientProps & { readonly turn?: Turn }) {
  const [gate, setGate] = useState<TurnApprovals | null>()
  const [version, refresh] = useReducer((v: number) => v + 1, 0)
  const keeper = line.keeperName
  const closed = turn?.closed
  const ref = turn?.ref
  const ended = Boolean(closed)
  useFollowedReads(queueReads, () => {
    if (live && ref) refresh()
  }, keeper)
  useFollowedReads(turnReads, () => {
    if (live && gate?.rows.some(row => row.kind === 'decided' && row.decision === 'approve'
      && row.continuation && row.continuation.attempts.length === 0)) refresh()
  }, keeper)
  useEffect(() => {
    if (!keeper || !ref) return
    const controller = new AbortController()
    setGate(undefined)
    void read.approvals(keeper, ref, controller.signal).catch(() => null).then(value => {
      if (!controller.signal.aborted) setGate(value)
    })
    return () => controller.abort()
  }, [keeper, ref, read, version, ended])
  const calls = useTurnCalls(read, keeper, closed)

  const source = runInput(from, label)
  const elapsed = turn && timeAfterDelivery(line.at, turn.start)
  const delivered = line.outcome.kind === 'delivered'
  const held = line.outcome.kind === 'already_held'
  const tools = new Set([...(calls?.entries ?? []), ...(gate?.rows ?? [])].map(row => row.tool))
  const noTurn = !delivered ? '해당 없음' : '미확인'
  const history = line.event?.history
  const heldAtRead = !turn && choice.attempt === null && line.inQueue === true
  const queued = heldAtRead && history?.sample?.kind === 'waiting'
  const status = heldAtRead ? '대기열에 있음'
    : delivered && !history && line.inQueue === false ? '대기열에 없음 · 턴 미확인' : noTurn
  const empty = { value: queued ? history.attempts.length ? '다음 턴 미확인' : '턴 시작 전' : noTurn, tone: 'unknown' } as const
  const progress = turn && !closed && history?.sample?.kind === 'receiving' ? history.sample : null
  const request = [...tools].join(' · ')
  const pending = progress?.pendingTools ? `결과 대기 ${progress.pendingTools}건` : ''
  const order = html`
    <${RunOrder} observed=${true} values=${{
      input: { value: line.channelId ? `${source} · ${channelText(line.channelId, names)}` : source },
      condition: { value: line.outcome.kind === 'undelivered' ? undeliveredText(line.outcome.reason)
        : held ? '이미 받은 사건' : '통과', tone: delivered ? 'ok' : 'wait' },
      delivery: { value: delivered ? keeper ?? '수신자 미확인' : held ? '중복 전달 없음' : '전달 안 됨' },
      start: turn ? { value: [formatTimeHms(turn.start), elapsed && `전달 ${elapsed}`].filter(Boolean).join(' · ') }
        : { value: status, tone: heldAtRead ? 'wait' : 'unknown' },
      request: turn ? { value: [request, pending].filter(Boolean).join(' · ')
        || (gate === undefined || (closed && calls === undefined) ? '조회 중' : progress ? '조회 시 결과 대기 0건' : '확인된 도구 없음') } : empty,
      approval: turn ? approvalSummary(gate) : queued ? { value: '승인 요청 후 확인' } : empty,
      result: !turn ? empty : closed ? callSummary(calls) : { value: '턴 종료 후 조회', tone: 'wait' },
      end: !turn ? empty : closed
        ? { value: `${formatTimeHms(closed.end)} · ${turnOutcomeLabel(closed.outcome)}` }
        : { value: '진행 중', tone: 'wait' },
    }} />
    ${heldAtRead && !queued && html`<p role="note">
      현재 턴을 확인할 수 없습니다.${history?.attempts.length ? ' 처리 시도에서 이전 턴의 승인과 결과를 확인하세요.' : ''}
    </p>`}
    ${(turn || queued) && history && html`
      <${WaitBreakdown} read=${read} received=${line.at} turn=${turn} history=${history} />
    `}
  `
  if (!turn || !keeper) return html`
    <section className="pb-last" aria-label="마지막 확인">
      <strong>마지막 확인</strong>
      <div className="pb-last-stage" data-last-stage=${heldAtRead ? 'queued' : line.outcome.kind}>
        <strong>${line.outcome.kind === 'undelivered' ? undeliveredText(line.outcome.reason)
          : held ? '이미 받은 사건 · 중복 전달 없음' : heldAtRead ? '대기열에 있음' : '전달됨'}</strong>
        ${delivered && html`<span>${keeper} · ${queued ? '다음 수신 턴 대기' : '수신 턴 미확인'}</span>`}
      </div>
    </section>
    ${order}
  `
  return html`
    <${TurnEvents} keeper=${keeper} turn=${turn} gate=${gate} calls=${calls} read=${read}
      comparison=${closed && board && line.event?.history && delivered ? {
        board, run: { turn: closed, keeper, history: line.event.history, event: line.event.ref, delivered: line.at,
          gate, calls, mention: bringsOwnerMentions({ fromJack: from }) },
      } : undefined}
      selected=${choice.followUp} onSelect=${(ref: string) => choose(passageChoice(line, turn.ref, ref))}>
      ${order}
    <//>
  `
}
