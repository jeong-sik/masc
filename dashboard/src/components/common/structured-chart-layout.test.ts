import { describe, expect, it } from 'vitest'
import { captionPx, fitCaption, placeXLabels, type XLabel } from './structured-chart-layout'

const LABEL_PX = 11
// A 352px chart in a 428px phone chat: 44px y-axis gutter, 14px right pad.
const WIDTH = 352
const PLOT_LEFT = 44
const PLOT_WIDTH = WIDTH - PLOT_LEFT - 14

function gapsBetween(labels: readonly XLabel[]): number[] {
  return labels.slice(1).map((label, i) => {
    const before = labels[i]!
    return (label.x - captionPx(label.caption, LABEL_PX) / 2) - (before.x + captionPx(before.caption, LABEL_PX) / 2)
  })
}

function inside(labels: readonly XLabel[]): boolean {
  return labels.every(label => label.x - captionPx(label.caption, LABEL_PX) / 2 >= 0
    && label.x + captionPx(label.caption, LABEL_PX) / 2 <= WIDTH)
}

describe('fitCaption', () => {
  it('keeps a label that fits whole', () => {
    expect(fitCaption('12-13', 100, LABEL_PX)).toBe('12-13')
  })

  it('cuts a label to the room it has, ellipsis included', () => {
    const cut = fitCaption('github_pr_view', 50, LABEL_PX)
    expect(cut).toMatch(/…$/)
    expect(captionPx(cut, LABEL_PX)).toBeLessThanOrEqual(50)
  })
})

describe('placeXLabels', () => {
  it('keeps ten bar labels apart where rounded ticks land one bar from each other', () => {
    const slot = PLOT_WIDTH / 10
    const labels = placeXLabels({
      captions: Array.from({ length: 10 }, (_, i) => `Dec ${13 + i}`),
      points: 10,
      xAt: i => PLOT_LEFT + (i + 0.5) * slot,
      width: WIDTH,
      labelPx: LABEL_PX,
      cutBeforeDropping: true,
      maxCount: 6,
    })
    expect(labels.length).toBeGreaterThanOrEqual(2)
    expect(Math.min(...gapsBetween(labels))).toBeGreaterThanOrEqual(5.5)
    expect(inside(labels)).toBe(true)
  })

  it('shows fewer bar labels when cutting them would leave two the same', () => {
    const slot = (314 - PLOT_LEFT - 14) / 10
    const labels = placeXLabels({
      captions: Array.from({ length: 10 }, (_, i) => `Dec ${13 + i}`),
      points: 10,
      xAt: i => PLOT_LEFT + (i + 0.5) * slot,
      width: 314,
      labelPx: LABEL_PX,
      cutBeforeDropping: true,
      maxCount: 6,
    })
    const captions = labels.map(label => label.caption)
    expect(new Set(captions).size).toBe(captions.length)
    expect(captions.every(caption => /^Dec \d+$/.test(caption))).toBe(true)
  })

  it('shows fewer whole line labels instead of letting two touch', () => {
    const step = PLOT_WIDTH / 5
    const labels = placeXLabels({
      captions: Array.from({ length: 6 }, (_, i) => `2026-12-${13 + i}`),
      points: 6,
      xAt: i => PLOT_LEFT + i * step,
      width: WIDTH,
      labelPx: LABEL_PX,
      cutBeforeDropping: false,
      maxCount: 4,
    })
    expect(labels.every(label => !label.caption.endsWith('…'))).toBe(true)
    expect(Math.min(...gapsBetween(labels))).toBeGreaterThanOrEqual(5.5)
    expect(inside(labels)).toBe(true)
  })
})
