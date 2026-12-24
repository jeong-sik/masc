/**
 * Structured SVG chart renderer (`line`, `bar`, `area`, `pie`) and
 * ```` ```chart ```` JSON fence decoder.
 *
 * Used by `RichCodePreviewCard` (`src/components/common/rich-code-preview.ts`)
 * for Markdown ```` ```chart ```` fences across Chat, Board, Wiki, and Artifacts.
 */

import { html } from '../../lib/html'
import { type KeyboardEvent, useMemo, useState } from 'react'
import type { ChatChartBlock, ChatChartSeries } from '../../types/core'
import './rich-code-preview.css'
import {
  BASE_HEIGHT, BASE_LABEL_PX, BASE_WIDTH, MIN_PLOT_PX, placeXLabels, useDrawnBox,
} from './structured-chart-layout'

export type StructuredChartType = 'line' | 'bar' | 'area' | 'pie'

// A null measurement leaves its x position empty. The chat fence format
// remains numeric. Service results can additionally represent gaps.
type PlotSeries = Omit<ChatChartSeries, 'values'> & { readonly values: (number | null)[] }
type PlotBlock = Omit<ChatChartBlock, 'series'> & { readonly series: PlotSeries[] }

function runs(values: PlotSeries['values']) {
  const segments: { v: number; vi: number }[][] = []
  values.forEach((v, vi) => {
    if (v === null) return
    if (vi === 0 || values[vi - 1] == null) segments.push([])
    segments[segments.length - 1]!.push({ v, vi })
  })
  return segments
}

const CHART_PALETTE: readonly string[] = [
  'var(--chart-series-1, var(--brass-1))',
  'var(--chart-series-2, var(--ok))',
  'var(--chart-series-3, var(--info))',
  'var(--chart-series-4, var(--stalled))',
  'var(--chart-series-5, var(--err))',
  'var(--chart-series-6, var(--fg-2))',
  'var(--chart-series-7, var(--k-7))',
  'var(--chart-series-8, var(--fg-1))',
]

function normalizeChartType(raw: unknown): StructuredChartType {
  if (typeof raw !== 'string') return 'line'
  const lower = raw.trim().toLowerCase()
  if (lower === 'bar' || lower === 'column') return 'bar'
  if (lower === 'area') return 'area'
  if (lower === 'pie' || lower === 'donut') return 'pie'
  return 'line'
}

/**
 * Parse a ```` ```chart ```` fenced JSON block into a `ChatChartBlock`.
 * Returns `null` on invalid JSON or when required `series` data is missing so
 * callers cleanly fall back to a regular code block.
 */
export function parseChartFenceJson(source: string): ChatChartBlock | null {
  const trimmed = source.trim()
  if (!trimmed.startsWith('{')) return null
  let parsed: unknown
  try {
    parsed = JSON.parse(trimmed)
  } catch {
    return null
  }
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return null
  const rec = parsed as Record<string, unknown>

  if (!Array.isArray(rec.series) || rec.series.length === 0) return null
  const series: Array<{ label: string; color?: string; values: number[] }> = []
  for (const item of rec.series) {
    if (!item || typeof item !== 'object' || Array.isArray(item)) continue
    const s = item as Record<string, unknown>
    const label = typeof s.label === 'string' && s.label.trim() ? s.label.trim() : `Series ${series.length + 1}`
    if (!Array.isArray(s.values)) continue
    const values = s.values.filter((v): v is number => typeof v === 'number' && Number.isFinite(v))
    if (values.length === 0) continue
    const color = typeof s.color === 'string' && s.color.trim() ? s.color.trim() : undefined
    series.push({ label, color, values })
  }
  if (series.length === 0) return null

  const title = typeof rec.title === 'string' && rec.title.trim() ? rec.title.trim() : 'Chart'
  const chartType = normalizeChartType(rec.chartType ?? rec.chart_type ?? rec.type ?? rec.kind)
  const labels = Array.isArray(rec.labels)
    ? rec.labels.map((l) => String(l))
    : undefined
  const xLabel = typeof rec.xLabel === 'string'
    ? rec.xLabel
    : typeof rec.x_label === 'string'
      ? rec.x_label
      : undefined
  const yLabel = typeof rec.yLabel === 'string'
    ? rec.yLabel
    : typeof rec.y_label === 'string'
      ? rec.y_label
      : undefined
  const yMaxRaw = rec.yMax ?? rec.y_max
  const yMax = typeof yMaxRaw === 'number' && Number.isFinite(yMaxRaw) ? yMaxRaw : undefined

  return {
    t: 'chart',
    chartType,
    title,
    series,
    labels,
    xLabel,
    yLabel,
    yMax,
  }
}

function formatTickValue(value: number): string {
  if (!Number.isFinite(value)) return '0'
  if (value !== 0 && (Math.abs(value) < 0.1 || Math.abs(value) >= 1e6)) {
    const rounded = value.toPrecision(3)
    const n = Number(rounded)
    // Rounding MAX_VALUE to three digits gives a valid label beyond
    // Number's range. Keep the printable digits instead of Infinity.
    return Number.isFinite(n) ? String(n) : rounded
  }
  if (Math.abs(value) >= 1000) return `${(value / 1000).toFixed(1)}k`
  if (Number.isInteger(value)) return String(value)
  if (Math.abs(value) >= 10) return value.toFixed(1)
  return value.toFixed(2).replace(/\.?0+$/, '')
}

function scrollToEdge(event: KeyboardEvent<HTMLDivElement>) {
  if (event.key !== 'Home' && event.key !== 'End') return
  event.preventDefault()
  const viewport = event.currentTarget
  viewport.scrollLeft = event.key === 'Home' ? 0 : viewport.scrollWidth - viewport.clientWidth
}

function seriesColor(series: { color?: string }, index: number): string {
  return series.color?.trim() || CHART_PALETTE[index % CHART_PALETTE.length]!
}

interface HoverReadout {
  readonly label: string
  readonly entries: ReadonlyArray<{ readonly name: string; readonly value: number; readonly color: string }>
}

function PieChartSvg({
  block,
  onHover,
}: {
  readonly block: PlotBlock
  readonly onHover: (info: HoverReadout | null) => void
}) {
  // Support either multi-series single-value pie OR single-series multi-slice pie with labels[].
  const slices = useMemo(() => {
    const out: Array<{ label: string; value: number; color: string }> = []
    if (block.series.length === 1 && (block.series[0]?.values.length ?? 0) > 1) {
      const only = block.series[0]!
      only.values.forEach((v, idx) => {
        if (v !== null && v > 0) {
          out.push({
            label: block.labels?.[idx] ?? `#${idx + 1}`,
            value: v,
            color: CHART_PALETTE[idx % CHART_PALETTE.length]!,
          })
        }
      })
    } else {
      block.series.forEach((s, idx) => {
        const sum = s.values.reduce<number>((acc, v) => acc + Math.max(0, v ?? 0), 0)
        if (sum > 0) {
          out.push({
            label: s.label,
            value: sum,
            color: seriesColor(s, idx),
          })
        }
      })
    }
    return out
  }, [block])

  const total = slices.reduce((acc, s) => acc + s.value, 0)
  if (total <= 0) {
    return html`<div className="chat-block-chart-empty">표시할 양수 데이터가 없습니다.</div>`
  }

  const cx = 110
  const cy = 90
  const r = 72
  let cursorAngle = -Math.PI / 2

  return html`
    <div className="chat-block-chart-pie-wrap">
      <svg
        viewBox="0 0 220 180"
        className="chat-block-chart-svg is-pie"
        role="img"
        aria-label=${block.title}
        onMouseLeave=${() => onHover(null)}
      >
        ${slices.map((slice, idx) => {
          const frac = slice.value / total
          const sweep = frac * Math.PI * 2
          const startAngle = cursorAngle
          const endAngle = cursorAngle + sweep
          cursorAngle = endAngle

          const pct = Math.round(frac * 1000) / 10
          const onEnter = () => onHover({
            label: `${slice.label} (${pct}%)`,
            entries: [{ name: slice.label, value: slice.value, color: slice.color }],
          })

          if (frac >= 0.9999) {
            return html`
              <circle
                key=${idx}
                cx=${cx}
                cy=${cy}
                r=${r}
                fill=${slice.color}
                onMouseEnter=${onEnter}
              >
                <title>${slice.label}: ${formatTickValue(slice.value)} (${pct}%)</title>
              </circle>
            `
          }

          const x1 = cx + r * Math.cos(startAngle)
          const y1 = cy + r * Math.sin(startAngle)
          const x2 = cx + r * Math.cos(endAngle)
          const y2 = cy + r * Math.sin(endAngle)
          const largeArc = sweep > Math.PI ? 1 : 0
          const d = `M ${cx} ${cy} L ${x1.toFixed(2)} ${y1.toFixed(2)} A ${r} ${r} 0 ${largeArc} 1 ${x2.toFixed(2)} ${y2.toFixed(2)} Z`

          return html`
            <path
              key=${idx}
              d=${d}
              fill=${slice.color}
              stroke="var(--bg-1, var(--color-bg-surface))"
              strokeWidth="1.5"
              onMouseEnter=${onEnter}
            >
              <title>${slice.label}: ${formatTickValue(slice.value)} (${pct}%)</title>
            </path>
          `
        })}
      </svg>
      <div className="chat-block-chart-pie-legend">
        ${slices.map((slice, idx) => {
          const pct = Math.round((slice.value / total) * 1000) / 10
          return html`
            <span key=${idx} className="chat-block-chart-legend-item">
              <span className="chat-block-chart-dot" style=${{ background: slice.color }} />
              <span>${slice.label}</span>
              <span className="mono">${formatTickValue(slice.value)} (${pct}%)</span>
            </span>
          `
        })}
      </div>
    </div>
  `
}

export function StructuredChartView({ block, tickLabels }: {
  readonly block: PlotBlock
  readonly tickLabels?: readonly string[]
}) {
  const [hover, setHover] = useState<HoverReadout | null>(null)
  const [svg, setSvg] = useState<SVGSVGElement | null>(null)
  const box = useDrawnBox(svg)
  const chartType = normalizeChartType(block.chartType)

  if (chartType === 'pie') {
    return html`
      <div className="chat-block-chart" data-chart-type="pie" data-testid="structured-chart">
        <div className="chat-block-chart-head">
          <div className="chat-block-chart-title">${block.title}</div>
          <span className="chat-block-chart-type mono">PIE</span>
        </div>
        ${hover && html`
          <div className="chat-block-chart-readout mono" data-testid="chart-hover-readout">
            ${hover.label}: ${hover.entries.map((e) => formatTickValue(e.value)).join(', ')}
          </div>
        `}
        <${PieChartSvg} block=${block} onHover=${setHover} />
      </div>
    `
  }

  // Zero belongs to the scale even for an all-negative series with
  // an explicit maximum. Do not spread a large data array onto the stack.
  let minVal = 0
  let maxVal = Math.max(0, block.yMax ?? 0)
  let maxPoints = 1
  for (const line of block.series) {
    maxPoints = Math.max(maxPoints, line.values.length)
    for (const value of line.values) {
      if (value === null) continue
      minVal = Math.min(minVal, value)
      maxVal = Math.max(maxVal, value)
    }
  }
  if (maxVal === minVal) maxVal = minVal + 1
  const magnitude = Math.max(Math.abs(minVal), maxVal)
  const normalizedMin = minVal / magnitude
  const normalizedRange = maxVal / magnitude - normalizedMin
  const k = box.labelPx / BASE_LABEL_PX
  const padR = 14
  const padT = 14
  const padB = (block.labels && block.labels.length > 0 ? 35.5 : 22) * k
  // A narrow chart keeps a plot area; the 440:190 shape alone would leave it none.
  const h = Math.min(Math.max(Math.round(box.width * BASE_HEIGHT / BASE_WIDTH), Math.round(padT + padB + MIN_PLOT_PX)), box.maxHeight)
  const yTicks = [...new Set([minVal, minVal * 0.5 + maxVal * 0.5, maxVal])]
  const padL = Math.max(44, ...yTicks.map(tick => formatTickValue(tick).length * 6 * k + 8))
  const groupFill = 0.72
  const seriesCount = block.series.length
  // Keep the same minimum slot on dense charts by widening the drawing,
  // never a rectangle within it. The title, legend and table stay in view.
  const minBarWidth = 2
  const minSlotPx = minBarWidth / groupFill
  const minPlotWidth = chartType === 'bar' ? maxPoints * seriesCount * minSlotPx / groupFill : 0
  const w = Math.max(box.width, Math.ceil(padL + minPlotWidth + padR))
  const scrollable = w > box.width
  const innerW = Math.max(1, w - padL - padR)
  const innerH = Math.max(1, h - padT - padB)

  const yAt = (v: number): number => padT + innerH - ((v / magnitude - normalizedMin) / normalizedRange) * innerH
  const baselineY = yAt(Math.max(minVal, Math.min(0, maxVal)))
  const xAtIndex = (i: number): number => {
    if (chartType === 'bar') {
      return padL + ((i + 0.5) / maxPoints) * innerW
    }
    if (maxPoints <= 1) return padL + innerW / 2
    return padL + (i / (maxPoints - 1)) * innerW
  }

  // Distribute ticks across the full range. Forcing a final label after
  // a fixed stride can leave two adjacent labels at the right boundary.
  const captions = tickLabels ?? block.labels ?? []
  const xLabels = placeXLabels({
    captions: Array.from({ length: maxPoints }, (_, index) => tickLabels?.[index] ?? block.labels?.[index]),
    points: maxPoints,
    xAt: xAtIndex,
    width: w,
    labelPx: box.labelPx,
    cutBeforeDropping: chartType === 'bar',
    maxCount: captions.some(label => label.length > 6) ? 4 : 6,
  })

  const handlePointHover = (idx: number) => {
    const label = block.labels?.[idx] ?? `#${idx + 1}`
    const entries = block.series.flatMap((s, si) => {
      const value = s.values[idx]
      return value == null ? [] : [{ name: s.label, value, color: seriesColor(s, si) }]
    })
    setHover({ label, entries })
  }

  // Fit the entire group inside its category. A pixel minimum on each
  // rectangle would push later series into the next category on narrow plots.
  const groupWidth = innerW / maxPoints
  const slot = groupWidth * groupFill / Math.max(seriesCount, 1)
  const barWidth = slot - Math.min(1.5, slot * (1 - groupFill))

  return html`
    <div className="chat-block-chart" data-chart-type=${chartType} data-testid="structured-chart">
      <div className="chat-block-chart-head">
        <div className="chat-block-chart-title">${block.title}</div>
        <div className="chat-block-chart-legend">
          ${block.series.map((s, si) => html`
            <span key=${si} className="chat-block-chart-legend-item">
              <span className="chat-block-chart-dot" style=${{ background: seriesColor(s, si) }} />
              ${s.label}
            </span>
          `)}
          <span className="chat-block-chart-type mono">${chartType.toUpperCase()}</span>
        </div>
      </div>

      ${hover && html`
        <div className="chat-block-chart-readout mono" data-testid="chart-hover-readout">
          <strong>${hover.label}</strong>
          ${hover.entries.map((e, i) => html`
            <span key=${i} className="chat-block-chart-readout-item">
              <span className="chat-block-chart-dot" style=${{ background: e.color }} />
              ${e.name}: ${String(e.value)}
            </span>
          `)}
        </div>
      `}

      <div
        className="chat-block-chart-plot"
        role=${scrollable ? 'region' : undefined}
        aria-label=${scrollable ? block.title : undefined}
        tabIndex=${scrollable ? 0 : undefined}
        onKeyDown=${scrollable ? scrollToEdge : undefined}
      >
      <svg
        ref=${setSvg}
        style=${scrollable ? { minWidth: w } : undefined}
        viewBox=${`0 0 ${w} ${h}`}
        className="chat-block-chart-svg"
        role="img"
        aria-label=${block.title}
        onMouseLeave=${() => setHover(null)}
      >
        ${yTicks.map((tick, ti) => {
          const y = yAt(tick)
          return html`
            <g key=${ti}>
              <line
                x1=${padL}
                y1=${y}
                x2=${w - padR}
                y2=${y}
                stroke="var(--line-1, var(--color-border-subtle))"
                strokeDasharray=${ti === 0 ? undefined : '2 3'}
                strokeWidth="1"
              />
              <text
                x=${padL - 6}
                y=${y + 3}
                textAnchor="end"
                fill="var(--fg-3, var(--color-fg-muted))"
              >
                ${formatTickValue(tick)}
              </text>
            </g>
          `
        })}

        ${minVal < 0 && maxVal > 0 && html`
          <line
            x1=${padL}
            y1=${baselineY}
            x2=${w - padR}
            y2=${baselineY}
            stroke="var(--line-2, var(--color-border-default))"
            strokeWidth="1"
          />
        `}

        ${chartType === 'bar'
          ? block.series.map((s, si) => {
              const color = seriesColor(s, si)
              return html`
                <g key=${si}>
                  ${s.values.map((v, vi) => {
                    if (v === null) return null
                    const center = xAtIndex(vi) + (si - (seriesCount - 1) / 2) * slot
                    const y = yAt(v)
                    return html`
                      <rect
                        key=${vi}
                        x=${center - barWidth / 2}
                        y=${Math.min(y, baselineY)}
                        width=${barWidth}
                        height=${Math.abs(y - baselineY)}
                        rx="2"
                        fill=${color}
                        onMouseEnter=${() => handlePointHover(vi)}
                      >
                        <title>${s.label} (${block.labels?.[vi] ?? `#${vi + 1}`}): ${String(v)}</title>
                      </rect>
                    `
                  })}
                </g>
              `
            })
          : block.series.flatMap((s, si) => runs(s.values).map(segment => {
              const color = seriesColor(s, si)
              const coords = segment.map(({ v, vi }) => ({ x: xAtIndex(vi), y: yAt(v), v, vi }))
              const linePts = coords.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(' ')
              const areaPath = chartType === 'area' && coords.length > 0
                ? `M ${coords[0]!.x.toFixed(1)} ${baselineY.toFixed(1)} `
                  + coords.map((p) => `L ${p.x.toFixed(1)} ${p.y.toFixed(1)}`).join(' ')
                  + ` L ${coords[coords.length - 1]!.x.toFixed(1)} ${baselineY.toFixed(1)} Z`
                : null

              return html`
                <g key=${`${si}-${segment[0]!.vi}`}>
                  ${areaPath && html`
                    <path d=${areaPath} fill=${color} fillOpacity="0.18" />
                  `}
                  <polyline
                    fill="none"
                    stroke=${color}
                    strokeWidth="2"
                    strokeLinecap="round"
                    strokeLinejoin="round"
                    points=${linePts}
                  />
                  ${coords.map((p) => html`
                    <circle
                      key=${p.vi}
                      cx=${p.x.toFixed(1)}
                      cy=${p.y.toFixed(1)}
                      r="3.2"
                      fill=${color}
                      onMouseEnter=${() => handlePointHover(p.vi)}
                    >
                      <title>${s.label} (${block.labels?.[p.vi] ?? `#${p.vi + 1}`}): ${String(p.v)}</title>
                    </circle>
                  `)}
                </g>
              `
            }))}

        ${xLabels.map(label => html`
          <text
            key=${label.index}
            x=${label.x.toFixed(1)}
            y=${h - 13.5 * k}
            textAnchor="middle"
            fill="var(--fg-3, var(--color-fg-muted))"
          >
            ${label.caption}
          </text>
        `)}

        ${block.xLabel && html`
          <text
            className="chat-block-chart-axis-title"
            x=${w / 2}
            y=${h - 2 * k}
            textAnchor="middle"
            fill="var(--fg-3, var(--color-fg-muted))"
          >
            ${block.xLabel}
          </text>
        `}
        ${block.yLabel && html`
          <text
            className="chat-block-chart-axis-title"
            x=${10 * k}
            y=${padT + innerH / 2}
            textAnchor="middle"
            fill="var(--fg-3, var(--color-fg-muted))"
            transform=${`rotate(-90 ${10 * k} ${padT + innerH / 2})`}
          >
            ${block.yLabel}
          </text>
        `}
      </svg>
      </div>
    </div>
  `
}
