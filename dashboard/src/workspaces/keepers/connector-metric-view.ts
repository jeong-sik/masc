import { useMemo, useState, type ChangeEvent } from 'react'
import { html } from '../../lib/html'
import type { MetricsResult, MetricSeries } from './connector-model'
import { ConnectorSheet } from './connector-sheet'

function summary(series: MetricSeries) {
  let min = Infinity
  let max = -Infinity
  let count = 0
  for (const [, value] of series.points) {
    if (value === null) continue
    min = Math.min(min, value)
    max = Math.max(max, value)
    count++
  }
  return [
    ['마지막 값', series.points.at(-1)?.[1] ?? '—'],
    ['최솟값', count ? min : '—'],
    ['최댓값', count ? max : '—'],
    ['측정값', `${count} / ${series.points.length}`],
  ] as const
}

export function ConnectorMetrics({ result }: { readonly result: MetricsResult }) {
  const [index, setIndex] = useState(0)
  const current = result.series[index] ?? result.series[0]!
  const stats = useMemo(() => summary(current), [current])
  const sheet = useMemo(() => ({
    kind: 'sheet', range: current.name, columns: ['시점', current.name], rows: current.points,
  }), [current])
  return html`
    ${result.series.length > 1 && html`
      <div className="connector-controls">
        <label>계열
          <select value=${String(result.series.indexOf(current))} onChange=${(e: ChangeEvent<HTMLSelectElement>) => setIndex(Number(e.currentTarget.value))}>
            ${result.series.map((s, i) => html`<option value=${String(i)} key=${i}>${i + 1} · ${s.name}</option>`)}
          </select>
        </label>
      </div>
    `}
    <dl className="connector-statistics" aria-label="받은 구간 요약">
      ${stats.map(([label, value]) => html`<div key=${label}><dt>${label}</dt><dd className="tnum">${value}</dd></div>`)}
    </dl>
    <${ConnectorSheet} key=${index} metric=${true} sheet=${sheet} />
  `
}
