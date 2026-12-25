/**
 * Lazy-loaded Canvas uPlot primitive wired to OKLCH SSOT tokens & shared crosshair sync.
 *
 * - Dynamically imports `uplot` so chart code stays strictly in the lazy `charts` chunk.
 * - Reads OKLCH CSS variables at mount and automatically re-renders on `data-theme` or
 *   `data-contrast` changes via `MutationObserver`.
 * - Shares crosshair across Telemetry & Cost charts via `uPlot.sync('masc-telemetry')`.
 * - Responsive via `ResizeObserver` inside a `min-width: 0` `.uplot-host`.
 */

import { html } from '../../lib/html'
import { type ReactNode, useEffect, useRef, useState } from 'react'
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
import { prefersReducedMotion } from '../common/pan-zoom'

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
  readonly heading?: 'h2' | 'h3'
  readonly subtitle?: ReactNode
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

function chartDataBounds(data: uPlot.AlignedData): { readonly min: number; readonly max: number } | null {
  const xs = data[0]
  if (!xs || xs.length < 2) return null
  const min = xs[0]!
  const max = xs[xs.length - 1]!
  return Number.isFinite(min) && Number.isFinite(max) && max > min ? { min, max } : null
}

export interface ChartWheelScaleInput {
  readonly min: number
  readonly max: number
  readonly dataMin: number
  readonly dataMax: number
  readonly deltaX: number
  readonly deltaY: number
  readonly deltaMode: number
  readonly ctrlOrMeta: boolean
  readonly shiftKey: boolean
  readonly cursorRatio: number
  readonly plotWidth: number
}

export interface ChartWheelScaleResult {
  readonly kind: 'zoom' | 'pan' | 'ignore'
  readonly min: number
  readonly max: number
  readonly zoomed: boolean
}

function normalizeWheelPx(raw: number, deltaMode: number): number {
  if (!Number.isFinite(raw)) return 0
  if (deltaMode === 1) return raw * 16
  if (deltaMode === 2) return raw * 240
  return raw
}

/**
 * Pure smooth wheel / trackpad gesture transform for time-series `UPlotChart`.
 * - Pinch / Ctrl+Wheel (`ctrlOrMeta`): continuous cursor-anchored exponential x-zoom.
 * - Horizontal trackpad swipe (`|dx| > |dy| * 1.1` or `shiftKey`): smooth x-pan when zoomed.
 * - Normal vertical wheel: returns `kind: 'ignore'` so page scrolling stays native.
 */
export function computeChartWheelScale(input: ChartWheelScaleInput): ChartWheelScaleResult {
  const { min, max, dataMin, dataMax, deltaMode, ctrlOrMeta, shiftKey, plotWidth } = input
  const fullSpan = dataMax - dataMin
  const curSpan = max - min
  if (!Number.isFinite(fullSpan) || fullSpan <= 0 || !Number.isFinite(curSpan) || curSpan <= 0) {
    return { kind: 'ignore', min, max, zoomed: false }
  }

  const dx = normalizeWheelPx(input.deltaX, deltaMode)
  const dy = normalizeWheelPx(input.deltaY, deltaMode)
  const minSpan = Math.min(fullSpan, Math.max(1e-3, fullSpan * 0.02))

  if (ctrlOrMeta) {
    if (Math.abs(dy) < 0.01) return { kind: 'ignore', min, max, zoomed: curSpan < fullSpan - 1e-6 }
    const factor = Math.min(1.4, Math.max(0.7, Math.exp(dy * 0.0055)))
    const nextSpan = Math.min(fullSpan, Math.max(minSpan, curSpan * factor))
    const ratio = Math.min(1, Math.max(0, Number.isFinite(input.cursorRatio) ? input.cursorRatio : 0.5))
    const anchor = min + curSpan * ratio
    let nextMin = anchor - nextSpan * ratio
    let nextMax = nextMin + nextSpan
    if (nextMin < dataMin) {
      nextMin = dataMin
      nextMax = Math.min(dataMax, nextMin + nextSpan)
    }
    if (nextMax > dataMax) {
      nextMax = dataMax
      nextMin = Math.max(dataMin, nextMax - nextSpan)
    }
    const zoomed = nextMax - nextMin < fullSpan - 1e-6
    return { kind: 'zoom', min: zoomed ? nextMin : dataMin, max: zoomed ? nextMax : dataMax, zoomed }
  }

  const horizontalDominant = Math.abs(dx) > Math.abs(dy) * 1.1
  if (!shiftKey && !horizontalDominant) {
    return { kind: 'ignore', min, max, zoomed: curSpan < fullSpan - 1e-6 }
  }

  const isZoomed = curSpan < fullSpan - 1e-6
  if (!isZoomed) {
    return { kind: 'ignore', min: dataMin, max: dataMax, zoomed: false }
  }

  const panPx = shiftKey && Math.abs(dx) < Math.abs(dy) ? dy : dx
  const widthPx = Math.max(120, plotWidth)
  const shiftSec = (panPx / widthPx) * curSpan
  let nextMin = min + shiftSec
  let nextMax = max + shiftSec
  if (nextMin < dataMin) {
    nextMin = dataMin
    nextMax = Math.min(dataMax, dataMin + curSpan)
  }
  if (nextMax > dataMax) {
    nextMax = dataMax
    nextMin = Math.max(dataMin, dataMax - curSpan)
  }
  return { kind: 'pan', min: nextMin, max: nextMax, zoomed: true }
}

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

/** The values no line reaches, because the ones on both sides are unknown. They are drawn as points. */
export function lonePoints(values: ArrayLike<number | null | undefined>): number[] {
  const lone: number[] = []
  for (let i = 0; i < values.length; i += 1) {
    if (values[i] != null && values[i - 1] == null && values[i + 1] == null) lone.push(i)
  }
  return lone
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
  const [isZoomed, setIsZoomed] = useState(false)
  const wheelRafRef = useRef<number | null>(null)
  const targetScaleRef = useRef<{ min: number; max: number } | null>(null)
  const isZoomedRef = useRef(false)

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
      attributeFilter: ['data-theme', 'data-contrast', 'data-theme-preset', 'data-accent'],
    })
    return () => observer.disconnect()
  }, [])

  useEffect(() => {
    const mountEl = mountRef.current
    if (!mountEl || !hasPoints) return

    let disposed = false
    let resizeObserver: ResizeObserver | null = null
    let detachWheel: (() => void) | null = null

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
              points: { filter: (plot, seriesIdx, show) => show ? null : lonePoints(plot.data[seriesIdx]!) },
            } satisfies uPlot.Series
          }),
        ]

        const cancelWheelRaf = () => {
          if (wheelRafRef.current !== null && typeof cancelAnimationFrame === 'function') {
            cancelAnimationFrame(wheelRafRef.current)
            wheelRafRef.current = null
          }
        }

        const syncZoomStateFromPlot = (u: uPlot) => {
          const bounds = chartDataBounds(u.data)
          const curMin = u.scales.x?.min
          const curMax = u.scales.x?.max
          const zoomed = bounds !== null
            && curMin !== undefined
            && curMax !== undefined
            && (curMax - curMin) < (bounds.max - bounds.min) * 0.995
          if (!zoomed) {
            cancelWheelRaf()
            targetScaleRef.current = null
          }
          if (isZoomedRef.current !== zoomed) {
            isZoomedRef.current = zoomed
            setIsZoomed(zoomed)
          }
        }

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
            setScale: [
              (u, scaleKey) => {
                if (scaleKey === 'x') syncZoomStateFromPlot(u)
              },
            ],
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

        const overEl = plot.over
        if (overEl) {
          const applyScaleImmediate = (range: { min: number; max: number }) => {
            plot.setScale('x', range)
            // Keep pixel-positioned brush overlay aligned (clear stale box after x-scale change)
            if (plot.select.width > 0) {
              plot.setSelect({ left: 0, width: 0, top: 0, height: 0 }, false)
            }
          }

          const applyScaleSmooth = (nextMin: number, nextMax: number, zoomed: boolean, smoothLerp: boolean) => {
            targetScaleRef.current = { min: nextMin, max: nextMax }
            if (isZoomedRef.current !== zoomed) {
              isZoomedRef.current = zoomed
              setIsZoomed(zoomed)
            }

            if (prefersReducedMotion() || typeof requestAnimationFrame !== 'function') {
              cancelWheelRaf()
              targetScaleRef.current = null
              applyScaleImmediate({ min: nextMin, max: nextMax })
              return
            }

            if (!smoothLerp) {
              if (wheelRafRef.current !== null) return
              wheelRafRef.current = requestAnimationFrame(() => {
                wheelRafRef.current = null
                const target = targetScaleRef.current
                targetScaleRef.current = null
                if (target && plotRef.current === plot) {
                  applyScaleImmediate(target)
                }
              })
              return
            }

            if (wheelRafRef.current !== null) return
            const step = () => {
              wheelRafRef.current = null
              const target = targetScaleRef.current
              if (!target || plotRef.current !== plot) return
              const curMin = plot.scales.x?.min
              const curMax = plot.scales.x?.max
              if (curMin === undefined || curMax === undefined) {
                targetScaleRef.current = null
                applyScaleImmediate(target)
                return
              }
              const span = Math.max(1e-6, target.max - target.min)
              const errMin = target.min - curMin
              const errMax = target.max - curMax
              if (Math.abs(errMin) <= span * 0.002 && Math.abs(errMax) <= span * 0.002) {
                targetScaleRef.current = null
                applyScaleImmediate(target)
                return
              }
              const alpha = 0.34
              applyScaleImmediate({
                min: curMin + errMin * alpha,
                max: curMax + errMax * alpha,
              })
              wheelRafRef.current = requestAnimationFrame(step)
            }
            wheelRafRef.current = requestAnimationFrame(step)
          }

          const onWheel = (e: WheelEvent) => {
            const bounds = chartDataBounds(plot.data)
            if (!bounds) return
            const activeTarget = wheelRafRef.current !== null ? targetScaleRef.current : null
            const curMin = activeTarget?.min ?? plot.scales.x?.min ?? bounds.min
            const curMax = activeTarget?.max ?? plot.scales.x?.max ?? bounds.max
            const rect = overEl.getBoundingClientRect()
            const plotWidth = rect.width > 0 ? rect.width : plot.bbox.width / (window.devicePixelRatio || 1)
            const cursorRatio = rect.width > 0 ? (e.clientX - rect.left) / rect.width : 0.5
            const next = computeChartWheelScale({
              min: curMin,
              max: curMax,
              dataMin: bounds.min,
              dataMax: bounds.max,
              deltaX: e.deltaX,
              deltaY: e.deltaY,
              deltaMode: e.deltaMode,
              ctrlOrMeta: e.ctrlKey || e.metaKey,
              shiftKey: e.shiftKey,
              cursorRatio,
              plotWidth,
            })
            if (next.kind === 'ignore') return
            e.preventDefault()
            applyScaleSmooth(next.min, next.max, next.zoomed, next.kind === 'pan')
          }

          const onDblClick = () => {
            const bounds = chartDataBounds(plot.data)
            if (!bounds || !isZoomedRef.current) return
            cancelWheelRaf()
            targetScaleRef.current = null
            isZoomedRef.current = false
            setIsZoomed(false)
            applyScaleImmediate(bounds)
          }

          overEl.addEventListener('wheel', onWheel, { passive: false })
          overEl.addEventListener('dblclick', onDblClick)
          detachWheel = () => {
            cancelWheelRaf()
            overEl.removeEventListener('wheel', onWheel)
            overEl.removeEventListener('dblclick', onDblClick)
          }
        }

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
      detachWheel?.()
      targetScaleRef.current = null
      if (isZoomedRef.current) {
        isZoomedRef.current = false
        setIsZoomed(false)
      }
      resizeObserver?.disconnect()
      plotRef.current?.destroy()
      plotRef.current = null
    }
  }, [brushingEnabled, hasPoints, height, props.id, props.syncCrosshair, props.title, seriesSignature, themeRevision])

  // Fast-path data update without tearing down canvas
  useEffect(() => {
    const plot = plotRef.current
    if (!plot || !hasPoints) return
    if (wheelRafRef.current !== null && typeof cancelAnimationFrame === 'function') {
      cancelAnimationFrame(wheelRafRef.current)
      wheelRafRef.current = null
    }
    const currentScale =
      plot.scales.x?.min !== undefined && plot.scales.x?.max !== undefined
        ? { min: plot.scales.x.min, max: plot.scales.x.max }
        : null
    const previous = isZoomedRef.current ? (targetScaleRef.current ?? currentScale) : null
    const bounds = chartDataBounds(props.data)
    if (previous && bounds) {
      const min = Math.max(previous.min, bounds.min)
      const max = Math.min(previous.max, bounds.max)
      if (min < max && (max - min) < (bounds.max - bounds.min) * 0.995) {
        targetScaleRef.current = null
        plot.batch(() => {
          plot.setData(props.data)
          plot.setScale('x', { min, max })
        })
        return
      }
    }
    targetScaleRef.current = null
    if (isZoomedRef.current) {
      isZoomedRef.current = false
      setIsZoomed(false)
    }
    plot.setData(props.data)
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

  const resetZoom = () => {
    if (wheelRafRef.current !== null && typeof cancelAnimationFrame === 'function') {
      cancelAnimationFrame(wheelRafRef.current)
      wheelRafRef.current = null
    }
    targetScaleRef.current = null
    isZoomedRef.current = false
    setIsZoomed(false)
    const plot = plotRef.current
    if (!plot) return
    const bounds = chartDataBounds(plot.data)
    if (!bounds) return
    plot.setScale('x', bounds)
    if (plot.select.width > 0) {
      plot.setSelect({ left: 0, width: 0, top: 0, height: 0 }, false)
    }
  }

  const Heading = props.heading ?? 'h3'
  return html`
    <section className=${`uplot-host ${props.className ?? ''}`.trim()} aria-label=${props.title ?? 'Telemetry chart'}>
      ${(props.title || props.subtitle || props.brushRange || brushingEnabled || isZoomed) && html`
        <header className="uplot-header">
          ${props.title && html`<${Heading} className="uplot-title">${props.title}<//>`}
          <div className="uplot-header-meta">
            ${isZoomed && html`
              <span className="uplot-zoom-state" data-testid="uplot-zoom-active">
                <span>확대됨</span>
                <button
                  type="button"
                  className="btn-ghost uplot-brush-clear"
                  data-testid="uplot-zoom-reset"
                  onClick=${resetZoom}
                >
                  초기화
                </button>
              </span>
            `}
            ${props.brushRange && html`
              <span className="uplot-brush-state" data-testid="uplot-brush-active">
                <span className="mono">범위: ${formatBrushRangeLabel(props.brushRange)}</span>
                ${brushingEnabled && html`
                  <button
                    type="button"
                    className="btn-ghost uplot-brush-clear"
                    data-testid="uplot-brush-reset"
                    onClick=${clearBrush}
                  >
                    해제
                  </button>
                `}
              </span>
            `}
            ${!props.brushRange && brushingEnabled && hasPoints && html`
              <span className="uplot-brush-hint">${props.brushHint ?? '드래그하여 시간 범위 필터'}</span>
            `}
            ${props.subtitle && html`<div>${props.subtitle}</div>`}
          </div>
        </header>
      `}
      ${loadError
        ? html`<div className="dtable-absent" role="status">차트 렌더 오류: ${loadError}</div>`
        : !hasPoints
          ? html`<div className="dtable-absent" role="status">${props.emptyLabel ?? '데이터 없음'}</div>`
          : html`<div ref=${mountRef} className="uplot-mount" />`}
    </section>
  `
}
