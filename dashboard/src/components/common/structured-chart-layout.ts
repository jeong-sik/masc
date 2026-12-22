import { useLayoutEffect, useState } from 'react'

// A line, bar or area chart draws in CSS px: its coordinate width is the width
// it takes on screen, so a label set in --fs-11 shows at that size in a phone
// column and in a wide desktop pane alike. A fixed 440-unit drawing stretched
// to the column set the same label at 7px on a 390px phone and 14px on a
// desktop. The height keeps the 440:190 shape, within the box's max-height.
export const BASE_WIDTH = 440
export const BASE_HEIGHT = 190
// The label size the spacing below was set for; the spacing grows with the label.
export const BASE_LABEL_PX = 9.5
// The least plot height a narrow chart keeps.
export const MIN_PLOT_PX = 48
// Room left between two x labels.
const LABEL_GAP_PX = 6
const MAX_CAPTION_CHARS = 10
// A bar keeps its label cut short while this many narrow glyphs still fit.
const MIN_BAR_CAPTION_GLYPHS = 4

// A label's width, estimated from its size: a wide (CJK) glyph about 1.18em, any other 0.76em.
export function captionPx(text: string, labelPx: number): number {
  return Array.from(text).reduce((sum, ch) => sum + (/[\u0080-\uffff]/.test(ch) ? 1.18 : 0.76), 0) * labelPx
}

// The label as it fits in maxPx: whole when it is short enough, else cut with an ellipsis.
export function fitCaption(label: string, maxPx: number, labelPx: number): string {
  const chars = Array.from(label)
  if (chars.length <= MAX_CAPTION_CHARS && captionPx(label, labelPx) <= maxPx) return label
  let kept = ''
  for (const ch of chars.slice(0, MAX_CAPTION_CHARS - 1)) {
    if (captionPx(`${kept}${ch}…`, labelPx) > maxPx) break
    kept += ch
  }
  return `${kept}…`
}

export interface XLabel {
  readonly index: number
  readonly caption: string
  readonly x: number
}

interface XLabelInput {
  // Caption at each point index; an index without one shows no label.
  readonly captions: readonly (string | undefined)[]
  readonly points: number
  readonly xAt: (index: number) => number
  readonly width: number
  readonly labelPx: number
  // A bar's label names its bar, so bars cut labels short before they drop any,
  // as long as the cut labels still tell the bars apart; a line's labels run in
  // order, so a line drops labels and keeps each whole.
  readonly cutBeforeDropping: boolean
  readonly maxCount: number
}

// The x labels that fit: count of them spread over the points (rounded to a
// point), each placed inside the chart, none closer than LABEL_GAP_PX to the
// next. The check uses the rounded positions themselves, whose spacing is
// uneven, and the inward shift that keeps an end label inside the chart.
export function placeXLabels(input: XLabelInput): XLabel[] {
  const minBarCaption = captionPx('m'.repeat(MIN_BAR_CAPTION_GLYPHS), input.labelPx)
  for (let count = Math.min(input.points, input.maxCount); count >= 1; count -= 1) {
    const indexes = [...new Set(Array.from({ length: count }, (_, i) =>
      Math.round(i * (input.points - 1) / Math.max(1, count - 1))))]
    const closest = Math.min(Number.POSITIVE_INFINITY,
      ...indexes.slice(1).map((index, i) => input.xAt(index) - input.xAt(indexes[i]!)))
    const room = Math.min(closest - LABEL_GAP_PX, input.width - 4)
    if (input.cutBeforeDropping && count > 1 && room < minBarCaption) continue
    const cut = input.cutBeforeDropping || count <= 2
    const placed = indexes.flatMap((index) => {
      const label = input.captions[index]
      if (!label) return []
      const caption = fitCaption(label, cut ? room : Number.POSITIVE_INFINITY, input.labelPx)
      const half = captionPx(caption, input.labelPx) / 2
      const x = Math.max(half + 2, Math.min(input.width - half - 2, input.xAt(index)))
      return [{ index, caption, x, half }]
    })
    const apart = placed.every((label, i) => {
      const before = placed[i - 1]
      return !before || label.x - label.half - (before.x + before.half) >= LABEL_GAP_PX - 0.5
    })
    // "Dec 13" and "Dec 14" both cut to "Dec…" name neither bar.
    const distinct = new Set(placed.map(label => label.caption)).size === placed.length
      || new Set(placed.map(label => input.captions[label.index])).size !== placed.length
    if ((apart && distinct) || count === 1) return placed.map(({ index, caption, x }) => ({ index, caption, x }))
  }
  return []
}

export interface DrawnBox {
  readonly width: number
  readonly maxHeight: number
  readonly labelPx: number
}

const UNMEASURED_BOX: DrawnBox = { width: BASE_WIDTH, maxHeight: Number.POSITIVE_INFINITY, labelPx: BASE_LABEL_PX }

export function useDrawnBox(svg: SVGSVGElement | null): DrawnBox {
  const [box, setBox] = useState<DrawnBox>(UNMEASURED_BOX)
  useLayoutEffect(() => {
    if (!svg || typeof ResizeObserver === 'undefined') return
    const viewport = svg.parentElement
    if (!viewport) return
    const measure = () => {
      const style = getComputedStyle(svg)
      // A dense bar chart can be wider than the column. Read the column
      // so it can shrink back on resize without feeding its own width back.
      const width = Math.round(viewport.getBoundingClientRect().width)
      const labelPx = Number.parseFloat(style.fontSize)
      if (width <= 0 || !Number.isFinite(labelPx)) return
      // A percentage max-height stays a percentage when computed; only a px cap is read.
      const maxHeight = style.maxHeight.endsWith('px') ? Number.parseFloat(style.maxHeight) : Number.POSITIVE_INFINITY
      const next: DrawnBox = { width, maxHeight, labelPx }
      setBox(prev => (prev.width === next.width && prev.maxHeight === next.maxHeight && prev.labelPx === next.labelPx ? prev : next))
    }
    measure()
    const observer = new ResizeObserver(measure)
    observer.observe(viewport)
    // The UI scale lives on the root's style and changes the label size without
    // changing the chart's width.
    const rootStyle = new MutationObserver(measure)
    rootStyle.observe(document.documentElement, { attributes: true, attributeFilter: ['style'] })
    return () => {
      observer.disconnect()
      rootStyle.disconnect()
    }
  }, [svg])
  return box
}
