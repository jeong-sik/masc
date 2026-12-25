// @vitest-environment jsdom

import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type uPlot from 'uplot'
import { resetTimeWindowForTests } from '../../core/time-window'
import {
  computeChartWheelScale,
  formatBrushRangeLabel,
  lonePoints,
  UPlotChart,
  type UPlotBrushRange,
  type UPlotSeriesSpec,
} from './uplot-chart'
import { LEGEND_NO_VALUE, LEGEND_TIME_LABEL } from './uplot-legend'
import { LEGEND_TIME_STAMP } from './uplot-time'

const HOUR = 3600
const T0 = 1_800_000_000

// The first chart covers ten hours. The second starts six hours in, and its
// second series has no value at the latest point.
const wholeData: uPlot.AlignedData = [[T0, T0 + 5 * HOUR, T0 + 10 * HOUR], [10, 20, 30]]
const lateData: uPlot.AlignedData = [[T0 + 6 * HOUR, T0 + 10 * HOUR], [1, 2], [7, null]]
const wholeSeries: readonly UPlotSeriesSpec[] = [{ label: '사용률', unit: '%' }]
const lateSeries: readonly UPlotSeriesSpec[] = [{ label: '요청' }, { label: '오류' }]

/** Every text uPlot asked a canvas to draw since the test began: the ticks of both axes. */
let drawnTexts: string[] = []

/** A 2D context that draws nothing: uPlot needs the width of a text back, and the test the texts. */
function blankContext(): CanvasRenderingContext2D {
  const held: Record<string | symbol, unknown> = {
    measureText: (text: string) => ({ width: text.length * 7 }),
    fillText: (text: string) => { drawnTexts.push(text) },
  }
  return new Proxy(held, {
    get: (target, key) => target[key] ?? (() => undefined),
    set: (target, key, value) => {
      target[key] = value
      return true
    },
  }) as unknown as CanvasRenderingContext2D
}

class BlankPath2D {
  moveTo() {}
  lineTo() {}
  rect() {}
  arc() {}
  closePath() {}
  addPath() {}
}

describe('lonePoints', () => {
  it('finds the values with nothing known on either side, at the ends too', () => {
    expect(lonePoints([5, null, 6, 7, null, 0, null, 8])).toEqual([0, 5, 7])
    expect(lonePoints([1, 2, 3])).toEqual([])
    expect(lonePoints([null, null])).toEqual([])
  })
})

describe('components/primitives uplot chart legend', () => {
  let container: HTMLDivElement
  let timeText: (seconds: number) => string

  /** The legend of chart `index`: each row's label and value, and each value's reserved width. */
  const legend = (index: number) => {
    const rows = [...container.querySelectorAll('.u-legend')[index]!.querySelectorAll('.u-series')]
    return {
      labels: rows.map((row) => row.querySelector('.u-label')?.textContent),
      values: rows.map((row) => row.querySelector('.u-value')?.textContent),
      widths: rows.map((row) => row.querySelector<HTMLElement>('.u-value')?.style.minWidth),
    }
  }

  /** Row `seriesIdx` of the legend of chart `index`: the time is row 0. */
  const legendRow = (index: number, seriesIdx: number) =>
    container.querySelectorAll('.u-legend')[index]!.querySelectorAll<HTMLElement>('.u-series')[seriesIdx]!

  /** Which rows of the legend of chart `index` are marked as hidden. */
  const hidden = (index: number) =>
    [...container.querySelectorAll('.u-legend')[index]!.querySelectorAll('.u-series')].map((row) => row.classList.contains('u-off'))

  /** Moves the pointer to `fraction` of the way across the plotting area of chart `index`. */
  const movePointer = (index: number, fraction: number) => {
    const over = container.querySelectorAll<HTMLElement>('.u-over')[index]!
    const clientX = Number.parseFloat(over.style.width) * fraction
    over.dispatchEvent(new MouseEvent('mousemove', { clientX, clientY: 20, bubbles: true }))
  }

  const renderCharts = (first: uPlot.AlignedData) => {
    render(
      html`
        <${UPlotChart} id="whole" title="whole" data=${first} series=${wholeSeries} />
        <${UPlotChart} id="late" title="late" data=${lateData} series=${lateSeries} />
      `,
      { container },
    )
  }

  beforeEach(async () => {
    // uPlot watches the pixel ratio through a media query, which jsdom lacks.
    vi.stubGlobal('matchMedia', () => ({ matches: false, addEventListener() {}, removeEventListener() {} }))
    vi.stubGlobal('Path2D', BlankPath2D)
    vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => blankContext())
    resetTimeWindowForTests()
    drawnTexts = []
    container = document.createElement('div')
    document.body.appendChild(container)
    const stamp = (await import('uplot')).default.fmtDate(LEGEND_TIME_STAMP)
    timeText = (seconds) => stamp(new Date(seconds * 1000))
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('reads the latest point with the pointer on no chart, one time for all of a chart\'s series', async () => {
    renderCharts(wholeData)
    await vi.waitFor(() => expect(container.querySelectorAll('.u-legend')).toHaveLength(2))

    expect(legend(0)).toEqual({
      labels: [LEGEND_TIME_LABEL, '사용률'],
      values: [timeText(T0 + 10 * HOUR), '30 %'],
      widths: ['16ch', '4ch'],
    })
    // 오류 has no value at the latest time, and does not borrow the earlier one.
    expect(legend(1).values).toEqual([timeText(T0 + 10 * HOUR), '2', LEGEND_NO_VALUE])
    expect(legend(1).widths).toEqual(['16ch', '4ch', '4ch'])
  })

  it('draws the ticks of the time axis on the 24-hour clock, the date year first', async () => {
    renderCharts(wholeData)
    await vi.waitFor(() => expect(drawnTexts.some((text) => /^\d\d:\d\d$/.test(text))).toBe(true))

    // The first tick carries the date on its second line, as the legend writes it.
    expect(drawnTexts.some((text) => /^\d{4}-\d\d-\d\d$/.test(text))).toBe(true)
    expect(drawnTexts.filter((text) => /[ap]m$|\//.test(text))).toEqual([])
  })

  it('reads each chart\'s crosshair point, and none on a chart the pointed time comes before', async () => {
    renderCharts(wholeData)
    await vi.waitFor(() => expect(container.querySelectorAll('.u-over')).toHaveLength(2))
    await vi.waitFor(() => expect(Number.parseFloat(container.querySelector<HTMLElement>('.u-over')!.style.width)).toBeGreaterThan(0))

    // 12 minutes in: the second chart has no point for five more hours.
    movePointer(0, 0.02)
    expect(legend(0).values).toEqual([timeText(T0), '10 %'])
    expect(legend(1).values).toEqual([LEGEND_NO_VALUE, LEGEND_NO_VALUE, LEGEND_NO_VALUE])

    // Six and a half hours in: both charts have a point near.
    movePointer(0, 0.65)
    expect(legend(0).values).toEqual([timeText(T0 + 5 * HOUR), '20 %'])
    expect(legend(1).values).toEqual([timeText(T0 + 6 * HOUR), '1', '7'])

    container.querySelector('.u-over')!.dispatchEvent(new MouseEvent('mouseleave', { bubbles: true }))
    expect(legend(0).values).toEqual([timeText(T0 + 10 * HOUR), '30 %'])
    expect(legend(1).values).toEqual([timeText(T0 + 10 * HOUR), '2', LEGEND_NO_VALUE])
  })

  it('reads the new latest point, and reserves its width, when the data changes', async () => {
    renderCharts(wholeData)
    await vi.waitFor(() => expect(container.querySelectorAll('.u-legend')).toHaveLength(2))

    renderCharts([[T0, T0 + 5 * HOUR, T0 + 10 * HOUR, T0 + 11 * HOUR], [10, 20, 30, 123.456]])

    await vi.waitFor(() => expect(legend(0).values).toEqual([timeText(T0 + 11 * HOUR), '123.46 %']))
    expect(legend(0).widths[1]).toBe('8ch')
  })

  it('keeps an active zoom through data refresh until the viewed time range is gone', async () => {
    renderCharts(wholeData)
    await vi.waitFor(() => expect(container.querySelectorAll('.u-over')).toHaveLength(2))
    container.querySelector('.u-over')!.dispatchEvent(new WheelEvent('wheel', {
      ctrlKey: true,
      deltaY: -100,
      cancelable: true,
    }))
    const activeZoom = () => container.querySelector('[data-testid="uplot-zoom-active"]')
    await vi.waitFor(() => expect(activeZoom()).not.toBeNull())

    renderCharts([[T0, T0 + 5 * HOUR, T0 + 10 * HOUR, T0 + 11 * HOUR], [10, 20, 30, 40]])
    await vi.waitFor(() => expect(legend(0).values[1]).toBe('40 %'))
    expect(activeZoom()).not.toBeNull()

    renderCharts([[T0 + 20 * HOUR, T0 + 21 * HOUR], [50, 60]])
    await vi.waitFor(() => expect(activeZoom()).toBeNull())
    expect(legend(0).values[1]).toBe('60 %')
  })

  it('hides a series on a click of its legend cell and shows it again, on that chart only', async () => {
    renderCharts(wholeData)
    await vi.waitFor(() => expect(container.querySelectorAll('.u-legend')).toHaveLength(2))
    const click = (target: Element) => target.dispatchEvent(new MouseEvent('click', { bubbles: true }))

    click(legendRow(1, 1).querySelector('th')!)
    expect(hidden(1)).toEqual([false, true, false])
    // The marker sits in the same cell, so a click on it lands there too.
    click(legendRow(1, 2).querySelector('.u-marker')!)
    expect(hidden(1)).toEqual([false, true, true])

    // The other chart follows this one's crosshair, not its hidden series.
    expect(hidden(0)).toEqual([false, false])
    // A hidden series keeps its row, its label and the width of its value.
    expect(legend(1).labels).toEqual([LEGEND_TIME_LABEL, '요청', '오류'])
    expect(legend(1).widths).toEqual(['16ch', '4ch', '4ch'])

    click(legendRow(1, 1).querySelector('th')!)
    click(legendRow(1, 2).querySelector('th')!)
    expect(hidden(1)).toEqual([false, false, false])
  })

  it('lets the keyboard hide and show a series from its name, which says whether the series shows', async () => {
    renderCharts(wholeData)
    await vi.waitFor(() => expect(container.querySelectorAll('.u-legend')).toHaveLength(2))
    const name = legendRow(1, 1).querySelector<HTMLElement>('.u-label')!
    const press = (key: string) => {
      const event = new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true })
      name.dispatchEvent(event)
      return event.defaultPrevented
    }

    expect([name.tabIndex, name.getAttribute('role'), name.getAttribute('aria-pressed')]).toEqual([0, 'button', 'true'])
    // The time is no series: it has nothing to hide and takes no focus.
    expect(legendRow(1, 0).querySelector('.u-label')!.hasAttribute('role')).toBe(false)

    expect(press('Enter')).toBe(true)
    expect(hidden(1)).toEqual([false, true, false])
    expect(name.getAttribute('aria-pressed')).toBe('false')

    expect(press(' ')).toBe(true)
    expect(hidden(1)).toEqual([false, false, false])
    expect(name.getAttribute('aria-pressed')).toBe('true')

    // Another key is left to the browser, and a click moves the same state.
    expect(press('a')).toBe(false)
    expect(hidden(1)).toEqual([false, false, false])
    legendRow(1, 1).querySelector('th')!.dispatchEvent(new MouseEvent('click', { bubbles: true }))
    expect(name.getAttribute('aria-pressed')).toBe('false')
  })

  it('supports opt-in horizontal chart-brushing and reset without altering default charts', async () => {
    const onBrushRange = vi.fn<(range: UPlotBrushRange | null) => void>()
    const renderBrushable = (brushRange: UPlotBrushRange | null) => {
      render(
        html`
          <${UPlotChart}
            id="brush-chart"
            title="Merge Flow"
            data=${wholeData}
            series=${wholeSeries}
            brushRange=${brushRange}
            onBrushRange=${onBrushRange}
          />
        `,
        { container },
      )
    }

    renderBrushable(null)
    await vi.waitFor(() => expect(container.querySelector('.u-over')).not.toBeNull())
    expect(container.textContent).toContain('드래그하여 시간 범위 필터')

    const over = container.querySelector<HTMLElement>('.u-over')!
    const width = Math.max(200, Number.parseFloat(over.style.width) || 400)
    vi.spyOn(over, 'getBoundingClientRect').mockReturnValue({
      left: 0,
      top: 0,
      right: width,
      bottom: 200,
      width,
      height: 200,
      x: 0,
      y: 0,
      toJSON: () => ({}),
    })

    over.dispatchEvent(new MouseEvent('mouseenter', { clientX: width * 0.2, clientY: 40, bubbles: true }))
    over.dispatchEvent(new MouseEvent('mousedown', { button: 0, clientX: width * 0.2, clientY: 40, bubbles: true }))
    over.dispatchEvent(new MouseEvent('mousemove', { clientX: width * 0.7, clientY: 40, movementX: Math.round(width * 0.5), bubbles: true }))
    document.dispatchEvent(new MouseEvent('mouseup', { clientX: width * 0.7, clientY: 40, bubbles: true }))

    await vi.waitFor(() => expect(onBrushRange).toHaveBeenCalledTimes(1))
    const selected = onBrushRange.mock.calls[0]![0]!
    expect(selected.fromSec).toBeGreaterThanOrEqual(T0)
    expect(selected.toSec).toBeLessThanOrEqual(T0 + 10 * HOUR)
    expect(selected.toSec).toBeGreaterThan(selected.fromSec)

    renderBrushable(selected)
    await vi.waitFor(() => expect(container.querySelector('[data-testid="uplot-brush-active"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="uplot-brush-active"]')?.textContent).toContain(
      formatBrushRangeLabel(selected),
    )

    container.querySelector<HTMLButtonElement>('[data-testid="uplot-brush-reset"]')!.click()
    expect(onBrushRange).toHaveBeenLastCalledWith(null)
  })

  it('supports smooth cursor-anchored pinch-zoom and horizontal trackpad swipe panning without hijacking vertical scroll', () => {
    const dataMin = T0
    const dataMax = T0 + 10 * HOUR

    // Normal vertical page scroll passes through untouched
    expect(computeChartWheelScale({
      min: dataMin,
      max: dataMax,
      dataMin,
      dataMax,
      deltaX: 2,
      deltaY: 80,
      deltaMode: 0,
      ctrlOrMeta: false,
      shiftKey: false,
      cursorRatio: 0.5,
      plotWidth: 600,
    }).kind).toBe('ignore')

    // Pinch-in (ctrlOrMeta + negative deltaY) zooms around cursorRatio (0.25)
    const zoomedIn = computeChartWheelScale({
      min: dataMin,
      max: dataMax,
      dataMin,
      dataMax,
      deltaX: 0,
      deltaY: -60,
      deltaMode: 0,
      ctrlOrMeta: true,
      shiftKey: false,
      cursorRatio: 0.25,
      plotWidth: 600,
    })
    expect(zoomedIn.kind).toBe('zoom')
    expect(zoomedIn.zoomed).toBe(true)
    expect(zoomedIn.max - zoomedIn.min).toBeLessThan(dataMax - dataMin)
    const anchorBefore = dataMin + (dataMax - dataMin) * 0.25
    const anchorAfter = zoomedIn.min + (zoomedIn.max - zoomedIn.min) * 0.25
    expect(anchorAfter).toBeCloseTo(anchorBefore, 1)

    // Horizontal trackpad swipe pans smoothly within [dataMin, dataMax] while zoomed
    const panned = computeChartWheelScale({
      min: zoomedIn.min,
      max: zoomedIn.max,
      dataMin,
      dataMax,
      deltaX: 60,
      deltaY: 4,
      deltaMode: 0,
      ctrlOrMeta: false,
      shiftKey: false,
      cursorRatio: 0.5,
      plotWidth: 600,
    })
    expect(panned.kind).toBe('pan')
    expect(panned.min).toBeGreaterThan(zoomedIn.min)
    expect(panned.max).toBeLessThanOrEqual(dataMax)
    expect(panned.max - panned.min).toBeCloseTo(zoomedIn.max - zoomedIn.min, 3)

    // Clamps cleanly at right edge without shrinking span
    const clampedRight = computeChartWheelScale({
      min: zoomedIn.min,
      max: zoomedIn.max,
      dataMin,
      dataMax,
      deltaX: 5000,
      deltaY: 0,
      deltaMode: 0,
      ctrlOrMeta: false,
      shiftKey: false,
      cursorRatio: 0.5,
      plotWidth: 600,
    })
    expect(clampedRight.max).toBe(dataMax)
    expect(clampedRight.max - clampedRight.min).toBeCloseTo(zoomedIn.max - zoomedIn.min, 3)

    // Sub-second full spans (e.g. burst turn records) remain zoomable without clamping to 1s
    const subSecZoom = computeChartWheelScale({
      min: 100,
      max: 100.5,
      dataMin: 100,
      dataMax: 100.5,
      deltaX: 0,
      deltaY: -60,
      deltaMode: 0,
      ctrlOrMeta: true,
      shiftKey: false,
      cursorRatio: 0.5,
      plotWidth: 600,
    })
    expect(subSecZoom.kind).toBe('zoom')
    expect(subSecZoom.zoomed).toBe(true)
    expect(subSecZoom.max - subSecZoom.min).toBeLessThan(0.5)
    expect(subSecZoom.max - subSecZoom.min).toBeGreaterThanOrEqual(0.01)
  })
})
