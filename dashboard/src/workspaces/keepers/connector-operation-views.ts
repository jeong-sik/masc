import { useState, type ChangeEvent } from 'react'
import { CircleCheck, CircleDashed, CircleX, MinusCircle, Timer } from 'lucide-react'
import { html } from '../../lib/html'
import type { ActionStep, ConnectorItem } from './connector-model'
import './connector-operation-views.css'

export function statusTone(status?: string) {
  switch (status?.toLowerCase()) {
    case 'ok': case 'ready': case 'success': case 'resolved': case 'active': return 'ok'
    case 'alert': case 'triggered': case 'failed': case 'failure': case 'crashed': case 'error': case 'fatal':
    case 'emergency': case 'critical': case 'timed_out': return 'error'
    case 'queued': case 'pending': case 'in_progress': case 'building': case 'deploying': return 'active'
    case 'acknowledged': case 'no data': case 'unresolved': case 'warning': case 'warn': case 'action_required': return 'warn'
    case 'cancelled': case 'canceled': case 'skipped': case 'removed': return 'quiet'
  }
  return undefined
}

// A successful query can return failing services. Only a recorded level
// may classify a line, never a word in its message or the call's outcome.
export function LogOutput({ items, pageSize }: { items: readonly ConnectorItem[]; pageSize: number }) {
  const [errorsOnly, setErrorsOnly] = useState(false)
  const [limit, setLimit] = useState(pageSize)
  const errors = items.filter(item => statusTone(item.metadata.level) === 'error')
  const filtered = errorsOnly && errors.length > 0
  const visible = filtered ? errors : items
  return html`<section className="co-log" aria-label="조회한 로그">
    <header>
      <span>${filtered ? '전체 ' + items.length.toLocaleString() + '건 중 오류 ' + errors.length.toLocaleString() + '건'
        : '조회한 로그 ' + items.length.toLocaleString() + '건'}</span>
      ${errors.length > 0 && html`<button type="button" aria-pressed=${filtered}
        onClick=${() => { setErrorsOnly(!filtered); setLimit(pageSize) }}>
        <${CircleX} size=${14} aria-hidden="true" /> 오류만 · ${errors.length.toLocaleString()}건
      </button>`}
    </header>
    <ol key=${filtered ? 'errors' : 'all'} tabIndex=${0} aria-label="로그 행">
      ${visible.slice(0, limit).map(({ metadata: m, title, excerpt }, index) => html`<li key=${index} data-tone=${statusTone(m.level)}>
        <div>
          ${m.updated && html`<bdi>${m.updated}</bdi>`}
          ${m.level && html`<strong><bdi>${m.level}</bdi></strong>`}
          <bdi>${title}</bdi>
          ${[m.environment, m.host, m.region, m.version, m.source].map((part, i) =>
            part && part !== title && html`<bdi key=${i}>${part}</bdi>`)}
        </div>
        <pre dir="auto">${excerpt}</pre>
      </li>`)}
    </ol>
    ${visible.length > pageSize && html`<div className="connector-controls">
      ${visible.length > limit && html`<button type="button" onClick=${() => setLimit(n => n + pageSize)}>
        로그 더 보기 · ${visible.length - limit}건 남음
      </button>`}
      ${limit > pageSize && html`<button type="button" onClick=${() => setLimit(pageSize)}>접기</button>`}
    </div>`}
  </section>`
}

export function ActionSteps({ steps }: { readonly steps: readonly ActionStep[] }) {
  const [expanded, setExpanded] = useState(false)
  const blocked = steps.filter(step => {
    const tone = statusTone(step.status)
    return tone === 'error' || tone === 'active' || tone === 'warn'
  })
  const all = expanded || !blocked.length || blocked.length === steps.length
  return html`<div className="co-steps">
    <ol tabIndex=${0} aria-label="작업 단계">
      ${(all ? steps : blocked).map((step, i) => {
        const tone = statusTone(step.status)
        const Icon = tone === 'error' ? CircleX : tone === 'ok' ? CircleCheck
          : tone === 'quiet' ? MinusCircle : tone === 'active' ? Timer : CircleDashed
        return html`<li key=${i} data-tone=${tone}>
          <${Icon} size=${15} aria-hidden="true" />
          <small className="tnum">${step.number}</small>
          <bdi>${step.name}</bdi>
          <span>${step.status}</span>
          ${step.elapsed && html`<small className="tnum">${step.elapsed}</small>`}
        </li>`
      })}
    </ol>
    ${blocked.length > 0 && blocked.length < steps.length && html`<button type="button" className="connector-local"
      aria-expanded=${expanded} onClick=${() => setExpanded(!expanded)}>
      ${expanded ? '주요 단계만 보기' : `전체 ${steps.length}단계 보기`}
    </button>`}
  </div>`
}

type Bucket = readonly [string, number]
function sample(point: Bucket) {
  const [time, count] = point
  return time.slice(0, 19).replace('T', ' ') + ' UTC · ' + count + '건'
}

// Use returned buckets only. The lifetime total and number of affected
// users belong to the issue, never to the selected point.
export function OccurrenceChart({ period, buckets }: { readonly period: string; readonly buckets: readonly Bucket[] }) {
  const [chosen, select] = useState<string>()
  const i = buckets.findIndex(([time]) => time === chosen)
  const index = i >= 0 ? i : buckets.length - 1
  const current = buckets[index]
  if (!current) return null
  const max = buckets.reduce((peak, [, n]) => Math.max(peak, n), 1)
  const label = `${period} · 발생 수 ${buckets.map(([, n]) => n).join(', ')}`
  return html`<div className="co-chart">
    <div className="co-caption">
      <strong>발생 추이 · ${period}</strong>
      <span className="tnum">${sample(current)}</span>
    </div>
    <div className="co-histogram" dir="ltr">
      <div role="img" aria-label=${label}>
        ${buckets.map(([time, n], position) => html`<span key=${time} data-selected=${index === position}>
          <i style=${{height: n / max * 100 + '%'}}></i>
        </span>`)}
      </div>
      <input type="range" aria-label="발생 시각 선택" min="0" step="1" max=${buckets.length - 1}
        aria-valuetext=${sample(current)} value=${index}
        onChange=${(event: ChangeEvent<HTMLInputElement>) => select(buckets[event.currentTarget.valueAsNumber]?.[0])} />
    </div>
  </div>`
}
