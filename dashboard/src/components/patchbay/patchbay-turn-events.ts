import { useId, type ChangeEvent, type ReactNode } from 'react'
import type { TurnApproval, TurnApprovals } from '../../api/patchbay-turn-approvals'
import { formatDateTimeKo, formatDuration, SECONDS_PER_MINUTE, unixSecondsToDate } from '../../lib/format-time'
import { approvalPhaseView, decisionSourceBadge, gateDecisionLabel } from '../../lib/gate-approval-labels'
import { html } from '../../lib/html'
import { callSummary, outcomes, useTurnCalls } from './patchbay-turn-calls'
import type { PassageAttempt } from '../../patchbay/cable-passages'
import type { PassageEvidence, TurnCalls } from '../../patchbay/passage-evidence'
import { connectorTimelinePath, inboxItemPath } from '../../routes/paths'
import { deliveryProofs, DeliveryTrail, elapsed, LastApproval, receiptLabel, stepLabel } from './patchbay-delivery'
import type { ComparisonInput } from './patchbay-comparison'
import { RunInputDetails } from './patchbay-run-input'
import { turnOutcomeLabel } from '../../workspaces/keepers/turn-outcome'

export type Turn = { ref: string; start: number; closed: PassageAttempt | null }

function approvalLabel(row: TurnApproval) {
  if (row.kind === 'decided') return `${decisionSourceBadge(row.source)?.label} · ${gateDecisionLabel(row.decision)}`
  return row.person ? '사람 확인 대기' : approvalPhaseView(row.phase).label
}

export function approvalSummary(gate: TurnApprovals | null | undefined) {
  if (gate === undefined) return { value: '조회 중' }
  if (!gate) return { value: '확인 불가', tone: 'unknown' } as const
  const labels = [...new Set(gate.rows.map(approvalLabel))]
  if (!labels.length) return { value: gate.queueRead && gate.windowMinutes !== null && !gate.partial
    ? '조회 범위에 없음' : '확인된 기록 없음', tone: 'unknown' } as const
  const refused = gate.rows.some(row => row.kind === 'decided' && row.decision === 'reject')
  const pending = gate.rows.some(row => row.kind === 'pending')
  return { value: labels.join(' · '), tone: refused ? 'error' : pending ? 'wait' : 'ok' } as const
}

type FollowUp = { attempt: PassageAttempt; decisions: TurnApproval[] }

// A single follow-up may take several decisions. Read its call span once.
// The server established each edge by a Hitl stimulus with the approval id.
function continuations(gate?: TurnApprovals | null) {
  const byRef = new Map<string, FollowUp>()
  let incomplete = false
  for (const decision of gate?.rows ?? []) {
    if (decision.kind !== 'decided') continue
    const history = decision.continuation
    if (history?.boundary !== 'LOG_START') incomplete = true
    for (const attempt of history?.attempts ?? []) {
      const found = byRef.get(attempt.ref)
      if (found) found.decisions.push(decision)
      else byRef.set(attempt.ref, { attempt, decisions: [decision] })
    }
  }
  return { byRef, incomplete }
}

type Entry = { at: number | null; kind: string; tool?: string; label?: string; href?: string; linked?: boolean }

function callEvents(calls?: TurnCalls | null, linked = false): Entry[] {
  return (calls?.entries ?? []).map(row => ({
    at: row.at, kind: linked ? '후속 도구 결과' : '도구 결과', tool: row.tool, linked,
    label: [outcomes[row.outcome], row.durationMs === undefined ? '미측정'
      : row.durationMs > 0 && row.durationMs < 1 ? '<1ms' : elapsed(0, row.durationMs / 1000), receiptLabel(row)].filter(Boolean).join(' · '),
  }))
}

function callNotes(calls: TurnCalls | null | undefined, scope: string) {
  return html`
    ${calls === null && html`<p role="alert">${scope}의 도구 실행 기록을 읽지 못했습니다.</p>`}
    ${calls?.truncated && html`<p role="note">${scope}의 최근 호출만 표시합니다.</p>`}
    ${calls?.gap && html`<p role="note">${scope}의 실행 기록에 공백이 있습니다.</p>`}
    ${calls?.reversed && html`<p role="note">${scope} 도중 시계가 뒤로 이동해 기록 시각과 실행 순서가 다를 수 있습니다.</p>`}
  `
}

export function TurnEvents({ gate, calls, turn, read, keeper, selected, onSelect, comparison, children }: {
  readonly children?: ReactNode
  readonly comparison?: ComparisonInput
  readonly gate?: TurnApprovals | null
  readonly calls?: TurnCalls | null
  readonly turn: Turn
  readonly keeper: string
  readonly read: PassageEvidence
  readonly selected: string | null
  readonly onSelect: (ref: string) => void
}) {
  const { byRef, incomplete } = continuations(gate)
  const next = selected === null ? (byRef.size === 1 ? byRef.values().next().value : undefined) : byRef.get(selected)
  const attempt = next?.attempt
  const nextCalls = useTurnCalls(read, keeper, attempt)
  const prefix = useId() + '-decision-'
  const proofs = deliveryProofs(gate?.rows ?? [], calls, nextCalls, next?.decisions)
  const records: Entry[] = [
    { at: turn.start, kind: '수신 턴 시작' },
    ...(gate?.rows ?? []).flatMap(row => row.kind === 'decided' ? (row.steps ?? []).map(step => ({
      at: step.at, kind: stepLabel[step.kind], tool: row.tool,
    })) : []),
    ...(gate?.rows ?? []).map(row => ({
      at: row.at, kind: row.kind === 'pending' ? '승인 요청' : '승인 결정',
      tool: row.tool, label: approvalLabel(row),
      href: row.kind === 'pending' ? '#' + inboxItemPath('channel_gate', row.id) : undefined,
    })),
    ...callEvents(calls),
  ]
  if (turn.closed) records.push({ at: turn.closed.end, kind: '수신 턴 종료', label: turnOutcomeLabel(turn.closed.outcome) })
  if (attempt && next) {
    records.push(
      { at: attempt.start, kind: '후속 턴 시작', linked: true, tool: next.decisions.map(d => d.tool).join(' · '),
        label: '승인 결정 수신' },
      ...callEvents(nextCalls, true),
      { at: attempt.end, kind: '후속 턴 종료', linked: true, label: turnOutcomeLabel(attempt.outcome),
        href: '#' + connectorTimelinePath({ kind: 'turn', keeper, turnRef: attempt.ref, from: attempt.start, until: attempt.until }) },
    )
  }
  records.sort((a, b) => {
    if (a.at === null) return b.at === null ? 0 : 1
    return b.at === null ? -1 : a.at - b.at
  })
  return html`
    <section className="pb-last" aria-label="마지막 확인">
      <strong>${proofs.length ? '마지막 확인 · 이 턴의 승인별 기록' : '마지막 확인'}</strong>
      ${proofs.length ? proofs.map((proof, index) => html`
        <${LastApproval} key=${proof.row.id} proof=${proof} index=${index} target=${prefix + index} />
      `) : html`
        <div className="pb-last-stage" data-last-stage=${turn.closed ? 'closed' : 'started'}>
          <strong>${turn.closed ? `수신 턴 종료 · ${turnOutcomeLabel(turn.closed.outcome)}` : '수신 턴 시작'}</strong>
          <span>${gate === undefined ? '승인 조회 중' : gate === null ? '승인 조회 실패' : '승인 기록 · ' + approvalSummary(gate).value}
          ${turn.closed && ` · 이 턴의 도구 결과 ${callSummary(calls).value}`}</span>
        </div>
      `}
    </section>
    ${children}
    <header>
      <strong>시간순 기록</strong>
      ${byRef.size > 0 && (!next || byRef.size > 1) && html`
        <label>판정을 받은 후속 턴
          <select className="pb-dsl-select" value=${attempt?.ref ?? ''}
            onChange=${(e: ChangeEvent<HTMLSelectElement>) => onSelect(e.currentTarget.value)}>
            ${!next && html`<option value="" disabled>후속 턴 선택</option>`}
            ${[...byRef.values()].map(({ attempt, decisions }, index) => html`
              <option key=${attempt.ref} value=${attempt.ref}>
                ${index + 1} · ${formatDateTimeKo(attempt.start, true)} · ${decisions.map(d => d.tool).join(' · ')}
              </option>
            `)}
          </select>
        </label>
      `}
      ${attempt && html`<span>후속 턴 · ${callSummary(nextCalls).value}</span>`}
    </header>
    <${DeliveryTrail} proofs=${proofs} prefix=${prefix} />
    ${gate && selected !== null && !next && html`
      <p role="status">선택한 후속 턴을 현재 기록에서 확인할 수 없습니다.</p>
    `}
    <ol className="pb-run-events" aria-label="승인과 도구의 시간순 기록">
      ${records.map(({ at, kind, tool, label, href, linked }, i) => html`
        <li key=${href ?? i} data-follow-up=${linked || undefined}>
          ${at === null ? html`<span>시각 미보고</span>`
            : html`<time dateTime=${unixSecondsToDate(at).toJSON()}>${formatDateTimeKo(at, true)}</time>`}
          <span>${kind}</span>
          <code>${tool}</code>
          ${href ? html`<a href=${href}>${label} ↗</a>` : html`<strong>${label}</strong>`}
        </li>
      `)}
    </ol>
    <p>한 턴이 여러 입력을 함께 처리할 수 있습니다. 도구 결과는 턴별로 표시됩니다.</p>
    ${gate === null && html`<p role="alert">승인 기록을 읽지 못했습니다.</p>`}
    ${gate && html`
      <p>${gate.queueRead ? '' : '승인 대기열 확인 불가 · '}
        ${gate.windowMinutes === null ? '최근 결정 확인 불가' : `승인 결정은 최근 ${formatDuration(gate.windowMinutes * SECONDS_PER_MINUTE)} 범위입니다.`}
        ${gate.partial && ' 일부 기록이 빠졌거나 턴을 확인할 수 없습니다.'}
      </p>
    `}
    ${incomplete && html`<p role="note">최근에 읽은 턴만 확인해 일부 후속 턴이 빠질 수 있습니다.</p>`}
    ${selected === null && byRef.size === 0 && gate?.rows.some(row => row.kind === 'decided') && html`
      <p role="note">확인된 후속 턴이 없습니다. 판정을 받은 턴이 끝난 뒤 다시 불러오면 결과를 볼 수 있습니다.</p>
    `}
    ${turn.closed && read.context && html`
      <${RunInputDetails} key=${JSON.stringify([keeper, turn.ref])} read=${read.context}
        comparison=${comparison} origin=${{ keeper, ref: turn.ref }} next=${attempt ? { keeper, ref: attempt.ref } : undefined} />
    `}
    ${callNotes(calls, '수신 턴')}
    ${callNotes(nextCalls, '후속 턴')}
  `
}
