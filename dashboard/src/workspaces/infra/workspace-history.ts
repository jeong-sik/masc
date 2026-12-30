import { useId, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import { formatUnixTs } from './types'
import type { WorkspaceHistory } from './workspace-pool'

type Period = 24 | 168
type Counts = Omit<WorkspaceHistory['hours'][number], 'at'>
const hour = 3600
const empty = (): Counts => ({ boots: 0, requests: 0, probes: 0, wait_ms: 0, busy_ms: 0, idle_ms: 0 })
const sum = (a: Counts, b: Counts): Counts => ({
  boots: a.boots + b.boots, requests: a.requests + b.requests, probes: a.probes + b.probes,
  wait_ms: a.wait_ms + b.wait_ms, busy_ms: a.busy_ms + b.busy_ms, idle_ms: a.idle_ms + b.idle_ms,
})

// The worker sends only nonempty UTC hours. Keep the current partial hour
// and preserve pre-installation gaps, including in the 24-hour group view.
export function bucketHistory(history: WorkspaceHistory, period: Period) {
  const end = (Math.floor(history.as_of / hour) + 1) * hour
  const start = end - period * hour
  const width = period === 24 ? hour : 24 * hour
  const rows = history.hours.filter(row => row.at >= start && row.at < end)
  const groups = Array.from({ length: period * hour / width }, (_, index) => {
    const at = start + width * index
    const recorded = history.since < at + width
    const from = Math.max(history.since, at)
    const until = Math.min(at + width, history.as_of)
    const values = rows.filter(r => r.at >= at && r.at < at + width).reduce<Counts>(sum, empty())
    return { at, from, until, recorded, values }
  })
  return {
    groups, totals: rows.reduce<Counts>(sum, empty()), from: Math.max(start, history.since),
    incomplete: history.since > start, interrupted: history.interrupted !== null && history.interrupted >= start,
  }
}

function duration(ms: number) {
  if (ms < 1000) return ms ? '1초 미만' : '0초'
  const seconds = Math.floor(ms / 1000)
  if (seconds < 60) return `${seconds}초`
  if (seconds < 3600) return `${Math.floor(seconds / 60)}분 ${seconds % 60}초`
  return `${Math.floor(seconds / 3600)}시간 ${Math.floor(seconds / 60) % 60}분`
}

function wait(row: Counts) {
  if (!row.requests) return '—'
  const ms = row.wait_ms / row.requests
  return ms >= 1000 ? `${(ms / 1000).toFixed(2)}초` : `${Math.round(ms)} ms`
}

function caption(g: ReturnType<typeof bucketHistory>['groups'][number]) {
  if (!g.recorded) return `${formatUnixTs(g.at).slice(0, -3)} · 기록 시작 전`
  const v = g.values
  return `${formatUnixTs(g.from).slice(0, -3)} – ${formatUnixTs(g.until).slice(0, -3)} · 기동 ${v.boots}회 · 실행 연결 ${v.requests}건 · 점검 ${v.probes}건 · 평균 대기 ${wait(v)} · 사용 ${duration(v.busy_ms)} · 유휴 ${duration(v.idle_ms)}`
}

export function WorkspaceUsageHistory({ history }: { history: WorkspaceHistory | null }) {
  const [period, setPeriod] = useState<Period>(24)
  const [selected, select] = useState<number | null>(null)
  const id = useId()
  if (!history) return html`<p className="fc-compact">워커 사용 기록을 읽지 못했습니다. 이번 집계의 가용 자원은 위에 표시합니다.</p>`
  const { groups, totals, from, incomplete, interrupted } = bucketHistory(history, period)
  const peak = Math.max(1, ...groups.map(g => g.values.busy_ms + g.values.idle_ms))
  const found = groups.findIndex(g => g.at === selected)
  const index = found < 0 ? groups.length - 1 : found
  const totalMs = totals.busy_ms + totals.idle_ms
  return html`<section className="fc-ops fc-usage" aria-label="관리 워커 사용 기록">
    <div className="fc-line">
      <strong>관리 워커 사용 기록</strong>
      <div role="group" className="fc-period" aria-label="기록 기간">
        ${([24, 168] as const).map(p => html`<button type="button" key=${p} aria-pressed=${p === period}
          onClick=${() => { setPeriod(p); select(null) }}>${p === 24 ? '24시간' : '7일'}</button>`)}
      </div>
    </div>
    <div className="fc-totals">
      <div><span>VM 기동</span><b>${totals.boots}회</b></div>
      <div><span>실행 연결</span><b>${totals.requests}건</b></div>
      <div><span>평균 연결 대기</span><b>${wait(totals)}</b></div>
      <div><span><i data-series="busy"></i>사용</span><b>${duration(totals.busy_ms)}</b></div>
      <div><span><i data-series="idle"></i>유휴</span><b>${duration(totals.idle_ms)}</b></div>
      <div><span>유휴 비율</span><b>${totalMs ? `${Math.round(100 * totals.idle_ms / totalMs)}%` : '—'}</b></div>
    </div>
    <div className="fc-chart">
      <div className="fc-bars" aria-hidden="true">
        ${groups.map((g, i) => html`<div key=${g.at} data-recorded=${g.recorded} data-active=${index === i}>
          <i data-series="idle" style=${{ height: `${100 * g.values.idle_ms / peak}%` }}></i>
          <i data-series="busy" style=${{ height: `${100 * g.values.busy_ms / peak}%` }}></i>
        </div>`)}
      </div>
      <input type="range" min="0" max=${groups.length - 1} value=${index} step="1"
        aria-label="사용 기록 구간 선택" aria-describedby=${id} aria-valuetext=${caption(groups[index]!)}
        onChange=${(e: ChangeEvent<HTMLInputElement>) => {
          const i = e.currentTarget.valueAsNumber
          select(i === groups.length - 1 ? null : groups[i]!.at)
        }} />
    </div>
    <div className="fc-line" id=${id}>
      <span>${formatUnixTs(groups[0]!.at).slice(0, -3)}</span>
      <span>${period === 24 ? '1시간' : '24시간'} 단위 · 누적 VM 시간</span>
      <span>${formatUnixTs(history.as_of).slice(0, -3)}</span>
    </div>
    <div className="fc-readout">${caption(groups[index]!)}</div>
    ${incomplete && html`<p>기록 시작 ${formatUnixTs(from)} · 빗금은 기록 시작 전입니다.</p>`}
    ${interrupted && html`<p className="fc-unknown">기록 중단이나 시각 변경으로 일부 사용량이 빠질 수 있습니다. 최근 확인 ${formatUnixTs(history.interrupted)}</p>`}
    <details>
      <summary>집계 기준 · 점검 연결 ${totals.probes}건</summary>
      <p>현재 진행 중인 시간을 포함한 최근 ${period}개 시간대입니다. 워커에 저장한 수치를 현지 시각으로 표시합니다. 여러 VM의 사용·유휴 시간을 합하고 같은 VM의 동시 사용은 한 번만 셉니다.</p>
      <p>기동과 사용 시간에는 점검도 포함됩니다. 운영자 터미널을 연결한 시간은 사용 시간에만 포함됩니다.</p>
      <p>실행 연결은 워커가 넘겨준 실행 채널 수입니다. 평균 대기는 워커가 요청을 받은 시점부터 VM에 연결할 때까지 걸린 시간으로 기동이 필요하면 그 시간을 포함합니다. 점검과 터미널 연결, 연결 실패는 평균에서 제외합니다.</p>
    </details>
  </section>`
}
