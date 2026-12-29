import { useEffect, useReducer, useState, type ChangeEvent } from 'react'
import type { TurnApproval, TurnApprovals } from '../../api/patchbay-turn-approvals'
import { useFollowedReads } from '../../core/followed-reads'
import { formatDateTimeKo, formatTimeHms } from '../../lib/format-time'
import { approvalPhaseView, decisionSourceBadge, gateDecisionLabel } from '../../lib/gate-approval-labels'
import { html } from '../../lib/html'
import type { RecordedToolOutcome } from '../../lib/recorded-tool-outcome'
import type { CablePassageLine, PassageAttempt } from '../../patchbay/cable-passages'
import type { PassageEvidence, TurnCalls } from '../../patchbay/passage-evidence'
import { channelText, type ChannelNames } from '../../patchbay/patchbay-channel-filter'
import { inboxItemPath } from '../../routes/paths'
import { turnOutcomeLabel } from '../keepers/turn-outcome'
import { RunOrder, runInput } from './patchbay-run-order'

const outcomes: Record<RecordedToolOutcome, string> = {
  succeeded: '성공', failed: '실패', deferred: '보류', unsettled: '결과 미확정', malformed: '결과 확인 불가',
}
const queueReads = ['gate_queue'] as const

type Turn = { ref: string; start: number; closed: PassageAttempt | null }

function approvalLabel(row: TurnApproval) {
  if (row.kind === 'decided') return `${decisionSourceBadge(row.source)?.label} · ${gateDecisionLabel(row.decision)}`
  return row.person ? '사람 확인 대기' : approvalPhaseView(row.phase).label
}

function approvalSummary(gate: TurnApprovals | null | undefined) {
  if (gate === undefined) return { value: '조회 중' }
  if (!gate) return { value: '확인 불가', tone: 'unknown' } as const
  const labels = [...new Set(gate.rows.map(approvalLabel))]
  if (!labels.length) return { value: gate.queueRead && gate.windowMinutes !== null && !gate.partial
    ? '조회 범위에 없음' : '확인된 기록 없음', tone: 'unknown' } as const
  const refused = gate.rows.some(row => row.kind === 'decided' && row.decision === 'reject')
  const pending = gate.rows.some(row => row.kind === 'pending')
  return { value: labels.join(' · '), tone: refused ? 'error' : pending ? 'wait' : 'ok' } as const
}

function callSummary(calls: TurnCalls | null | undefined) {
  if (calls === undefined) return { value: '조회 중' }
  if (!calls) return { value: '확인 불가', tone: 'unknown' } as const
  if (!calls.entries.length) return { value: '호출 기록 없음', tone: 'unknown' } as const
  const counts = new Map<RecordedToolOutcome, number>()
  for (const entry of calls.entries) counts.set(entry.outcome, (counts.get(entry.outcome) ?? 0) + 1)
  const failed = counts.has('failed') || counts.has('malformed')
  const waiting = counts.has('deferred') || counts.has('unsettled')
  return { value: [...counts].map(([key, n]) => `${outcomes[key]} ${n}건`).join(' · '),
    tone: failed ? 'error' : waiting ? 'wait' : 'ok' } as const
}

function TurnEvents({ gate, calls }: {
  readonly gate?: TurnApprovals | null
  readonly calls?: TurnCalls | null
}) {
  const records = [
    ...(gate?.rows ?? []).map(row => ({ at: row.at, tool: row.tool, label: approvalLabel(row), approval: row })),
    ...(calls?.entries ?? []).map(row => ({ at: row.at, tool: row.tool, label: outcomes[row.outcome], approval: null })),
  ].sort((a, b) => a.at - b.at)
  return html`
    ${records.length > 0 && html`
      <ol className="pb-run-events" aria-label="이 턴의 승인과 도구 기록">
        ${records.map(({ at, tool, label, approval }, i) => html`
          <li key=${i}>
            <time>${formatDateTimeKo(at, true)}</time>
            <span>${approval ? approval.kind === 'pending' ? '승인 요청' : '승인 결정' : '도구 결과'}</span>
            <code>${tool}</code>
            ${approval?.kind === 'pending'
              ? html`<a href=${'#' + inboxItemPath('channel_gate', approval.id)}>${label} ↗</a>`
              : html`<strong>${label}</strong>`}
          </li>
        `)}
      </ol>
    `}
    <p>턴에 여러 입력이 함께 들어올 수 있습니다. 승인과 실제 실행 결과는 따로 기록됩니다.</p>
    ${gate === null && html`<p role="alert">승인 기록을 읽지 못했습니다.</p>`}
    ${gate && html`
      <p>${gate.queueRead ? '' : '승인 대기열 확인 불가 · '}
        ${gate.windowMinutes === null ? '최근 결정 확인 불가' : `승인 결정은 최근 ${gate.windowMinutes}분 범위입니다.`}
        ${gate.partial && ' 일부 기록이 빠졌거나 턴을 확인할 수 없습니다.'}
      </p>
    `}
    ${calls === null && html`<p role="alert">도구 실행 기록을 읽지 못했습니다.</p>`}
    ${calls?.truncated && html`<p role="note">이 턴의 최근 호출만 표시합니다.</p>`}
    ${calls?.gap && html`<p role="note">실행 기록에 공백이 있습니다.</p>`}
    ${calls?.reversed && html`<p role="note">시계가 뒤로 이동해 기록 시각과 실행 순서가 다를 수 있습니다.</p>`}
  `
}

interface TraceProps {
  readonly lines: readonly CablePassageLine[]
  readonly from: string
  readonly label: string
  readonly names?: ChannelNames
  readonly read: PassageEvidence
}

// Only the selected recipient and attempt open any evidence. Changing
// either unmounts the reader, including when a retry reuses the event.
export function RunTrace(props: TraceProps) {
  const [index, select] = useState(0)
  const line = props.lines[index]
  if (!line) return null
  return html`
    <section className="pb-run" aria-label="실행 기록">
      <header>
        <strong>실행 순서</strong>
        <span>통과 기록 · ${formatDateTimeKo(line.at, true)}</span>
        ${props.lines.length > 1 && html`
          <label>전달 기록
            <select className="pb-dsl-select" value=${index}
              onChange=${(e: ChangeEvent<HTMLSelectElement>) => select(Number(e.currentTarget.value))}>
              ${props.lines.map((item, i) => html`
                <option key=${i} value=${i}>${i + 1} · ${item.keeperName ?? '수신자 없음'} · ${formatTimeHms(item.at)}</option>
              `)}
            </select>
          </label>
        `}
      </header>
      <${Recipient} key=${index} ...${props} line=${line} />
    </section>
  `
}

type RecipientProps = TraceProps & { readonly line: CablePassageLine }

function Recipient(props: RecipientProps) {
  const history = props.line.event?.history
  const turns: Turn[] = (history?.attempts ?? []).map(turn => ({ ref: turn.ref, start: turn.start, closed: turn }))
  if (history?.running) turns.push({ ...history.running, closed: null })
  const [picked, pick] = useState<string | null>(null)
  const turn = turns.find(t => t.ref === picked) ?? turns.at(-1)
  return html`
    ${turn && turns.length > 1 && html`
      <label>처리 시도
        <select className="pb-dsl-select" value=${turn.ref}
          onChange=${(e: ChangeEvent<HTMLSelectElement>) => pick(e.currentTarget.value)}>
          ${turns.map((item, i) => html`
            <option key=${item.ref} value=${item.ref}>
              ${i + 1} · ${formatDateTimeKo(item.start, true)} · ${item.closed ? turnOutcomeLabel(item.closed.outcome) : '진행 중'}
            </option>
          `)}
        </select>
      </label>
    `}
    <${RunAttempt} key=${turn?.ref} ...${props} turn=${turn} />
  `
}

function RunAttempt({ line, from, label, names, read, turn }: RecipientProps & { readonly turn?: Turn }) {
  const [gate, setGate] = useState<TurnApprovals | null>()
  const [calls, setCalls] = useState<TurnCalls | null>()
  const [version, refresh] = useReducer((v: number) => v + 1, 0)
  const keeper = line.keeperName
  const closed = turn?.closed
  const ref = turn?.ref
  useFollowedReads(queueReads, refresh)
  useEffect(() => {
    if (!keeper || !ref) return
    const controller = new AbortController()
    setGate(undefined)
    void read.approvals(keeper, ref, controller.signal).catch(() => null).then(value => {
      if (!controller.signal.aborted) setGate(value)
    })
    return () => controller.abort()
  }, [keeper, ref, read, version])
  useEffect(() => {
    if (!keeper || !closed) return
    const controller = new AbortController()
    void read.calls(keeper, closed, controller.signal).catch(() => null).then(value => {
      if (!controller.signal.aborted) setCalls(value)
    })
    return () => controller.abort()
  }, [keeper, closed, read])

  const source = runInput(from, label)
  const delivered = line.outcome.kind === 'delivered'
  const held = line.outcome.kind === 'already_held'
  const tools = new Set([...(calls?.entries ?? []), ...(gate?.rows ?? [])].map(row => row.tool))
  const noTurn = !delivered ? '해당 없음' : '미확인'
  const status = line.inQueue === true ? '대기열에 있음' : noTurn
  const empty = { value: noTurn, tone: 'unknown' } as const
  return html`
    <${RunOrder} observed=${true} values=${{
      input: { value: line.channelId ? `${source} · ${channelText(line.channelId, names)}` : source },
      condition: { value: delivered ? '통과' : held ? '이미 받은 사건' : '미전달', tone: delivered ? 'ok' : 'wait' },
      delivery: { value: delivered ? keeper ?? '수신자 미확인' : held ? '중복 전달 없음' : '전달 안 됨' },
      start: turn ? { value: formatTimeHms(turn.start) } : { value: status, tone: 'unknown' },
      request: turn ? { value: [...tools].join(' · ') || (closed && calls === undefined ? '조회 중' : '확인된 도구 없음') } : empty,
      approval: turn ? approvalSummary(gate) : empty,
      result: !turn ? empty : closed ? callSummary(calls) : { value: '턴 종료 후 조회', tone: 'wait' },
      end: !turn ? empty : closed
        ? { value: `${formatTimeHms(closed.end)} · ${turnOutcomeLabel(closed.outcome)}` }
        : { value: '진행 중', tone: 'wait' },
    }} />
    ${turn && html`<${TurnEvents} gate=${gate} calls=${calls} />`}
  `
}
