import { html } from '../../lib/html'
import { isChannelReply, type ForkSnapshot, type KeeperFork } from './keeper-forks-api'

const wallTime = new Intl.DateTimeFormat('ko-KR', {
  month: 'numeric', day: 'numeric', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
})

export function showAt(at: number): string {
  return wallTime.format(at * 1000)
}

export function elapsed(seconds: number | null): string {
  if (seconds === null || seconds < 0) return '—'
  if (seconds === 0) return '0초'
  if (seconds < 0.001) return '1ms 미만'
  if (seconds < 1) return `${Math.round(seconds * 1000)}ms`
  if (seconds < 60) return `${Number(seconds.toFixed(2))}초`
  if (seconds < 3600) return `${Math.floor(seconds / 60)}분 ${Math.floor(seconds % 60)}초`
  return `${Math.floor(seconds / 3600)}시간 ${Math.floor(seconds / 60 % 60)}분`
}

export const kindName = { thought: '개인 작업', panel: '방송 패널', slack: 'Slack 스레드', discord: 'Discord 채널' } satisfies Record<KeeperFork['kind'], string>
const phaseName = {
  awaiting_snapshot: '초대 확인 중', waiting: '대기', running: '실행 중', stopping: '중지 중',
  dispatching: '전송 중', ready: '부모 대기열 대기', joined: '부모 대기열 도착',
} satisfies Record<KeeperFork['phase'], string>
const resultName = {
  proposed: '제안 작성', applied: '처리 확인', failed: '실패', handed_back: 'Keeper 턴으로 넘김',
  cancelled: '취소', uncertain: '처리 여부 미확인',
} satisfies Record<NonNullable<KeeperFork['result']>, string>
// What the people in the room see. A channel fork answers there itself, or
// sends nothing and gives the message to the Keeper's own turn.
const channelWork = {
  proposed: '제안 작성', applied: '방에 답함', failed: '실패', handed_back: 'Keeper 턴으로 넘김',
  cancelled: '답하지 않고 멈춤', uncertain: '답 전달 미확인',
} satisfies Record<NonNullable<KeeperFork['result']>, string>
const stationName = {
  in_review: '검수 대기', recorded: '녹음 기록', declined: '초대 거절',
} satisfies Record<NonNullable<KeeperFork['station_state']>, string>

function channelState(row: KeeperFork): { label: string; tone: string } | null {
  const joined = row.phase === 'joined'
  switch (row.result) {
    case null: return null
    case 'applied': return joined ? { label: channelWork.applied, tone: 'ok' } : { label: '대화 기록 대기', tone: 'info' }
    case 'handed_back': return joined ? { label: channelWork.handed_back, tone: 'info' } : { label: 'Keeper 대기열로 넘기는 중', tone: 'info' }
    case 'uncertain': return { label: channelWork.uncertain, tone: 'warn' }
    case 'cancelled': return { label: channelWork.cancelled, tone: 'warn' }
    // The decoder refuses these for a channel reply.
    case 'proposed': case 'failed': return null
  }
}

export function stateOf(row: KeeperFork): { label: string; tone: string } {
  const channel = isChannelReply(row) ? channelState(row) : null
  if (channel) return channel
  if (row.held) return { label: '확인 필요', tone: 'warn' }
  if (row.result === 'failed' || row.result === 'cancelled') return { label: resultName[row.result], tone: 'warn' }
  if (row.result === 'uncertain') return { label: '결과 미확인', tone: 'warn' }
  if (row.latest_opening) return { label: `턴 #${row.latest_opening.turn}`, tone: 'ok' }
  return { label: phaseName[row.phase], tone: row.phase === 'joined' ? 'brass' : 'info' }
}

export type Stage = 'wait' | 'run' | 'handoff' | 'retry'
interface Segment { stage: Stage; start: number; end: number }

export function spans(row: KeeperFork, now: number): Segment[] | null {
  const result: Segment[] = []
  const append = (stage: Stage, start: number, end: number) => {
    result.push({ stage, start, end })
  }
  const first = row.first_claim_at
  const last = row.last_claim_at
  const settled = row.settled_at
  append('wait', row.created_at, first ?? settled ?? now)
  if (last !== null && first !== null) {
    if (row.claim_count > 1) append('retry', first, last)
    append('run', last, row.last_returned_at ?? settled ?? now)
    if (row.last_returned_at !== null) append('wait', row.last_returned_at, settled ?? now)
  }
  if (settled !== null) append('handoff', settled, row.joined_at ?? now)
  // A parent may open before the producer sees its acknowledgment.
  // The opening is an independent marker, never an invented duration.
  if (result.some(s => s.end < s.start || s.end > now)
    || (row.latest_opening && (row.latest_opening.at < (settled ?? now) || row.latest_opening.at > now))) return null
  return result
}

function titleOf(row: KeeperFork) {
  return row.ask_id ?? row.task_id ?? row.installation ?? kindName[row.kind]
}

function Track({ row, start, end }: { row: KeeperFork; start: number; end: number }) {
  const ranges = spans(row, end)
  const unit = end - start
  if (!ranges || unit <= 0) return html`<span className="kf-clock-gap">시각 비교 불가</span>`
  const left = (at: number) => `${(at - start) * 100 / unit}%`
  return html`<span className="kf-track" aria-hidden="true">
    ${ranges.map((s, i) => html`<i key=${`${s.stage}-${i}`} data-stage=${s.stage}
      style=${{ left: left(s.start), width: `${(s.end - s.start) * 100 / unit}%` }} />`)}
    ${row.joined_at !== null && html`<i className="kf-join" style=${{ left: left(row.joined_at) }} />`}
    ${row.latest_opening && html`<i className="kf-turn" style=${{ left: left(row.latest_opening.at) }} />`}
  </span>`
}

export function ForkTimeline({ report, selected, select }: {
  report: ForkSnapshot
  selected: string | null
  select: (id: string) => void
}) {
  const start = Math.min(...report.rows.map(r => r.created_at))
  const end = report.sampled_at
  return html`<div className="kf-timeline">
    <div className="kf-axis">
      <span>접수 순서</span>
      <span><time>${showAt(start)}</time><time>${showAt(end)}</time></span>
      <span>현재 단계</span>
    </div>
    <div className="kf-list" role="group" aria-label="접수 순서별 Fork">
      ${report.rows.map(row => {
        const state = stateOf(row)
        return html`<button type="button" className="kf-row" key=${row.fork_id}
          aria-pressed=${row.fork_id === selected} onClick=${() => select(row.fork_id)}>
          <span className="kf-title">
            <b>#${row.ticket}</b><span title=${titleOf(row)}>${titleOf(row)}</span>
          </span>
          <${Track} row=${row} start=${start} end=${end} />
          <span className="kp-pill" data-tone=${state.tone}>${state.label}</span>
        </button>`
      })}
    </div>
    <div className="kf-legend">
      <span data-stage="wait">대기</span><span data-stage="run">실행</span>
      ${report.rows.some(r => r.claim_count > 1) && html`<span data-stage="retry">재시도 구간</span>`}
      <span data-stage="handoff">인계</span>
      ${report.rows.some(r => !isChannelReply(r)) && html`<span data-stage="turn">턴 입력</span>`}
    </div>
  </div>`
}

export function ForkDetail({ row, report }: { row: KeeperFork; report: ForkSnapshot }) {
  const channel = isChannelReply(row)
  const handedBack = row.result === 'handed_back'
  const work = row.result === null ? phaseName[row.phase]
    : channel ? channelWork[row.result] : resultName[row.result]
  const usage = row.retained_draft_usage
  const joined = row.joined_at !== null
  const opening = row.latest_opening
  const standby = row.settled_at === null ? '결과 대기'
    : report.turn_log === 'unavailable' ? '턴 로그 읽기 불가' : '조회 범위에서 미확인'
  const occupied = row.last_claim_at === null ? null
    : (row.last_returned_at ?? row.settled_at ?? report.sampled_at) - row.last_claim_at
  const waiting = row.first_claim_at === null && row.settled_at === null
  const wait = waiting ? report.sampled_at - row.created_at : row.created_to_first_claim_s
  return html`<aside className="kf-detail" aria-label="선택한 분기" aria-live="polite">
    <header><strong>${kindName[row.kind]} #${row.ticket}</strong>
      ${row.current_trace === false && html`<span className="kp-pill" data-tone="warn">이전 생애</span>`}
      ${row.current_trace === null && html`<span className="kp-roster-sub">생애 미확인</span>`}
    </header>
    <dl>
      <dt>접수</dt><dd>${showAt(row.created_at)}</dd>
      <dt>${waiting ? '현재 대기' : '첫 실행까지'}</dt><dd>${elapsed(wait)}</dd>
      <dt>${row.claim_count > 1 ? '마지막 실행' : '실행'}</dt>
      <dd>${row.claim_count === 0 ? '시작 전'
        : `${row.claim_count}회 · ${elapsed(occupied)}`}</dd>
      ${row.last_returned_at !== null && html`<dt>재대기</dt><dd>${elapsed((row.settled_at ?? report.sampled_at) - row.last_returned_at)}</dd>`}
      <dt>결과 기록 순번</dt><dd>${row.sequence ? `#${row.sequence} · ` : ''}${work}</dd>
      ${row.station_state && html`<dt>방송국 응답</dt><dd>${stationName[row.station_state]}</dd>`}
      <dt>${!channel ? '부모 대기열' : handedBack ? 'Keeper 대기열' : '대화 기록'}</dt><dd>${joined ? showAt(row.joined_at!) : row.settled_at === null ? '결과 대기' : '도착 미확인'}</dd>
      ${!channel && html`<dt>턴 입력</dt><dd>${opening ? `#${opening.turn} · ${showAt(opening.at)}` : standby}</dd>`}
      ${row.observed_turns > 1 && html`<dt>확인한 턴</dt><dd>${row.observed_turns}회 · 최근 턴 표시</dd>`}
      ${usage && html`<dt>보관된 결과</dt><dd>입력 ${usage.input_tokens ?? '—'} · 출력 ${usage.output_tokens ?? '—'} 토큰</dd>`}
      ${row.task_id && html`<dt>분기 당시 과업</dt><dd>${row.task_id}</dd>`}
      ${row.installation && html`<dt>방송국</dt><dd>${row.installation}</dd>`}
      ${row.ask_id && html`<dt>질문</dt><dd>${row.ask_id}</dd>`}
    </dl>
    ${channel && !handedBack && html`<p>같은 대화에 결과를 기록합니다. 이 기록은 부모 턴을 새로 열지 않습니다.</p>`}
    ${channel && handedBack && html`<p>${joined
      ? '보낸 답이 없어 이 메시지를 Keeper의 다음 턴에 넘겼습니다. 같은 방의 다음 메시지는 그 턴을 기다립니다.'
      : '보낸 답이 없어 이 메시지를 Keeper의 다음 턴에 넘기는 중입니다.'}</p>`}
    ${channel && row.result === 'uncertain' && html`<p className="kf-warning">${joined
      ? '답이 방에 닿았는지 확인하지 못했습니다. 같은 답을 다시 보내지 않고, 방은 다음 메시지를 받습니다.'
      : '답이 방에 닿았는지 확인하지 못했습니다. 같은 답을 다시 보내지 않습니다. 대화 기록에 남긴 뒤 방이 다음 메시지를 받습니다.'}</p>`}
    ${row.held && html`<p className="kf-warning">전송 결과를 확인할 때까지 같은 대화의 후속 작업을 보류합니다.</p>`}
    ${!joined && row.last_handoff_error_at !== null && html`<p className="kf-warning">마지막 인계 오류 · ${showAt(row.last_handoff_error_at)}</p>`}
    ${row.station_state && html`<p>방송국 응답은 처리 당시 기록입니다. 송출 여부는 방송 기록에서 확인하세요.</p>`}
    <details><summary>분기 ID와 시각</summary>
      <code>${row.fork_id}</code>
      <dl>
        ${row.first_claim_at !== null && html`<dt>첫 실행</dt><dd>${showAt(row.first_claim_at)}</dd>`}
        ${row.settled_at !== null && html`<dt>결과 확정</dt><dd>${showAt(row.settled_at)}</dd>`}
        <dt>인계 소요</dt><dd>${elapsed(row.handoff_s)}</dd>
      </dl>
    </details>
  </aside>`
}
