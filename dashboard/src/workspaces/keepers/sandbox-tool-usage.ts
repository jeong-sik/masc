import { html } from '../../lib/html'
import { formatMs, formatPercent } from '../../lib/format-metrics'
import { failureClasses, failureLabels } from '../../lib/tool-failure'
import { toolFailurePercent } from '../../lib/tool-series'
import type { SandboxToolObservation } from './types'
import './sandbox-tool-usage.css'

type Absence = Extract<SandboxToolObservation, { state: 'unobserved' }>['reason']
const reasons: Record<Absence, string> = {
  not_requested: '이번 조회에는 호출 집계가 포함되지 않았습니다.',
  read_failed: '도구 호출 기록을 읽지 못했습니다.',
  caller_omitted: '집계된 호출자 목록에 이 Keeper가 포함되지 않았습니다.',
}

const count = new Intl.NumberFormat('ko-KR')
const title = '이 Keeper의 도구 호출 · 관측 시점까지 24시간'

export function SandboxToolUsage({ observation }: { readonly observation: SandboxToolObservation }) {
  if (observation.state === 'unobserved') return html`
    <section className="kp-tool-usage" aria-label=${title}>
      <strong>${title}</strong>
      <span role="status">${reasons[observation.reason]}</span>
    </section>`

  const { stats: s, coverage } = observation
  const settled = s.call_count - s.deferred_count
  const rate = toolFailurePercent(s)
  const outcomes = [
    { name: '완료', tone: 'ok', calls: settled - s.failure_count },
    { name: '실패', tone: 'err', calls: s.failure_count },
    { name: '보류', tone: 'warn', calls: s.deferred_count },
  ]
  const failures: { name: string, calls: number }[] = failureClasses.map(key => ({ name: failureLabels[key], calls: s.failure_classes[key] }))
  failures.push({ name: '분류 없음', calls: s.failure_unclassified_count })
  const latency = [
    { name: 'p50', value: s.p50_ms },
    { name: 'p95', value: s.p95_ms },
    { name: '최대', value: s.max_ms },
  ]
  return html`
    <section className="kp-tool-usage" aria-label=${title}>
      <div className="kp-card-head">
        <strong>${title}</strong>
        <span className="mono tnum">${count.format(s.call_count)}건</span>
      </div>
      ${coverage === 'attributed_only' && html`
        <span role="status">호출자를 모르는 기록이 있어 이 Keeper로 확인된 건만 집계했습니다.</span>
      `}
      ${s.call_count > 0 && html`
        <div className="kp-outcome-bar" aria-hidden="true">
          ${outcomes.filter(o => o.calls > 0).map(o => html`
            <i key=${o.tone} data-outcome=${o.tone} style=${ { flexGrow: o.calls } } />
          `)}
        </div>
        <div className="kp-pill-row tnum">
          ${outcomes.map(o => html`
            <span key=${o.tone} data-outcome=${o.tone}>${o.name} ${count.format(o.calls)}건</span>
          `)}
        </div>
        ${rate !== null && html`
          <span>결과가 확정된 ${count.format(settled)}건 중 실패율 ${formatPercent(rate)}</span>
        `}
        ${s.failure_count > 0 && html`
          <div className="kp-pill-row tnum">
            ${failures.filter(f => f.calls > 0).map(f => html`
              <span className="kp-pill" key=${f.name} data-tone="warn">${f.name} ${count.format(f.calls)}건</span>
            `)}
          </div>
        `}
        <div className="kp-pill-row tnum">
          <span>지연 시간</span>
          ${latency.map(row => row.value !== null && html`
            <span key=${row.name}>${row.name} <b className="mono">${formatMs(row.value)}</b></span>
          `)}
        </div>
      `}
    </section>
  `
}
