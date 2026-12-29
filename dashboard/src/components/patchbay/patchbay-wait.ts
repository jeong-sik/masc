import { useEffect, useState } from 'react'
import type { PassageAttempt, PassageTurnHistory, WaitOverlap } from '../../patchbay/cable-passages'
import { coversDelivery, waitBreakdown } from '../../patchbay/run-replay'
import { formatDateTimeKo, formatTimeHms, unixSecondsToDate } from '../../lib/format-time'
import { html } from '../../lib/html'
import { turnOutcomeLabel } from '../../workspaces/keepers/turn-outcome'
import type { PassageEvidence, RunCall } from '../../patchbay/passage-evidence'
import type { Turn } from './patchbay-turn-events'
import { callSummary, outcomes, useTurnCalls } from './patchbay-turn-calls'
import './patchbay-wait.css'

const names: Record<WaitOverlap['activity'], string> = {
  SCHEDULED: '예약 작업', TOOL_RESULT: '도구 결과', APPROVAL: '승인 결정', CONNECTOR: '커넥터 입력',
  PATCHBAY: '패치 신호', COLLABORATION: '협업', BOARD: '게시판', TASK: '작업 상태', OTHER: '기타 입력',
  NO_STIMULUS: '입력 기록 없음', MIXED: '복수 입력',
}

export function seconds(value: number) {
  return `${value.toLocaleString('ko-KR', { maximumFractionDigits: 3 })}초`
}

export { waitBreakdown } from '../../patchbay/run-replay'

type PriorRecord = Awaited<ReturnType<NonNullable<PassageEvidence['waitRecord']>>>

function PriorTurn({ read, keeper, turn }: {
  readonly read: PassageEvidence
  readonly keeper: string
  readonly turn: PassageAttempt
}) {
  const [record, set] = useState<PriorRecord>()
  const calls = useTurnCalls(read, keeper, turn)
  const reading = record === undefined && read.waitRecord !== undefined
  useEffect(() => {
    const controller = new AbortController()
    void read.waitRecord?.(keeper, turn.ref, controller.signal).catch(() => null).then(value => {
      if (!controller.signal.aborted) set(value)
    })
    return () => controller.abort()
  }, [read, keeper, turn.ref])
  const longest = calls?.entries.reduce<RunCall | undefined>((best, item) =>
    item.durationMs !== undefined && (best?.durationMs === undefined || item.durationMs > best.durationMs)
      ? item : best, undefined)
  return html`
    <section className="pb-wait-details" aria-label="겹친 턴의 근거">
      <header><strong>${turn.ref} · ${turnOutcomeLabel(turn.outcome)}</strong>
        <span>${reading ? '요청 유형 조회 중' : record ? record.kind === 'direct' ? '직접 요청 턴' : '자율 턴' : '요청 유형 미확인'}</span>
        <span>전체 ${seconds(turn.end - turn.start)}</span>
      </header>
      <p>모델 요청 ${reading ? '시간 조회 중' : record?.requestMs == null ? '시간 미확인' : seconds(record.requestMs / 1000)}
        · 도구 ${callSummary(calls).value}</p>
      ${longest && html`<p>
        ${calls?.entries.some(item => item.durationMs === undefined) ? '측정된 호출 중 ' : ''}가장 긴 호출 · <strong>${longest.tool}</strong> · ${seconds(longest.durationMs! / 1000)}
        · ${outcomes[longest.outcome]}
      </p>`}
      ${(calls?.truncated || calls?.gap || calls?.reversed) && html`<p role="note">일부 호출이나 시각을 확인할 수 없습니다.</p>`}
      <p>구간이 겹친 턴의 전체 기록입니다. 모델 대기와 도구 호출은 서로 겹칠 수 있습니다.</p>
    </section>
  `
}

const wakeNames = { DIRECT_REQUEST: '직접 요청', CADENCE: '자율 주기', QUEUED_INPUT: '대기열 입력' }

export function WaitBreakdown({ received, turn, history, read }: {
  readonly read?: PassageEvidence
  readonly received: number
  readonly turn?: Turn
  readonly history: PassageTurnHistory
}) {
  const [expanded, expand] = useState<string | null>(null)
  const sample = !turn ? history.sample?.kind === 'waiting' ? history.sample : null
    : !turn.closed && turn.ref === history.running?.ref && history.sample?.kind === 'receiving' ? history.sample : null
  const neighbour = sample?.kind === 'waiting' ? sample.other : null
  const stop = turn?.start ?? sample?.observedAt
  if (stop === undefined) return null
  const index = turn?.closed ? history.attempts.findIndex(a => a.ref === turn.ref) : history.attempts.length
  const previous = history.attempts[index - 1]
  const start = previous?.end ?? received
  const wait = waitBreakdown(start, stop, history.overlaps ?? [], neighbour?.start)
  const endedAt = turn?.closed?.end ?? (sample?.kind === 'receiving' ? sample.observedAt : null)
  const runtime = endedAt !== null && endedAt >= stop ? endedAt - stop : null
  if (history.waitCoverage === 'CLOCK_CONFLICT' || (sample && sample.observedAt < stop)
    || (neighbour && previous && neighbour.start < previous.end)
    || (sample?.kind === 'waiting' && history.overlaps?.some(o => o.turn.end > stop))) {
    return html`<p role="note">수신 전 기록의 시각이 순서와 맞지 않아 대기 구간과 모의 결과를 표시하지 않습니다.</p>`
  }
  if (!wait || start < received || (previous && previous.end < previous.start)) {
    return html`<p role="note">기록 시각이 역전되어 대기를 계산하지 않았습니다.</p>`
  }
  const { total, occupied, other, rows, ongoing } = wait
  const label = turn ? previous ? '재시도 대기' : '전달부터 시작까지'
    : previous ? '이전 시도 종료 후' : '턴 시작 대기'
  const selected = rows.find(row => row.turn.ref === expanded)?.turn
  const duration = total + (runtime ?? 0)
  const width = (span: number) => duration > 0 ? span * 100 / duration + '%' : '0%'
  return html`
    <section className="pb-wait" aria-label="전달과 처리 시간">
      <header>
        <strong>${label} ${seconds(total)}</strong>
        <span>${previous ? '앞선 시도 종료' : '전달'} ${formatTimeHms(start)}${turn && ` → 시작 ${formatTimeHms(stop)}`}</span>
        ${sample && html`<time dateTime=${unixSecondsToDate(sample.observedAt).toISOString()}>
          ${formatDateTimeKo(sample.observedAt, true)} 조회
        </time>`}
        ${turn && html`<strong>${sample ? '진행 중 · 경과' : '턴 처리'} ${runtime === null ? turn.closed ? '시간 역전' : '진행 중' : seconds(runtime)}</strong>`}
      </header>
      <div className="pb-wait-bar" aria-hidden="true">
        ${rows.map(({ from, to, turn }) => html`
          <i key=${turn.ref} data-part="busy" style=${{ left: width(from - start), width: width(to - from) }} />
        `)}
        ${ongoing > 0 && html`<i data-part="ongoing" style=${{ left: width(total - ongoing), width: width(ongoing) }} />`}
        ${runtime !== null && html`<i data-part="run" style=${{ left: width(total), width: width(runtime) }} />`}
      </div>
      <div className="pb-wait-key">
        <span data-part="busy">다른 턴과 겹침 ${seconds(occupied)}</span>
        <span>겹침 미확인 ${seconds(other)}</span>
        ${turn && html`<span data-part="run">선택한 턴</span>`}
      </div>
      ${sample?.kind === 'waiting' && html`
        <div className="pb-wait-details" role="group" aria-label="조회 시점의 Keeper">
          ${neighbour ? html`
            <header>
              <strong title=${neighbour.ref}>다른 턴 ${neighbour.ref.slice(neighbour.ref.lastIndexOf('#'))} · ${wakeNames[neighbour.source]}</strong>
              <span>${formatTimeHms(neighbour.start)} 시작 · 대기와 ${seconds(ongoing)} 겹침</span>
              <strong>도구 결과 대기 ${neighbour.pendingTools}건</strong>
            </header>
            <p>이 도구 수는 다른 턴의 조회 시점 기록입니다. 대기 원인은 확인되지 않았습니다.</p>
          ` : html`<p>조회 시점에 같은 Keeper에서 진행 중인 턴을 확인하지 못했습니다.</p>`}
          ${previous && html`<p>직전 시도 · ${turnOutcomeLabel(previous.outcome)}. 처리 시도에서 승인과 결과를 볼 수 있습니다.</p>`}
        </div>
      `}
      ${rows.length > 0 && html`
        <details open>
          <summary>${neighbour ? '이미 끝난 겹친 턴' : '겹친 턴'} ${rows.length}건 · ${names[rows[0]!.activity]}${rows.length > 1 ? ' 등' : ''}</summary>
          <table aria-label="대기 중 겹친 턴">
            <thead><tr><th>입력과 결과</th><th>대기와 겹친 구간</th><th>시간</th></tr></thead>
            <tbody>
              ${rows.map(({ from, to, turn, activity }) => html`
                <tr key=${turn.ref}>
                  <th scope="row">
                    ${read ? html`<button className="pb-btn" type="button" aria-expanded=${turn.ref === expanded}
                      title=${turn.ref} onClick=${() => expand(turn.ref === expanded ? null : turn.ref)}>
                      ${names[activity]} ${turn.ref.slice(turn.ref.lastIndexOf('#'))}
                    </button>` : names[activity]}
                    <span>${turnOutcomeLabel(turn.outcome)}</span>
                  </th>
                  <td>${formatTimeHms(from)} → ${formatTimeHms(to)}</td><td>${seconds(to - from)}</td>
                </tr>
              `)}
            </tbody>
          </table>
          ${read && selected && html`<${PriorTurn} key=${JSON.stringify([history.keeper, selected.ref])}
            read=${read} keeper=${history.keeper} turn=${selected} />`}
          <p>같은 Keeper에서 시간이 겹친 기록입니다. 중복 구간은 한 번만 세며 지연 원인은 확정할 수 없습니다.</p>
        </details>
      `}
      ${!coversDelivery(history, received) && html`<p role="note">조회 범위 밖의 이전 시도와 겹친 턴은 빠질 수 있습니다.</p>`}
    </section>
  `
}
