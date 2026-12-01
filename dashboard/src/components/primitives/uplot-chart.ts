/**
 * Lazy-loaded Canvas uPlot primitive wired to OKLCH SSOT tokens & shared crosshair sync.
 *
 * - Dynamically imports `uplot` so chart code stays strictly in the lazy `charts` chunk.
 * - Reads OKLCH CSS variables at mount and automatically re-renders on `data-theme` or
 *   `data-contrast` changes via `MutationObserver`.
 * - Shares crosshair across Telemetry & Cost charts via `uPlot.sync('masc-telemetry')`.
 * - Responsive via `ResizeObserver` inside a `min-width: 0` `.uplot-host`.
 */

import { html } from 'htm/preact'
import type { ComponentChildren } from 'preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import type uPlot from 'uplot'
import { getUPlotSync, publishCrosshair } from '../../core/time-window'
import {
  LEGEND_TIME_LABEL,
  legendPointIndex,
  legendText,
  legendValueColumns,
  legendValueText,
  makeLegendTogglesReachable,
  pointerOnAny,
  reflectLegendToggle,
  reserveLegendValueWidths,
} from './uplot-legend'
import { LEGEND_TIME_STAMP, TIME_AXIS_STAMPS } from './uplot-time'

export interface UPlotSeriesSpec {
  readonly label: string
  /** CSS custom property token (e.g. '--brass-1', '--ok-fg', '--info-fg') or OKLCH color */
  readonly colorToken?: string
  readonly width?: number
  readonly fillAlpha?: number
  readonly unit?: string
  readonly dash?: number[]
  readonly show?: boolean
}

export interface UPlotBrushRange {
  readonly fromSec: number
  readonly toSec: number
}

export interface UPlotChartProps {
  readonly id?: string
  readonly title?: string
  readonly subtitle?: ComponentChildren
  /** uPlot columnar aligned data: [timestampsInSeconds, ...seriesValues] */
  readonly data: uPlot.AlignedData
  readonly series: readonly UPlotSeriesSpec[]
  readonly height?: number
  readonly syncCrosshair?: boolean
  readonly valueFormatter?: (seriesIdx: number, raw: number | null) => string
  readonly className?: string
  readonly emptyLabel?: string
  /** Active brushed x-axis time window in Unix seconds (opt-in chart-brushing). */
  readonly brushRange?: UPlotBrushRange | null
  /** Enables non-destructive horizontal drag selection (`chart-brushing`). */
  readonly onBrushRange?: (range: UPlotBrushRange | null) => void
  readonly brushHint?: string
}

const MIN_BRUSH_DRAG_PX = 4

function pad2(n: number): string {
  return String(n).padStart(2, '0')
}

export function formatBrushRangeLabel(range: UPlotBrushRange): string {
  const from = new Date(Math.round(range.fromSec * 1000))
  const to = new Date(Math.round(range.toSec * 1000))
  const sameDay = from.getFullYear() === to.getFullYear()
    && from.getMonth() === to.getMonth()
    && from.getDate() === to.getDate()
  const fmtDate = (d: Date) => `${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`
  const fmtTime = (d: Date) => `${pad2(d.getHours())}:${pad2(d.getMinutes())}`
  return sameDay
    ? `${fmtDate(from)} ${fmtTime(from)} – ${fmtTime(to)}`
    : `${fmtDate(from)} ${fmtTime(from)} – ${fmtDate(to)} ${fmtTime(to)}`
}

const DEFAULT_SERIES_TOKENS = [
  '--brass-1',
  '--info-fg',
  '--ok-fg',
  '--warn-fg',
  '--stalled-fg',
  '--err-fg',
] as const

export interface ChartPalette {
  readonly fg: string
  readonly grid: string
  readonly axis: string
  readonly bg: string
  readonly font: string
  readonly resolveColor: (tokenOrColor: string | undefined, fallbackIdx: number) => string
}

export function readChartPalette(root?: Element | null): ChartPalette {
  const el = root ?? (typeof document !== 'undefined' ? document.documentElement : null)
  const cs = el && typeof getComputedStyle === 'function' ? getComputedStyle(el) : null
  const getVar = (name: string, fallback: string): string => {
    const val = cs?.getPropertyValue(name)?.trim()
    return val && val.length > 0 ? val : fallback
  }

  return {
    fg: getVar('--fg-3', 'oklch(0.68 0.008 70)'),
    grid: getVar('--line-1', 'oklch(0.30 0.006 70)'),
    axis: getVar('--line-2', 'oklch(0.36 0.006 70)'),
    bg: getVar('--bg-1', 'oklch(0.175 0.005 70)'),
    font: `11px ${getVar('--font-mono', 'ui-monospace, monospace')}`,
    resolveColor(tokenOrColor: string | undefined, fallbackIdx: number): string {
      const candidate = tokenOrColor ?? DEFAULT_SERIES_TOKENS[fallbackIdx % DEFAULT_SERIES_TOKENS.length]!
      if (candidate.startsWith('--')) {
        return getVar(candidate, 'oklch(0.77 0.135 74)')
      }
      return candidate
    },
  }
}

function withAlpha(oklchColor: string, alpha: number): string {
  if (alpha <= 0) return 'transparent'
  const pct = Math.round(Math.min(1, Math.max(0, alpha)) * 100)
  return `color-mix(in oklch, ${oklchColor} ${pct}%, transparent)`
}

export function computeSeriesSignature(series: readonly UPlotSeriesSpec[]): string {
  return series
    .map((s) =>
      [
        s.label,
        s.colorToken ?? '',
        s.width ?? '',
        s.fillAlpha ?? '',
        s.unit ?? '',
        s.dash?.join(',') ?? '',
        s.show ?? true,
      ].join('|'),
    )
    .join(';')
}

export function UPlotChart(props: UPlotChartProps) {
  const mountRef = useRef<HTMLDivElement>(null)
  const plotRef = useRef<uPlot | null>(null)
  const seriesRef = useRef(props.series)
  seriesRef.current = props.series
  const formatterRef = useRef(props.valueFormatter)
  formatterRef.current = props.valueFormatter
  const onBrushRangeRef = useRef(props.onBrushRange)
  onBrushRangeRef.current = props.onBrushRange
  const dataRef = useRef(props.data)
  dataRef.current = props.data
  const [themeRevision, setThemeRevision] = useState(0)
  const [loadError, setLoadError] = useState<string | null>(null)

  const height = props.height ?? 220
  const brushingEnabled = typeof props.onBrushRange === 'function'
  const hasPoints = Array.isArray(props.data[0]) && props.data[0].length > 0
  const seriesSignature = computeSeriesSignature(props.series)

  // Re-read OKLCH CSS tokens whenever data-theme or data-contrast changes
  useEffect(() => {
    if (typeof MutationObserver === 'undefined' || typeof document === 'undefined') return
    const observer = new MutationObserver(() => {
      setThemeRevision((v) => v + 1)
    })
    observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['data-theme', 'data-contrast'],
    })
    return () => observer.disconnect()
  }, [])

  useEffect(() => {
    const mountEl = mountRef.current
    if (!mountEl || !hasPoints) return

    let disposed = false
    let resizeObserver: ResizeObserver | null = null

    const init = async () => {
      try {
        const mod = await import('uplot')
        if (disposed || !mountRef.current) return
        const UPlotCtor = mod.default
        const palette = readChartPalette()
        const width = Math.max(240, Math.floor(mountRef.current.clientWidth || 480))
        const sync = props.syncCrosshair === false
          ? undefined
          : (getUPlotSync(UPlotCtor) as uPlot.SyncPubSub)

        const specs = seriesRef.current
        const stamp = UPlotCtor.fmtDate(LEGEND_TIME_STAMP)
        const timeText = (seconds: number): string => stamp(new Date(Math.round(seconds * 1000)))
        const valueText = (specIdx: number, raw: number): string => {
          if (formatterRef.current) return formatterRef.current(specIdx, raw)
          return legendValueText(raw, specs[specIdx]?.unit)
        }
        const textAt = (plot: uPlot, seriesIdx: number, pointIdx: number | null): string =>
          legendText(plot.data, seriesIdx, pointIdx, timeText, valueText)
        // The charts that share this one's crosshair, itself among them.
        const pointerOnGroup = (plot: uPlot): boolean =>
          pointerOnAny((sync ? sync.plots : [plot]).map((each) => each.cursor))
        const legendValue = (plot: uPlot, _raw: number, seriesIdx: number, crosshairIdx: number | null): string =>
          textAt(plot, seriesIdx, legendPointIndex(crosshairIdx, pointerOnGroup(plot), plot.data[0].length))
        const reserveLegend = (plot: uPlot): void => reserveLegendValueWidths(
          plot.root,
          legendValueColumns(plot.series.length, plot.data[0].length, (seriesIdx, pointIdx) => textAt(plot, seriesIdx, pointIdx)),
        )

        const seriesDefs: uPlot.Series[] = [
          { label: LEGEND_TIME_LABEL, value: legendValue },
          ...specs.map((spec, idx) => {
            const stroke = palette.resolveColor(spec.colorToken, idx)
            return {
              label: spec.label,
              stroke,
              width: spec.width ?? 1.75,
              dash: spec.dash,
              show: spec.show ?? true,
              fill: spec.fillAlpha ? withAlpha(stroke, spec.fillAlpha) : undefined,
              value: legendValue,
            } satisfies uPlot.Series
          }),
        ]

        const opts: uPlot.Options = {
          width,
          height,
          series: seriesDefs,
          cursor: {
            drag: brushingEnabled
              ? { x: true, y: false, setScale: false }
              : { x: false, y: false },
            ...(sync ? { sync: { key: sync.key } } : {}),
          },
          scales: {
            x: { time: true },
          },
          axes: [
            {
              stroke: palette.fg,
              font: palette.font,
              values: TIME_AXIS_STAMPS,
              grid: { show: true, stroke: palette.grid, width: 1 },
              ticks: { show: true, stroke: palette.axis, width: 1 },
            },
            {
              stroke: palette.fg,
              font: palette.font,
              grid: { show: true, stroke: palette.grid, width: 1 },
              ticks: { show: false },
              size: 56,
            },
          ],
          hooks: {
            setData: [reserveLegend],
            setSeries: [reflectLegendToggle],
            ...(brushingEnabled
              ? {
                  setSelect: [
                    (u) => {
                      const cb = onBrushRangeRef.current
                      if (!cb) return
                      const { left, width: selW } = u.select
                      if (selW < MIN_BRUSH_DRAG_PX) return
                      const x0 = u.posToVal(left, 'x')
                      const x1 = u.posToVal(left + selW, 'x')
                      if (!Number.isFinite(x0) || !Number.isFinite(x1)) return
                      const fromSec = Math.min(x0, x1)
                      const toSec = Math.max(x0, x1)
                      if (toSec > fromSec) cb({ fromSec, toSec })
                    },
                  ],
                }
              : {}),
            setCursor: [
              (u) => {
                const idx = u.cursor.idx
                const ts = idx != null && u.data[0] ? u.data[0][idx] ?? null : null
                publishCrosshair(ts, props.id ?? props.title ?? null)
              },
            ],
          },
        }

        mountRef.current.innerHTML = ''
        const plot = new UPlotCtor(opts, dataRef.current, mountRef.current)
        plotRef.current = plot
        makeLegendTogglesReachable(plot)
        setLoadError(null)

        if (typeof ResizeObserver !== 'undefined') {
          resizeObserver = new ResizeObserver((entries) => {
            const entry = entries[0]
            if (!entry || !plotRef.current) return
            const nextW = Math.max(200, Math.floor(entry.contentRect.width))
            if (nextW > 0 && nextW !== plotRef.current.width) {
              plotRef.current.setSize({ width: nextW, height })
            }
          })
          resizeObserver.observe(mountRef.current)
        }
      } catch (err) {
        if (!disposed) {
          setLoadError(err instanceof Error ? err.message : String(err))
        }
      }
    }

    void init()

    return () => {
      disposed = true
      resizeObserver?.disconnect()
      plotRef.current?.destroy()
      plotRef.current = null
    }
  }, [brushingEnabled, hasPoints, height, props.id, props.syncCrosshair, props.title, seriesSignature, themeRevision])

  // Fast-path data update without tearing down canvas
  useEffect(() => {
    if (plotRef.current && hasPoints) {
      plotRef.current.setData(props.data)
    }
  }, [props.data, hasPoints])

  // Clear canvas drag-selection box when parent clears brushRange
  useEffect(() => {
    if (!props.brushRange && plotRef.current) {
      plotRef.current.setSelect({ left: 0, width: 0, top: 0, height: 0 }, false)
    }
  }, [props.brushRange])

  const clearBrush = () => {
    plotRef.current?.setSelect({ left: 0, width: 0, top: 0, height: 0 }, false)
    props.onBrushRange?.(null)
  }

  return html`
    <section class=${`uplot-host ${props.className ?? ''}`.trim()} aria-label=${props.title ?? 'Telemetry chart'}>
      ${(props.title || props.subtitle || props.brushRange || brushingEnabled) && html`
        <header class="uplot-header">
          ${props.title && html`<h3 class="uplot-title">${props.title}</h3>`}
          <div class="uplot-header-meta">
            ${props.brushRange && html`
              <span class="uplot-brush-pill" data-testid="uplot-brush-active">
                <span class="mono">범위: ${formatBrushRangeLabel(props.brushRange)}</span>
                ${brushingEnabled && html`
                  <button
                    type="button"
                    class="btn-ghost uplot-brush-clear"
                    data-testid="uplot-brush-reset"
                    onClick=${clearBrush}
                  >
                    해제
                  </button>
                `}
              </span>
            `}
            ${!props.brushRange && brushingEnabled && hasPoints && html`
              <span class="uplot-brush-hint">${props.brushHint ?? '드래그하여 시간 범위 필터'}</span>
            `}
            ${props.subtitle && html`<div>${props.subtitle}</div>`}
          </div>
        </header>
      `}
      ${loadError
        ? html`<div class="dtable-absent" role="status">차트 렌더 오류: ${loadError}</div>`
        : !hasPoints
          ? html`<div class="dtable-absent" role="status">${props.emptyLabel ?? '데이터 없음'}</div>`
          : html`<div ref=${mountRef} class="uplot-mount" />`}
    </section>
  `
}
