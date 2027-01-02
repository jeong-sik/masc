/**
 * Zero-JS semantic `<figure data-masc-chart="column|stacked|bar|line|area|pie|heatmap">`
 * table parser and inline `<svg>` chart synthesizer for HTML artifact previews.
 *
 * The document renderer image draws exported charts with this same file, so a
 * server that takes a change here runs `masc document-renderer-setup` again.
 */

export type MascChartKind = 'column' | 'stacked' | 'bar' | 'line' | 'area' | 'pie' | 'heatmap'

export interface MascChartSeries {
  readonly name: string
  readonly values: readonly (number | null)[]
  /** How many decimals the table wrote for each value, so that its 63.0 is not drawn as 63. */
  readonly decimals: readonly number[]
}

export interface MascChartData {
  readonly kind: MascChartKind
  readonly categoryHeader: string
  readonly categories: readonly string[]
  readonly series: readonly MascChartSeries[]
  /** What the page says happened at each category, '' to show its value alone, or null. */
  readonly notes: readonly (string | null)[]
}


const SVG_NS = 'http://www.w3.org/2000/svg'

/**
 * A drawing shrinks with its column and its text shrinks along, so each chart is
 * drawn twice: for a whole column, and for half a column or a phone. components.css
 * shows the one that fits. A phone of 390 pixels leaves about 330 to a chart.
 */
const WIDE = 640
const NARROW = 320


/** The color of each series in turn. The export gives Excel the same ones. */
export const CHART_PALETTE: readonly string[] = [
  'var(--brass-1)',
  'var(--info)',
  'var(--ok)',
  'var(--stalled)',
  'var(--k-1)',
  'var(--k-2)',
  'var(--k-4)',
  'var(--k-6)',
  'var(--k-8)',
  'var(--k-9)',
  'var(--k-10)',
  'var(--k-12)',
]


const PLAIN_NUMBER_RE = /^[+-]?(?:\d+\.?\d*|\.\d+)$/


function parseMascChartKind(raw: string | null): MascChartKind | null {
  switch (raw?.trim().toLowerCase()) {
    case 'column':
      return 'column'
    case 'stacked':
      return 'stacked'
    case 'bar':
      return 'bar'
    case 'line':
      return 'line'
    case 'area':
      return 'area'
    case 'pie':
      return 'pie'
    case 'heatmap':
      return 'heatmap'
    default:
      return null
  }
}

function hasMergedSpan(cell: Element): boolean {
  const rsAttr = cell.getAttribute('rowspan')
  if (rsAttr !== null) {
    const rs = Number.parseInt(rsAttr, 10)
    if (!Number.isFinite(rs) || rs !== 1) return true
  }
  const csAttr = cell.getAttribute('colspan')
  if (csAttr !== null) {
    const cs = Number.parseInt(csAttr, 10)
    if (!Number.isFinite(cs) || cs !== 1) return true
  }
  const tableCell = cell as HTMLTableCellElement
  if (typeof tableCell.rowSpan === 'number' && tableCell.rowSpan > 1) return true
  if (typeof tableCell.colSpan === 'number' && tableCell.colSpan > 1) return true
  return false
}

function getDirectTableRows(table: HTMLTableElement): HTMLTableRowElement[] {
  const rows: HTMLTableRowElement[] = []
  for (const child of Array.from(table.children)) {
    const tag = child.tagName.toUpperCase()
    if (tag === 'TR') {
      rows.push(child as HTMLTableRowElement)
    } else if (tag === 'THEAD' || tag === 'TBODY' || tag === 'TFOOT') {
      for (const sectionChild of Array.from(child.children)) {
        if (sectionChild.tagName.toUpperCase() === 'TR') {
          rows.push(sectionChild as HTMLTableRowElement)
        }
      }
    }
  }
  return rows
}

function getRowCells(row: HTMLTableRowElement): HTMLTableCellElement[] {
  return Array.from(row.children).filter((el): el is HTMLTableCellElement => {
    const tag = el.tagName.toUpperCase()
    return tag === 'TH' || tag === 'TD'
  })
}

function sumOfValues(values: readonly (number | null)[]): number {
  return values.reduce<number>((sum, value) => sum + (value ?? 0), 0)
}

/** Whether the shape can show these columns without misreading them. */
function canDraw(kind: MascChartKind, columns: ReadonlyArray<readonly (number | null)[]>): boolean {
  const hasNegative = columns.some((column) => column.some((value) => value !== null && value < 0))
  switch (kind) {
    case 'column':
    case 'bar':
    case 'line':
      return true
    case 'area':
      return columns.length === 1
    case 'stacked':
      // A total with an unknown part is not known either.
      return !hasNegative && columns.every((column) => !column.includes(null))
    case 'heatmap':
      return !hasNegative
    case 'pie':
      return columns.length === 1 && !hasNegative && sumOfValues(columns[0]!) > 0
  }
}

export function parseMascChartTable(
  table: HTMLTableElement,
  kind: MascChartKind,
): MascChartData | null {
  const rows = getDirectTableRows(table)
  if (rows.length < 2) return null

  const headerCells = getRowCells(rows[0]!)
  if (headerCells.length < 2) return null
  if (headerCells.some(hasMergedSpan)) return null

  const categoryHeader = headerCells[0]!.textContent?.trim() ?? ''
  if (!categoryHeader) return null

  const seriesCount = headerCells.length - 1
  const seriesNames: string[] = []
  for (let i = 1; i < headerCells.length; i += 1) {
    const name = headerCells[i]!.textContent?.trim() ?? ''
    if (!name) return null
    seriesNames.push(name)
  }

  const categories: string[] = []
  const notes: Array<string | null> = []
  const columns: Array<Array<number | null>> = seriesNames.map(() => [])
  const decimals: number[][] = seriesNames.map(() => [])
  let nonNullCount = 0

  for (let r = 1; r < rows.length; r += 1) {
    const cells = getRowCells(rows[r]!)
    if (cells.length !== headerCells.length) return null
    if (cells.some(hasMergedSpan)) return null

    const category = cells[0]!.textContent?.trim() ?? ''
    if (!category) return null
    categories.push(category)
    notes.push(rows[r]!.getAttribute('data-masc-note')?.trim() ?? null)

    for (let s = 0; s < seriesCount; s += 1) {
      const raw = cells[s + 1]!.textContent?.trim() ?? ''
      decimals[s]!.push(countDecimals(raw))
      if (raw === '') {
        columns[s]!.push(null)
        continue
      }
      if (!PLAIN_NUMBER_RE.test(raw)) return null
      const parsed = Number(raw)
      if (!Number.isFinite(parsed)) return null
      columns[s]!.push(parsed)
      nonNullCount += 1
    }
  }

  if (categories.length === 0 || nonNullCount === 0) return null

  if (!canDraw(kind, columns)) return null

  return {
    kind,
    categoryHeader,
    categories,
    notes,
    series: seriesNames.map((name, idx) => ({
      name,
      values: columns[idx]!,
      decimals: decimals[idx]!,
    })),
  }
}

function createSvgEl(
  doc: Document,
  tag: string,
  attrs: Readonly<Record<string, string | number>> = {},
  text?: string,
): SVGElement {
  const el = doc.createElementNS(SVG_NS, tag)
  for (const [k, v] of Object.entries(attrs)) {
    el.setAttribute(k, String(v))
  }
  if (text !== undefined) {
    el.textContent = text
  }
  return el
}

function appendTitle(doc: Document, parent: SVGElement, text: string): void {
  parent.appendChild(createSvgEl(doc, 'title', {}, text))
}

function trimTrailingZeros(s: string): string {
  return s.replace(/\.0+$|(\.\d*[1-9])0+$/, '$1')
}

function countDecimals(plainNumber: string): number {
  const dot = plainNumber.indexOf('.')
  return dot === -1 ? 0 : plainNumber.length - dot - 1
}

/** At most `most` decimals, without closing zeros unless the table wrote them. */
function toDecimals(abs: number, most: number, written: number): string {
  const trimmed = trimTrailingZeros(abs.toFixed(most))
  const least = Math.min(most, written)
  return countDecimals(trimmed) < least ? abs.toFixed(least) : trimmed
}

function addThousandsCommas(numStr: string): string {
  const dotIdx = numStr.indexOf('.')
  if (dotIdx === -1) {
    return numStr.replace(/\B(?=(\d{3})+(?!\d))/g, ',')
  }
  const intPart = numStr.slice(0, dotIdx).replace(/\B(?=(\d{3})+(?!\d))/g, ',')
  return `${intPart}${numStr.slice(dotIdx)}`
}

function normalizeFormattedNumber(formatted: string): string {
  if (/^-0+(?:,0+)*(?:\.0+)?(?:[KMB]|e[+-]?\d+)?$/i.test(formatted)) {
    return '0'
  }
  return formatted
}

function decimalPlacesForStep(step: number): number {
  if (!Number.isFinite(step) || step <= 0) return 0
  const cleaned = Number(step.toPrecision(6))
  if (cleaned >= 1 && Number.isInteger(cleaned)) return 0
  const expStr = cleaned.toExponential()
  const match = expStr.match(/^(\d)(?:\.(\d+))?e([+-]\d+)$/)
  if (!match) return Math.max(0, Math.ceil(-Math.log10(step) - 1e-9))
  const fracLen = match[2] ? match[2].length : 0
  const exp = Number.parseInt(match[3]!, 10)
  return Math.max(0, fracLen - exp)
}

function formatAxisTickNumber(value: number, step: number): string {
  if (!Number.isFinite(value)) return String(value)
  if (value === 0 || Object.is(value, -0)) return '0'
  const abs = Math.abs(value)
  const sign = value < 0 ? '-' : ''
  const safeStep = Number.isFinite(step) && step > 0 ? step : 0

  if (abs >= 10_000 && safeStep > 0) {
    const [unit, suffix] =
      abs >= 1_000_000_000
        ? ([1_000_000_000, 'B'] as const)
        : abs >= 1_000_000
          ? ([1_000_000, 'M'] as const)
          : ([1_000, 'K'] as const)
    const unitDecimals = decimalPlacesForStep(safeStep / unit)
    if (unitDecimals <= 2) {
      return normalizeFormattedNumber(
        `${sign}${trimTrailingZeros((abs / unit).toFixed(unitDecimals))}${suffix}`,
      )
    }
  }

  if (safeStep > 0 && safeStep < 1e-6) {
    return normalizeFormattedNumber(value.toExponential(2).replace(/\.?0+e/, 'e'))
  }

  const decimals =
    safeStep > 0
      ? Math.min(8, decimalPlacesForStep(safeStep))
      : Number.isInteger(value)
        ? 0
        : abs >= 100
          ? 1
          : 2
  const fixed = trimTrailingZeros(abs.toFixed(decimals))
  const grouped = abs >= 10_000 ? addThousandsCommas(fixed) : fixed
  return normalizeFormattedNumber(`${sign}${grouped}`)
}

function formatAxisTicks(ticks: readonly number[], step: number): readonly string[] {
  const labels = ticks.map((t) => formatAxisTickNumber(t, step))
  const distinctTicks = new Set(ticks.map((t) => (t === 0 ? 0 : t))).size
  if (new Set(labels).size >= distinctTicks) {
    return labels
  }
  return ticks.map((t) => {
    if (!Number.isFinite(t)) return String(t)
    if (t === 0 || Object.is(t, -0)) return '0'
    const abs = Math.abs(t)
    const sign = t < 0 ? '-' : ''
    if (abs < 1e-6) {
      return normalizeFormattedNumber(t.toExponential(4).replace(/\.?0+e/, 'e'))
    }
    const exact = String(Number(abs.toPrecision(10)))
    return normalizeFormattedNumber(`${sign}${abs >= 10_000 ? addThousandsCommas(exact) : exact}`)
  })
}

/** `written` is how many decimals the table wrote for this value. */
function formatDataValueNumber(value: number, written: number, step?: number): string {
  if (!Number.isFinite(value)) return String(value)
  const abs = Math.abs(value)
  const sign = value < 0 ? '-' : ''
  const safeStep = step !== undefined && Number.isFinite(step) && step > 0 ? step : 0

  if (abs >= 10_000) {
    const [unit, suffix] =
      abs >= 1_000_000_000
        ? ([1_000_000_000, 'B'] as const)
        : abs >= 1_000_000
          ? ([1_000_000, 'M'] as const)
          : ([1_000, 'K'] as const)
    if (safeStep > 0) {
      const unitDecimals = decimalPlacesForStep(safeStep / unit)
      if (unitDecimals <= 2) {
        const dec = Math.min(2, Math.max(1, unitDecimals))
        return normalizeFormattedNumber(
          `${sign}${trimTrailingZeros((abs / unit).toFixed(dec))}${suffix}`,
        )
      }
      const exactDecimals = Math.min(6, decimalPlacesForStep(safeStep))
      const fixed = trimTrailingZeros(abs.toFixed(exactDecimals))
      return normalizeFormattedNumber(`${sign}${addThousandsCommas(fixed)}`)
    }
    return normalizeFormattedNumber(
      `${sign}${trimTrailingZeros((abs / unit).toFixed(1))}${suffix}`,
    )
  }

  if (Number.isInteger(value) && written === 0) {
    return normalizeFormattedNumber(`${sign}${Math.trunc(abs)}`)
  }

  if (abs > 0 && abs < 1e-6) {
    return normalizeFormattedNumber(value.toExponential(2).replace(/\.?0+e/, 'e'))
  }

  const stepDecimals = safeStep > 0 ? decimalPlacesForStep(safeStep) : 0
  if (abs > 0 && abs < 0.01) {
    const leadingZeros = Math.max(0, Math.floor(-Math.log10(abs)))
    const decimals = Math.min(8, Math.max(stepDecimals, leadingZeros + 3))
    return `${sign}${toDecimals(abs, decimals, written)}`
  }

  if (abs >= 100) {
    const decimals = Math.min(4, Math.max(1, stepDecimals))
    return `${sign}${toDecimals(abs, decimals, written)}`
  }

  const decimals = Math.min(6, Math.max(2, stepDecimals))
  return `${sign}${toDecimals(abs, decimals, written)}`
}

/** Every digit that the table wrote, for a value that the page points at. */
function formatWholeNumber(value: number, written: number): string {
  return normalizeFormattedNumber(
    `${value < 0 ? '-' : ''}${addThousandsCommas(Math.abs(value).toFixed(written))}`,
  )
}

function isWideCodePoint(cp: number): boolean {
  return (
    (cp >= 0x1100 && cp <= 0x115f) ||
    (cp >= 0x2e80 && cp <= 0xa4cf) ||
    (cp >= 0xac00 && cp <= 0xd7a3) ||
    (cp >= 0xf900 && cp <= 0xfaff) ||
    (cp >= 0xfe10 && cp <= 0xfe6f) ||
    (cp >= 0xff01 && cp <= 0xff60) ||
    (cp >= 0xffe0 && cp <= 0xffe6) ||
    (cp >= 0x20000 && cp <= 0x2fffd) ||
    (cp >= 0x30000 && cp <= 0x3fffd)
  )
}

/** Errs above what Helvetica draws: a name given too little room loses its first letter. */
export function estimateTextWidthPx(text: string, fontSize: number): number {
  let px = 0
  for (const ch of text) {
    const cp = ch.codePointAt(0) ?? 0
    if (isWideCodePoint(cp)) {
      px += fontSize * 1.02
    } else if (/\p{Emoji_Presentation}/u.test(ch)) {
      px += fontSize * 1.3
    } else if (/[MWm@%…—→]/.test(ch)) {
      px += fontSize * 1.02
    } else if (/[A-Zw&]/.test(ch)) {
      px += fontSize * 0.79
    } else if (ch === ' ' || ch === '.' || ch === ',' || ch === ':' || ch === 'i' || ch === 'l') {
      px += fontSize * 0.36
    } else {
      px += fontSize * 0.66
    }
  }
  return px
}

/** The text as far as it fits into the room, both in the units of the drawing. */
function fitToWidth(text: string, fontSize: number, room: number): string {
  if (estimateTextWidthPx(text, fontSize) <= room) return text
  let out = ''
  for (const ch of text) {
    if (estimateTextWidthPx(`${out}${ch}…`, fontSize) > room) break
    out += ch
  }
  return `${out}…`
}

/** The end of the text, as far as it fits into the room. */
function fitEndToWidth(text: string, fontSize: number, room: number): string {
  if (estimateTextWidthPx(text, fontSize) <= room) return text
  let out = ''
  for (const ch of Array.from(text).reverse()) {
    if (estimateTextWidthPx(`…${ch}${out}`, fontSize) > room) break
    out = `${ch}${out}`
  }
  return `…${out}`
}

/** How a name without room is cut, and whether another name reads the same after that. */
interface NameCut {
  readonly fit: (name: string, fontSize: number, room: number) => string
  readonly alsoFits: (cut: string, other: string) => boolean
}

/** `12/…` fits both `12/16` and `12/17`. */
const KEEP_BEGINNING: NameCut = {
  fit: fitToWidth,
  alsoFits: (cut, other) => other.startsWith(cut.slice(0, -'…'.length)),
}

/** `…A` and `…B` for names that differ only at their end. */
const KEEP_END: NameCut = {
  fit: fitEndToWidth,
  alsoFits: (cut, other) => other.endsWith(cut.slice('…'.length)),
}

/** Whether a cut name could as well be another one. */
function readsAsAnother(name: string, text: string, names: readonly string[], cut: NameCut): boolean {
  return text !== name && names.some((other) => other !== name && cut.alsoFits(text, other))
}

/**
 * Names that all stand in the drawing, each as far as its room goes. They keep their ends
 * where fewer of them read as another one than with their beginnings.
 */
function cutNames(
  names: readonly string[],
  fontSize: number,
  roomOf: (index: number) => number,
): readonly string[] {
  const keep = (cut: NameCut) => {
    const texts = names.map((name, index) => cut.fit(name, fontSize, roomOf(index)))
    return { texts, alike: texts.filter((text, index) => readsAsAnother(names[index]!, text, names, cut)).length }
  }
  const beginnings = keep(KEEP_BEGINNING)
  const ends = keep(KEEP_END)
  return ends.alike < beginnings.alike ? ends.texts : beginnings.texts
}

/** The name on two lines that both fit: cut at a space, or else between two letters of a script that breaks anywhere. */
function onTwoLines(name: string, fontSize: number, room: number): readonly string[] | null {
  // Two lines hold twice the room, and the break takes the place of a space.
  if (estimateTextWidthPx(name, fontSize) > 2 * room + estimateTextWidthPx(' ', fontSize)) return null
  const letters = Array.from(name)
  const isWide = (letter: string) => isWideCodePoint(letter.codePointAt(0)!)
  const evenest = (mayBreak: (before: string, after: string) => boolean) =>
    letters
      .flatMap((after, at) => {
        if (at === 0 || !mayBreak(letters[at - 1]!, after)) return []
        const lines = [letters.slice(0, at).join('').trim(), letters.slice(at).join('').trim()]
        return [{ lines, widest: Math.max(...lines.map((line) => estimateTextWidthPx(line, fontSize))) }]
      })
      .filter(({ widest }) => widest <= room)
      .sort((a, b) => a.widest - b.widest)[0]?.lines
  return evenest((_, after) => after === ' ') ?? evenest((before, after) => isWide(before) && isWide(after)) ?? null
}

interface AxisScale {
  readonly min: number
  readonly max: number
  readonly step: number
  readonly ticks: readonly number[]
}

function computeNiceScale(rawMin: number, rawMax: number, includeZero: boolean, targetTicks = 4): AxisScale {
  let lo = includeZero ? Math.min(0, rawMin) : rawMin
  let hi = includeZero ? Math.max(0, rawMax) : rawMax

  if (lo === hi) {
    if (lo === 0) {
      hi = 1
    } else if (lo > 0) {
      lo = includeZero ? 0 : lo * 0.8
      hi = hi * 1.2
    } else {
      lo = lo * 1.2
      hi = includeZero ? 0 : hi * 0.8
    }
  }

  const range = hi - lo
  const roughStep = range / Math.max(1, targetTicks)
  const magnitude = Math.pow(10, Math.floor(Math.log10(roughStep)))
  const residual = roughStep / magnitude
  const niceFactor = residual <= 1 ? 1 : residual <= 2 ? 2 : residual <= 2.5 ? 2.5 : residual <= 5 ? 5 : 10
  const step = Number((niceFactor * magnitude).toPrecision(10))

  const niceMin = Math.floor(lo / step) * step
  const niceMax = Math.ceil(hi / step) * step
  const ticks: number[] = []
  const count = Math.min(12, Math.round((niceMax - niceMin) / step))
  for (let i = 0; i <= count; i += 1) {
    const val = niceMin + i * step
    ticks.push(Math.abs(val) < step * 1e-9 ? 0 : Number(val.toPrecision(10)))
  }
  const cleanMin = Math.abs(niceMin) < step * 1e-9 ? 0 : Number(niceMin.toPrecision(10))
  const cleanMax = Math.abs(niceMax) < step * 1e-9 ? 0 : Number(niceMax.toPrecision(10))
  return { min: cleanMin, max: cleanMax, step, ticks }
}

function seriesColor(index: number): string {
  return CHART_PALETTE[index % CHART_PALETTE.length]!
}

interface LegendItemLayout {
  readonly index: number
  readonly name: string
  readonly label: string
  readonly x: number
  readonly row: number
}

interface SeriesLegendLayout {
  readonly items: readonly LegendItemLayout[]
  readonly rowCount: number
  readonly height: number
}

const LEGEND_ROW_STEP = 18
const AREA_OPACITY = 0.16
const STACK_GAP = 2
const STACK_LABEL_HEIGHT = 15
const HEAT_COLOR = 'var(--info)'
/**
 * How much of the colour each step of a heatmap takes. Steps 0.56 to 0.82 are
 * left out: there neither the text colour nor the surface colour reaches a
 * contrast of 4.5 on the cell in both themes.
 */
const HEAT_STEPS = [
  { opacity: 0.1, text: 'var(--fg-1)' },
  { opacity: 0.24, text: 'var(--fg-1)' },
  { opacity: 0.38, text: 'var(--fg-1)' },
  { opacity: 0.54, text: 'var(--fg-1)' },
  { opacity: 0.88, text: 'var(--bg-1)' },
] as const

function layoutSeriesLegend(
  series: readonly MascChartSeries[],
  xStart: number,
  maxX = 620,
): SeriesLegendLayout {
  if (series.length <= 1) {
    return { items: [], rowCount: 0, height: 0 }
  }
  const labels = cutNames(series.map(({ name }) => name), 11, () => maxX - xStart - 15)
  const items: LegendItemLayout[] = []
  let cursorX = xStart
  let row = 0
  for (let i = 0; i < series.length; i += 1) {
    const label = labels[i]!
    const itemWidth = 10 + 5 + Math.ceil(estimateTextWidthPx(label, 11)) + 16
    if (cursorX > xStart && cursorX + itemWidth > maxX) {
      row += 1
      cursorX = xStart
    }
    items.push({ index: i, name: series[i]!.name, label, x: cursorX, row })
    cursorX += itemWidth
  }
  const rowCount = row + 1
  return {
    items,
    rowCount,
    height: rowCount * LEGEND_ROW_STEP + 14,
  }
}

function appendSeriesLegend(
  doc: Document,
  svg: SVGElement,
  layout: SeriesLegendLayout,
  yBaseline = 20,
): void {
  if (layout.items.length === 0) return
  const group = createSvgEl(doc, 'g', { class: 'masc-chart-legend' })
  for (const item of layout.items) {
    const y = yBaseline + item.row * LEGEND_ROW_STEP
    group.appendChild(
      createSvgEl(doc, 'rect', {
        x: item.x,
        y: y - 9,
        width: 10,
        height: 10,
        rx: 2,
        fill: seriesColor(item.index),
      }),
    )
    const txt = createSvgEl(
      doc,
      'text',
      {
        x: item.x + 15,
        y,
        fill: 'var(--fg-2)',
        'font-size': 11,
        'font-weight': 500,
      },
      item.label,
    )
    appendTitle(doc, txt, item.name)
    group.appendChild(txt)
  }
  svg.appendChild(group)
}

function collectFiniteValues(series: readonly MascChartSeries[]): number[] {
  const vals: number[] = []
  for (const s of series) {
    for (const v of s.values) {
      if (v !== null) vals.push(v)
    }
  }
  return vals
}

function appendValueAxis(
  doc: Document,
  svg: SVGElement,
  scale: AxisScale,
  tickLabels: readonly string[],
  yOf: (value: number) => number,
  left: number,
  right: number,
): void {
  for (let i = 0; i < scale.ticks.length; i += 1) {
    const tick = scale.ticks[i]!
    const label = tickLabels[i]!
    const y = yOf(tick)
    const isZero = tick === 0
    svg.appendChild(
      createSvgEl(doc, 'line', {
        x1: left,
        y1: y.toFixed(1),
        x2: right,
        y2: y.toFixed(1),
        stroke: isZero ? 'var(--line-2)' : 'var(--line-1)',
        'stroke-width': isZero ? 1.25 : 1,
        'stroke-dasharray': isZero ? 'none' : '3 3',
      }),
    )
    svg.appendChild(
      createSvgEl(
        doc,
        'text',
        {
          x: left - 8,
          y: (y + 3.5).toFixed(1),
          'text-anchor': 'end',
          fill: 'var(--fg-3)',
          'font-size': 11,
          style: 'font-variant-numeric: tabular-nums;',
        },
        label,
      ),
    )
  }
}

/** Room for the numbers of the value axis. */
function axisMargin(tickWidth: number, width: number): number {
  return Math.max(width === NARROW ? 32 : 56, Math.min(140, Math.ceil(tickWidth) + 16))
}

/** Four letters, the least that a cut name keeps. */
const LEAST_LABEL_PX = 30

/** The last name always shows, and no other name stands closer to it than the rest do. */
function showsCategoryLabel(index: number, count: number, stride: number): boolean {
  return index === count - 1 || (index % stride === 0 && count - 1 - index >= stride)
}

const CATEGORY_NAME_SIZE = 11
const CATEGORY_LINE_STEP = 12

interface CategoryNames {
  readonly names: readonly string[]
  /** The middle of a category, where its name stands. */
  readonly centerOf: (index: number) => number
  /** The room of one category. */
  readonly step: number
  readonly leastStride: number
  readonly width: number
}

interface PlacedName {
  readonly name: string
  readonly lines: readonly string[]
  readonly start: number
  readonly end: number
}

/**
 * Which categories get a name in the drawing, how much of it, and where. No name leaves
 * the drawing or touches the next one. A name too long for one line stands on two, but no
 * other name gives way for that. When a cut name no longer tells which one it is,
 * fewer stand there with more room each. Where that would leave one name for the whole
 * chart, the names keep their ends instead.
 */
function placeCategoryNames(categories: CategoryNames): readonly PlacedName[] {
  const placed = placeCutNames(categories, KEEP_BEGINNING)
  if (placed.length > 1) return placed
  const ends = placeCutNames(categories, KEEP_END)
  return ends.length > 1 ? ends : placed
}

function placeCutNames(
  { names, centerOf, step, leastStride, width }: CategoryNames,
  cut: NameCut,
): readonly PlacedName[] {
  for (let stride = leastStride; ; stride += 1) {
    // One unit stays free between two names.
    const room = step * stride - 1
    const place = (roomAt: (center: number) => number): PlacedName[] =>
      names.flatMap((name, index) => {
        if (!showsCategoryLabel(index, names.length, stride)) return []
        const center = centerOf(index)
        const text = cut.fit(name, CATEGORY_NAME_SIZE, roomAt(center))
        const mayBreak = text !== name && stride === leastStride
        const lines = (mayBreak ? onTwoLines(name, CATEGORY_NAME_SIZE, roomAt(center)) : null) ?? [text]
        const length = Math.max(...lines.map((line) => estimateTextWidthPx(line, CATEGORY_NAME_SIZE)))
        const start = Math.max(0, Math.min(width - length, center - length / 2))
        return [{ name, lines, start, end: start + length }]
      })
    // A name at the edge moves inside. Where that reaches the next name, it keeps to the
    // side of its own category that the edge leaves.
    const moved = place(() => room)
    const placed = moved.some(({ start }, i) => i > 0 && start < moved[i - 1]!.end + 1)
      ? place((center) => Math.min(room, room / 2 + center, room / 2 + width - center))
      : moved
    // Alone, the last name stays whatever is left of it. A stride as long as the row
    // comes to that, so this ends.
    const unclear = placed.some(
      ({ name, lines }) =>
        lines.length === 1 &&
        lines[0] !== name &&
        (step * stride < LEAST_LABEL_PX || readsAsAnother(name, lines[0]!, names, cut)),
    )
    if (placed.length === 1 || !unclear) return placed
  }
}

/** `firstLineAt` says where a name of that many lines begins. */
function appendCategoryNames(
  doc: Document,
  svg: SVGElement,
  firstLineAt: (lineCount: number) => number,
  categories: CategoryNames,
): void {
  for (const { name, lines, start, end } of placeCategoryNames(categories)) {
    const x = ((start + end) / 2).toFixed(1)
    const [first, ...rest] = lines
    const labelEl = createSvgEl(
      doc,
      'text',
      {
        x,
        y: firstLineAt(lines.length).toFixed(1),
        'text-anchor': 'middle',
        fill: 'var(--fg-2)',
        'font-size': CATEGORY_NAME_SIZE,
      },
      first,
    )
    for (const line of rest) labelEl.appendChild(createSvgEl(doc, 'tspan', { x, dy: CATEGORY_LINE_STEP }, line))
    appendTitle(doc, labelEl, name)
    svg.appendChild(labelEl)
  }
}

function renderColumnChart(doc: Document, svg: SVGElement, data: MascChartData, width: number): number {
  const allVals = collectFiniteValues(data.series)
  const scale = computeNiceScale(Math.min(...allVals), Math.max(...allVals), true, 4)
  const tickLabels = formatAxisTicks(scale.ticks, scale.step)
  const maxTickWidthPx = tickLabels.reduce(
    (acc, lbl) => Math.max(acc, estimateTextWidthPx(lbl, 11)),
    0,
  )

  const marginLeft = axisMargin(maxTickWidthPx, width)
  const marginRight = 20
  const marginBottom = 46
  const legendLayout = layoutSeriesLegend(data.series, marginLeft, width - marginRight)
  const marginTop = legendLayout.rowCount > 0 ? legendLayout.height + 6 : 18
  const plotH = legendLayout.rowCount > 0 ? 220 : 212
  const height = marginTop + plotH + marginBottom
  const plotW = width - marginLeft - marginRight

  const yOf = (v: number) => marginTop + ((scale.max - v) / (scale.max - scale.min)) * plotH
  const yZero = yOf(0)

  appendSeriesLegend(doc, svg, legendLayout, 20)

  appendValueAxis(doc, svg, scale, tickLabels, yOf, marginLeft, width - marginRight)

  const catCount = data.categories.length
  const seriesCount = data.series.length
  const slotW = plotW / catCount
  const groupPad = Math.min(18, slotW * 0.22)
  const groupW = Math.max(seriesCount, slotW - groupPad)
  const barGap = seriesCount > 1 ? Math.min(4, Math.max(0, (groupW - seriesCount) * 0.12)) : 0
  const barW = Math.max(1, Math.min(44, (groupW - barGap * (seriesCount - 1)) / seriesCount))
  const totalBarsW = barW * seriesCount + barGap * (seriesCount - 1)
  const barRadius = Math.min(3, barW / 2)

  for (let c = 0; c < catCount; c += 1) {
    const cat = data.categories[c]!
    const slotCenter = marginLeft + slotW * (c + 0.5)
    const startX = slotCenter - totalBarsW / 2

    for (let s = 0; s < seriesCount; s += 1) {
      const val = data.series[s]!.values[c]
      if (val === null || val === undefined) continue
      const yVal = yOf(val)
      const rectY = Math.min(yVal, yZero)
      const rectH = Math.max(val === 0 ? 1.5 : 2, Math.abs(yZero - yVal))
      const x = startX + s * (barW + barGap)
      const rect = createSvgEl(doc, 'rect', {
        x: x.toFixed(1),
        y: rectY.toFixed(1),
        width: barW.toFixed(1),
        height: rectH.toFixed(1),
        rx: barRadius.toFixed(1),
        fill: seriesColor(s),
      })
      appendTitle(doc, rect, `${cat} · ${data.series[s]!.name}: ${val}`)
      svg.appendChild(rect)
    }
  }

  appendCategoryNames(doc, svg, () => height - 18, {
    names: data.categories,
    centerOf: (c) => marginLeft + slotW * (c + 0.5),
    step: slotW,
    leastStride: catCount > 12 ? Math.ceil(catCount / 10) : 1,
    width,
  })

  return height
}

const BAR_NAME_SIZE = 11.5
/** A longer name is cut, so that room is left for the bars. */
const MOST_NAME_ROOM = 226

function renderBarChart(doc: Document, svg: SVGElement, data: MascChartData, width: number): number {
  // A narrow chart has no room for names beside the bars: they stand above them.
  const namesAbove = width === NARROW
  const longestName = Math.max(...data.categories.map((cat) => estimateTextWidthPx(cat, BAR_NAME_SIZE)))
  const nameRoom = namesAbove ? width - 24 : Math.min(MOST_NAME_ROOM, Math.ceil(longestName))
  const barNames = cutNames(data.categories, BAR_NAME_SIZE, () => nameRoom)
  const marginLeft = namesAbove ? 12 : nameRoom + 14
  const marginBottom = 30

  const allVals = collectFiniteValues(data.series)
  const scale = computeNiceScale(Math.min(...allVals), Math.max(...allVals), true, namesAbove ? 3 : 4)
  const tickLabels = formatAxisTicks(scale.ticks, scale.step)

  let maxPosLabelPx = 0
  let maxNegLabelPx = 0
  for (const ser of data.series) {
    ser.values.forEach((val, c) => {
      if (val === null) return
      const px = estimateTextWidthPx(formatDataValueNumber(val, ser.decimals[c]!, scale.step), 10.5)
      if (val >= 0) {
        if (px > maxPosLabelPx) maxPosLabelPx = px
      } else if (px > maxNegLabelPx) {
        maxNegLabelPx = px
      }
    })
  }

  const marginRight = Math.max(68, Math.min(130, Math.ceil(maxPosLabelPx) + 16))
  const negReserve = scale.min < 0 ? Math.max(52, Math.min(120, Math.ceil(maxNegLabelPx) + 16)) : 0
  const plotLeft = marginLeft + negReserve
  const effectivePlotW = width - plotLeft - marginRight

  const legendLayout = layoutSeriesLegend(data.series, plotLeft, width - 16)
  const marginTop = legendLayout.rowCount > 0 ? legendLayout.height + 6 : 16

  const catCount = data.categories.length
  const seriesCount = data.series.length
  const barH = seriesCount === 1 ? 18 : Math.max(9, Math.min(14, Math.floor(32 / seriesCount)))
  const barGap = seriesCount > 1 ? 3 : 0
  const groupH = seriesCount * barH + (seriesCount - 1) * barGap
  const nameH = namesAbove ? 20 : 0
  const rowStep = Math.max(28, nameH + groupH + 14)
  const plotH = catCount * rowStep
  const height = marginTop + plotH + marginBottom

  const xOf = (v: number) => plotLeft + ((v - scale.min) / (scale.max - scale.min)) * effectivePlotW
  const xZero = xOf(0)

  appendSeriesLegend(doc, svg, legendLayout, 20)

  for (let i = 0; i < scale.ticks.length; i += 1) {
    const tick = scale.ticks[i]!
    const label = tickLabels[i]!
    const x = xOf(tick)
    const isZero = tick === 0
    svg.appendChild(
      createSvgEl(doc, 'line', {
        x1: x.toFixed(1),
        y1: marginTop,
        x2: x.toFixed(1),
        y2: marginTop + plotH,
        stroke: isZero ? 'var(--line-2)' : 'var(--line-1)',
        'stroke-width': isZero ? 1.25 : 1,
        'stroke-dasharray': isZero ? 'none' : '3 3',
      }),
    )
    svg.appendChild(
      createSvgEl(
        doc,
        'text',
        {
          x: x.toFixed(1),
          y: (marginTop + plotH + 18).toFixed(1),
          'text-anchor': 'middle',
          fill: 'var(--fg-3)',
          'font-size': 11,
          style: 'font-variant-numeric: tabular-nums;',
        },
        label,
      ),
    )
  }

  for (let c = 0; c < catCount; c += 1) {
    const cat = data.categories[c]!
    const rowTop = marginTop + c * rowStep
    const rowMid = rowTop + (rowStep + nameH) / 2
    const groupTop = rowMid - groupH / 2

    const labelEl = createSvgEl(
      doc,
      'text',
      {
        x: namesAbove ? marginLeft : marginLeft - 10,
        y: (namesAbove ? groupTop - 6 : rowMid + 4).toFixed(1),
        'text-anchor': namesAbove ? 'start' : 'end',
        fill: 'var(--fg-2)',
        'font-size': BAR_NAME_SIZE,
      },
      barNames[c]!,
    )
    appendTitle(doc, labelEl, cat)
    svg.appendChild(labelEl)

    for (let s = 0; s < seriesCount; s += 1) {
      const val = data.series[s]!.values[c]
      if (val === null || val === undefined) continue
      const xVal = xOf(val)
      const rectX = Math.min(xZero, xVal)
      const rectW = Math.max(val === 0 ? 2 : 3, Math.abs(xVal - xZero))
      const y = groupTop + s * (barH + barGap)
      const rect = createSvgEl(doc, 'rect', {
        x: rectX.toFixed(1),
        y: y.toFixed(1),
        width: rectW.toFixed(1),
        height: barH.toFixed(1),
        rx: 3,
        fill: seriesColor(s),
      })
      appendTitle(doc, rect, `${cat} · ${data.series[s]!.name}: ${val}`)
      svg.appendChild(rect)

      const valTextX = val >= 0 ? rectX + rectW + 6 : rectX - 6
      const anchor = val >= 0 ? 'start' : 'end'
      svg.appendChild(
        createSvgEl(
          doc,
          'text',
          {
            x: valTextX.toFixed(1),
            y: (y + barH / 2 + 3.5).toFixed(1),
            'text-anchor': anchor,
            fill: 'var(--fg-2)',
            'font-size': 10.5,
            // The grid lines end around the number instead of crossing it.
            stroke: 'var(--bg-1)',
            'stroke-width': 4,
            'stroke-linejoin': 'round',
            'paint-order': 'stroke',
            style: 'font-variant-numeric: tabular-nums;',
          },
          formatDataValueNumber(val, data.series[s]!.decimals[c]!, scale.step),
        ),
      )
    }
  }

  return height
}

const NOTE_SIZE = 11.5
const NOTE_LANE_HEIGHT = 17
const NOTE_GAP = 5
const NOTED_VALUE_SIZE = 12.5
const NOTED_VALUE_LINE = 14
const NOTED_VALUE_RISE = 10
const NOTED_VALUE_DROP = 19
const DRAWING_EDGE = 4
/** From the bottom of the drawing to the names under a line. */
const CATEGORY_NAMES_RISE = 18

interface NotedValue {
  readonly text: string
  readonly x: number
  readonly y: number
  /** Half of its width. */
  readonly half: number
}

interface PlacedNote {
  readonly category: number
  readonly x: number
  readonly text: string
  readonly start: number
  readonly end: number
  /** 0 stands right above the plot. */
  readonly lane: number
}

/** Keeps letters apart from a line that runs behind them. */
const HALO = {
  stroke: 'var(--bg-1)',
  'stroke-width': 4,
  'stroke-linejoin': 'round',
  'paint-order': 'stroke',
} as const

/**
 * Each note beside the top of its rule, like a flag: to the right where it fits,
 * else to the left. A rule that would run through a flag on the left turns its
 * own flag left too. Of two flags that touch, the one with the free rule stands
 * higher, so its rule passes beside the other.
 */
function placeNotes(
  notes: readonly (string | null)[],
  xOf: (category: number) => number,
  width: number,
): readonly PlacedNote[] {
  const left: Omit<PlacedNote, 'lane'>[] = []
  const right: Omit<PlacedNote, 'lane'>[] = []
  let leftFlagsFrom = width
  for (let category = notes.length - 1; category >= 0; category -= 1) {
    const note = notes[category]
    if (!note) continue
    const x = xOf(category)
    const roomRight = width - DRAWING_EDGE - (x + NOTE_GAP)
    const roomLeft = x - NOTE_GAP - DRAWING_EDGE
    const whole = estimateTextWidthPx(note, NOTE_SIZE)
    const fitsLeft = whole <= roomLeft
    const toLeft = whole <= roomRight ? fitsLeft && x > leftFlagsFrom : fitsLeft || roomLeft > roomRight
    const text = fitToWidth(note, NOTE_SIZE, toLeft ? roomLeft : roomRight)
    const length = estimateTextWidthPx(text, NOTE_SIZE)
    if (toLeft) {
      leftFlagsFrom = Math.min(leftFlagsFrom, x - NOTE_GAP - length)
      left.unshift({ category, x, text, start: x - NOTE_GAP - length, end: x - NOTE_GAP })
    } else {
      right.push({ category, x, text, start: x + NOTE_GAP, end: x + NOTE_GAP + length })
    }
  }
  const placed: PlacedNote[] = []
  for (const flag of [...left, ...right]) {
    const touching = placed.filter(
      (other) => flag.start < other.end + NOTE_GAP * 2 && other.start < flag.end + NOTE_GAP * 2,
    )
    placed.push({ ...flag, lane: Math.max(0, ...touching.map((other) => other.lane + 1)) })
  }
  return placed
}

/** Which neighbours the line of these values comes down from, or goes down to. */
function neighbours(values: readonly (number | null)[], index: number, higher: boolean): { before: boolean; after: boolean } {
  const value = values[index]!
  const reaches = (beside: number | null | undefined) =>
    beside !== null && beside !== undefined && (higher ? beside > value : beside < value)
  return { before: reaches(values[index - 1]), after: reaches(values[index + 1]) }
}

/**
 * The values of the noted categories. With three lines or more, they would stand
 * on each other. Each stands beside its own point, and of two, the greater one
 * stands higher, as its point does.
 */
function appendNotedValues(
  doc: Document,
  svg: SVGElement,
  data: MascChartData,
  place: {
    readonly xOf: (category: number) => number
    readonly yOf: (value: number) => number
    readonly left: number
    /** As low as a value may stand without touching the names under the plot. */
    readonly lowest: number
    /** As high as one may stand without touching the notes over the plot. */
    readonly highest: number
    readonly width: number
  },
): void {
  if (data.series.length > 2) return
  const placed: NotedValue[] = []
  const isFree = (at: NotedValue) =>
    placed.every(
      (other) => Math.abs(other.x - at.x) >= other.half + at.half || Math.abs(other.y - at.y) >= NOTED_VALUE_SIZE,
    )
  data.notes.forEach((note, category) => {
    if (note === null) return
    const points = data.series.flatMap((series) => {
      const value = series.values[category]
      if (value === null || value === undefined) return []
      const text = formatWholeNumber(value, series.decimals[category]!)
      const half = estimateTextWidthPx(text, NOTED_VALUE_SIZE) / 2
      const at = (isAbove: boolean): NotedValue => {
        // A line that runs through this side on one hand leaves the other hand free.
        const line = neighbours(series.values, category, isAbove)
        const shift = line.before === line.after ? 0 : (half + NOTE_GAP) * (line.before ? 1 : -1)
        return {
          text,
          x: Math.min(
            place.width - DRAWING_EDGE - half,
            Math.max(place.left + DRAWING_EDGE + half, place.xOf(category) + shift),
          ),
          y: place.yOf(value) + (isAbove ? -NOTED_VALUE_RISE : NOTED_VALUE_DROP),
          half,
        }
      }
      const around = neighbours(series.values, category, true)
      const inValley =
        (around.before && (around.after || category === series.values.length - 1)) ||
        (around.after && category === 0)
      return [{ value, y: place.yOf(value), above: at(true), below: at(false), inValley }]
    })
    points.sort((one, other) => other.value - one.value)
    const [upper, lower] = points
    if (upper === undefined) return
    const moved = (at: NotedValue, lines: number): NotedValue => ({ ...at, y: at.y + lines * NOTED_VALUE_LINE })
    const fits = (at: NotedValue) => at.y <= place.lowest && at.y >= place.highest
    // Where the values of the rows around it stand, a value moves away by a line or two.
    const over = [0, 1, 2].map((lines) => moved(upper.above, -lines)).filter(fits)
    let ways: NotedValue[][]
    if (lower === undefined) {
      const near = over.slice(0, 1)
      const under = [upper.below].filter(fits)
      const sides = upper.inValley ? [...under, ...near] : [...near, ...under]
      ways = [...sides, ...over.slice(1)].map((at) => [at])
    } else {
      const own = [lower.below, lower.above, moved(lower.below, 1)].filter(
        (at) => fits(at) && at.y - NOTED_VALUE_SIZE > upper.y,
      )
      // Between two points that stand apart there is room for the value of the upper one too.
      const under = lower.y - upper.below.y > NOTED_VALUE_RISE ? [upper.below] : []
      const high = [...over.slice(0, 1), ...under, ...over.slice(1)]
      ways =
        own.length > 0
          ? high.flatMap((one) =>
              own.filter((other) => other.y - one.y >= NOTED_VALUE_SIZE).map((other) => [one, other]),
            )
          : // Two points closer than a letter, on the floor: both values stand over them.
            [0, 1, 2].map((lines) => {
              const low = { ...lower.above, x: upper.above.x, y: upper.above.y - lines * NOTED_VALUE_LINE }
              return [{ ...upper.above, y: low.y - NOTED_VALUE_LINE }, low]
            })
    }
    const taken = (way: readonly NotedValue[]) => way.filter((at) => !isFree(at)).length
    const fewest = Math.min(...ways.map(taken))
    const chosen = ways.find((way) => taken(way) === fewest) ?? []
    for (const { text, x, y } of chosen) {
      svg.appendChild(
        createSvgEl(
          doc,
          'text',
          {
            class: 'masc-chart-noted-value',
            x: x.toFixed(1),
            y: y.toFixed(1),
            'text-anchor': 'middle',
            fill: 'var(--fg-1)',
            ...HALO,
            'font-size': NOTED_VALUE_SIZE,
            'font-weight': 600,
            style: 'font-variant-numeric: tabular-nums;',
          },
          text,
        ),
      )
    }
    placed.push(...chosen)
  })
}

function renderLineChart(doc: Document, svg: SVGElement, data: MascChartData, width: number): number {
  const allVals = collectFiniteValues(data.series)
  const rawMin = Math.min(...allVals)
  const rawMax = Math.max(...allVals)
  const filled = data.kind === 'area'
  // The height of a filled area is read from zero.
  const includeZero = filled || (rawMin >= 0 && rawMax > 0 && rawMin <= rawMax * 0.35)
  const scale = computeNiceScale(rawMin, rawMax, includeZero, 4)
  const tickLabels = formatAxisTicks(scale.ticks, scale.step)
  const maxTickWidthPx = tickLabels.reduce(
    (acc, lbl) => Math.max(acc, estimateTextWidthPx(lbl, 11)),
    0,
  )

  const marginLeft = axisMargin(maxTickWidthPx, width)
  const marginRight = 24
  const marginBottom = 46
  const legendLayout = layoutSeriesLegend(data.series, marginLeft, width - marginRight)
  const plotW = width - marginLeft - marginRight
  const catCount = data.categories.length
  const xOfIndex = (idx: number) =>
    catCount === 1
      ? marginLeft + plotW / 2
      : marginLeft + (idx / (catCount - 1)) * plotW

  const flags = placeNotes(data.notes, xOfIndex, width)
  const lanes = flags.reduce((most, flag) => Math.max(most, flag.lane + 1), 0)
  const roomForValues = data.notes.some((note) => note !== null) ? NOTED_VALUE_RISE + NOTED_VALUE_SIZE : 0
  const aboveNotes = legendLayout.rowCount > 0 ? legendLayout.height + 6 : 18
  const marginTop = aboveNotes + lanes * NOTE_LANE_HEIGHT + roomForValues
  const plotH = legendLayout.rowCount > 0 ? 220 : 212
  const height = marginTop + plotH + marginBottom

  const yOf = (v: number) => marginTop + ((scale.max - v) / (scale.max - scale.min)) * plotH

  appendSeriesLegend(doc, svg, legendLayout, 20)

  appendValueAxis(doc, svg, scale, tickLabels, yOf, marginLeft, width - marginRight)

  const laneBottom = (lane: number) => aboveNotes + (lanes - lane) * NOTE_LANE_HEIGHT
  for (const flag of flags) {
    svg.appendChild(
      createSvgEl(doc, 'line', {
        class: 'masc-chart-note-rule',
        x1: flag.x.toFixed(1),
        y1: laneBottom(flag.lane + 1).toFixed(1),
        x2: flag.x.toFixed(1),
        y2: (marginTop + plotH).toFixed(1),
        stroke: 'var(--fg-3)',
        'stroke-width': 1,
      }),
    )
  }

  appendCategoryNames(doc, svg, () => height - CATEGORY_NAMES_RISE, {
    names: data.categories,
    centerOf: xOfIndex,
    step: plotW / catCount,
    leastStride: catCount > 10 ? Math.ceil(catCount / 8) : 1,
    width,
  })

  for (let s = 0; s < data.series.length; s += 1) {
    const ser = data.series[s]!
    const color = seriesColor(s)
    const segments: Array<Array<{ x: number; y: number }>> = []
    let currentSegment: Array<{ x: number; y: number }> = []

    for (let c = 0; c < catCount; c += 1) {
      const val = ser.values[c]
      if (val === null || val === undefined) {
        if (currentSegment.length > 0) {
          segments.push(currentSegment)
          currentSegment = []
        }
        continue
      }
      currentSegment.push({ x: xOfIndex(c), y: yOf(val) })
    }
    if (currentSegment.length > 0) {
      segments.push(currentSegment)
    }

    for (const seg of segments) {
      if (seg.length < 2) continue
      const d = seg
        .map((pt, idx) => `${idx === 0 ? 'M' : 'L'} ${pt.x.toFixed(1)} ${pt.y.toFixed(1)}`)
        .join(' ')
      if (filled) {
        const zero = yOf(0).toFixed(1)
        svg.appendChild(
          createSvgEl(doc, 'path', {
            d: `${d} L ${seg[seg.length - 1]!.x.toFixed(1)} ${zero} L ${seg[0]!.x.toFixed(1)} ${zero} Z`,
            fill: color,
            'fill-opacity': AREA_OPACITY,
          }),
        )
      }
      svg.appendChild(
        createSvgEl(doc, 'path', {
          d,
          fill: 'none',
          stroke: color,
          'stroke-width': 2.25,
          'stroke-linecap': 'round',
          'stroke-linejoin': 'round',
        }),
      )
    }

    for (let c = 0; c < catCount; c += 1) {
      const val = ser.values[c]
      if (val === null || val === undefined) continue
      const pt = createSvgEl(doc, 'circle', {
        cx: xOfIndex(c).toFixed(1),
        cy: yOf(val).toFixed(1),
        r: 3.75,
        fill: color,
        stroke: 'var(--bg-1)',
        'stroke-width': 1.5,
      })
      appendTitle(doc, pt, `${data.categories[c]!} · ${ser.name}: ${val}`)
      svg.appendChild(pt)
    }
  }

  for (const flag of flags) {
    const el = createSvgEl(
      doc,
      'text',
      {
        class: 'masc-chart-note',
        x: flag.start.toFixed(1),
        y: (laneBottom(flag.lane) - 5).toFixed(1),
        fill: 'var(--fg-1)',
        ...HALO,
        'font-size': NOTE_SIZE,
      },
      flag.text,
    )
    appendTitle(doc, el, `${data.categories[flag.category]!} · ${data.notes[flag.category]!}`)
    svg.appendChild(el)
  }
  appendNotedValues(doc, svg, data, {
    xOf: xOfIndex,
    yOf,
    left: marginLeft,
    lowest: height - CATEGORY_NAMES_RISE - CATEGORY_NAME_SIZE - 3,
    highest: marginTop - NOTED_VALUE_RISE,
    width,
  })

  return height
}

function renderStackedChart(doc: Document, svg: SVGElement, data: MascChartData, width: number): number {
  const totals = data.categories.map((_, c) => sumOfValues(data.series.map((ser) => ser.values[c] ?? null)))
  const scale = computeNiceScale(0, Math.max(...totals), true, 4)
  const tickLabels = formatAxisTicks(scale.ticks, scale.step)
  const maxTickWidthPx = Math.max(...tickLabels.map((label) => estimateTextWidthPx(label, 11)))

  const marginLeft = axisMargin(maxTickWidthPx, width)
  const marginRight = 20
  const marginBottom = 46
  const legendLayout = layoutSeriesLegend(data.series, marginLeft, width - marginRight)
  const marginTop = (legendLayout.rowCount > 0 ? legendLayout.height + 6 : 18) + STACK_LABEL_HEIGHT
  const plotH = 212
  const height = marginTop + plotH + marginBottom
  const plotW = width - marginLeft - marginRight
  const yOf = (v: number) => marginTop + ((scale.max - v) / (scale.max - scale.min)) * plotH

  appendSeriesLegend(doc, svg, legendLayout, 20)
  appendValueAxis(doc, svg, scale, tickLabels, yOf, marginLeft, width - marginRight)

  const catCount = data.categories.length
  const slotW = plotW / catCount
  const barW = Math.max(1, Math.min(56, slotW * 0.68))
  const totalLabels = totals.map((total, c) =>
    formatDataValueNumber(total, Math.max(...data.series.map((ser) => ser.decimals[c]!)), scale.step),
  )
  // Totals stand over every bar or over none, so a bare bar never looks special.
  const totalsFit = totalLabels.every((label) => estimateTextWidthPx(label, 11) + 4 <= slotW)
  const valueLabel = (x: number, y: number, text: string, fill: string) =>
    createSvgEl(
      doc,
      'text',
      {
        x: x.toFixed(1),
        y: y.toFixed(1),
        'text-anchor': 'middle',
        fill,
        'font-size': 11,
        'font-weight': 600,
        style: 'font-variant-numeric: tabular-nums;',
      },
      text,
    )

  for (let c = 0; c < catCount; c += 1) {
    const cat = data.categories[c]!
    const center = marginLeft + slotW * (c + 0.5)
    let below = 0

    for (let s = 0; s < data.series.length; s += 1) {
      const value = data.series[s]!.values[c]
      if (!value) continue
      const bottom = yOf(below) - (below > 0 ? STACK_GAP : 0)
      below += value
      const segmentH = Math.max(1, bottom - yOf(below))
      const rect = createSvgEl(doc, 'rect', {
        x: (center - barW / 2).toFixed(1),
        y: (bottom - segmentH).toFixed(1),
        width: barW.toFixed(1),
        height: segmentH.toFixed(1),
        fill: seriesColor(s),
      })
      appendTitle(doc, rect, `${cat} · ${data.series[s]!.name}: ${value}`)
      svg.appendChild(rect)

      const text = formatDataValueNumber(value, data.series[s]!.decimals[c]!, scale.step)
      if (data.series.length > 1 && segmentH >= STACK_LABEL_HEIGHT && estimateTextWidthPx(text, 11) + 6 <= barW) {
        svg.appendChild(valueLabel(center, bottom - segmentH / 2 + 4, text, 'var(--bg-1)'))
      }
    }

    if (totalsFit) {
      svg.appendChild(valueLabel(center, yOf(below) - 6, totalLabels[c]!, 'var(--fg-1)'))
    }
  }

  appendCategoryNames(doc, svg, () => height - 18, {
    names: data.categories,
    centerOf: (c) => marginLeft + slotW * (c + 0.5),
    step: slotW,
    leastStride: catCount > 12 ? Math.ceil(catCount / 10) : 1,
    width,
  })

  return height
}

/** Rows are the table's rows and columns its columns, so the picture reads like the table. */
function renderHeatmap(doc: Document, svg: SVGElement, data: MascChartData, width: number): number {
  const values = collectFiniteValues(data.series)
  const low = Math.min(...values)
  const high = Math.max(...values)
  const stepOf = (value: number) =>
    high === low
      ? HEAT_STEPS[2]
      : HEAT_STEPS[Math.min(HEAT_STEPS.length - 1, Math.floor(((value - low) / (high - low)) * HEAT_STEPS.length))]!

  const rowLabelPx = Math.max(...data.categories.map((cat) => estimateTextWidthPx(cat, 11.5)))
  const marginLeft = Math.max(width === NARROW ? 32 : 56, Math.min(width === NARROW ? 96 : 170, Math.ceil(rowLabelPx) + 14))
  const rowLabelRoom = marginLeft - 14
  const marginRight = 20
  const marginTop = 58
  const rowH = 30
  const gap = 2
  const cellW = (width - marginLeft - marginRight) / data.series.length
  const height = marginTop + rowH * data.categories.length + 14

  // Key: the steps from the lowest to the highest value.
  const swatch = 18
  const written = Math.max(...data.series.flatMap((ser) => ser.decimals))
  const lowText = formatDataValueNumber(low, written)
  const keyX = marginLeft + Math.ceil(estimateTextWidthPx(lowText, 11)) + 8
  const keyLabel = (x: number, text: string) =>
    createSvgEl(doc, 'text', { x, y: 20, fill: 'var(--fg-2)', 'font-size': 11 }, text)
  svg.appendChild(keyLabel(marginLeft, lowText))
  HEAT_STEPS.forEach((step, i) => {
    svg.appendChild(
      createSvgEl(doc, 'rect', {
        x: keyX + i * (swatch + gap),
        y: 11,
        width: swatch,
        height: 10,
        rx: 2,
        fill: HEAT_COLOR,
        'fill-opacity': step.opacity,
      }),
    )
  })
  svg.appendChild(keyLabel(keyX + HEAT_STEPS.length * (swatch + gap) + 6, formatDataValueNumber(high, written)))

  appendCategoryNames(doc, svg, (lineCount) => marginTop - 8 - (lineCount - 1) * CATEGORY_LINE_STEP, {
    names: data.series.map((ser) => ser.name),
    centerOf: (s) => marginLeft + cellW * (s + 0.5),
    step: cellW,
    leastStride: 1,
    width,
  })

  const rowNames = cutNames(data.categories, 11.5, () => rowLabelRoom)
  for (let c = 0; c < data.categories.length; c += 1) {
    const cat = data.categories[c]!
    const y = marginTop + rowH * c
    const rowLabel = createSvgEl(
      doc,
      'text',
      { x: marginLeft - 8, y: y + rowH / 2 + 4, 'text-anchor': 'end', fill: 'var(--fg-2)', 'font-size': 11.5 },
      rowNames[c]!,
    )
    appendTitle(doc, rowLabel, cat)
    svg.appendChild(rowLabel)

    for (let s = 0; s < data.series.length; s += 1) {
      const value = data.series[s]!.values[c]
      const missing = value === null || value === undefined
      const step = missing ? null : stepOf(value)
      const cell = createSvgEl(doc, 'rect', {
        x: (marginLeft + cellW * s + gap / 2).toFixed(1),
        y: y + gap / 2,
        width: Math.max(1, cellW - gap).toFixed(1),
        height: rowH - gap,
        rx: 3,
        ...(step === null
          ? { fill: 'none', stroke: 'var(--line-1)', 'stroke-dasharray': '3 3' }
          : { fill: HEAT_COLOR, 'fill-opacity': step.opacity }),
      })
      appendTitle(doc, cell, `${cat} · ${data.series[s]!.name}: ${missing ? '값 없음' : value}`)
      svg.appendChild(cell)
      if (missing || step === null) continue

      const text = formatDataValueNumber(value, data.series[s]!.decimals[c]!)
      if (estimateTextWidthPx(text, 11) + 6 > cellW - gap) continue
      svg.appendChild(
        createSvgEl(
          doc,
          'text',
          {
            x: (marginLeft + cellW * (s + 0.5)).toFixed(1),
            y: y + rowH / 2 + 4,
            'text-anchor': 'middle',
            fill: step.text,
            'font-size': 11,
            style: 'font-variant-numeric: tabular-nums;',
          },
          text,
        ),
      )
    }
  }

  return height
}

function renderPieChart(doc: Document, svg: SVGElement, data: MascChartData, width: number): number {
  const ser = data.series[0]!
  const slices: Array<{
    readonly label: string
    readonly value: number
    readonly decimals: number
    readonly color: string
  }> = []
  let total = 0
  for (let i = 0; i < data.categories.length; i += 1) {
    const val = ser.values[i]
    if (val === null || val === undefined) continue
    slices.push({
      label: data.categories[i]!,
      value: val,
      decimals: ser.decimals[i]!,
      color: seriesColor(slices.length),
    })
    total += val
  }

  const rowHeight = 24
  const legendHeight = slices.length * rowHeight
  // A narrow chart puts the names under the ring.
  const legendBelow = width === NARROW
  const height = legendBelow ? 236 + legendHeight : Math.max(236, 40 + legendHeight + 20)
  const cx = legendBelow ? width / 2 : 148
  const cy = legendBelow ? 108 : height / 2
  const outerR = 88
  const innerR = 48

  const positiveSlices = slices.filter((s) => s.value > 0)
  if (positiveSlices.length === 1) {
    const only = positiveSlices[0]!
    const midR = (outerR + innerR) / 2
    const ring = createSvgEl(doc, 'circle', {
      cx,
      cy,
      r: midR,
      fill: 'none',
      stroke: only.color,
      'stroke-width': outerR - innerR,
    })
    appendTitle(doc, ring, `${only.label}: ${only.value} (100.0%)`)
    svg.appendChild(ring)
  } else {
    let startAngle = -Math.PI / 2
    for (const slice of positiveSlices) {
      const fraction = slice.value / total
      const sweep = fraction * Math.PI * 2
      const endAngle = startAngle + sweep
      const largeArc = sweep > Math.PI ? 1 : 0

      const ox1 = cx + outerR * Math.cos(startAngle)
      const oy1 = cy + outerR * Math.sin(startAngle)
      const ox2 = cx + outerR * Math.cos(endAngle)
      const oy2 = cy + outerR * Math.sin(endAngle)
      const ix1 = cx + innerR * Math.cos(endAngle)
      const iy1 = cy + innerR * Math.sin(endAngle)
      const ix2 = cx + innerR * Math.cos(startAngle)
      const iy2 = cy + innerR * Math.sin(startAngle)

      const d = [
        `M ${ox1.toFixed(2)} ${oy1.toFixed(2)}`,
        `A ${outerR} ${outerR} 0 ${largeArc} 1 ${ox2.toFixed(2)} ${oy2.toFixed(2)}`,
        `L ${ix1.toFixed(2)} ${iy1.toFixed(2)}`,
        `A ${innerR} ${innerR} 0 ${largeArc} 0 ${ix2.toFixed(2)} ${iy2.toFixed(2)}`,
        'Z',
      ].join(' ')

      const path = createSvgEl(doc, 'path', {
        d,
        fill: slice.color,
        stroke: 'var(--bg-1)',
        'stroke-width': 1.5,
      })
      appendTitle(doc, path, `${slice.label}: ${slice.value} (${(fraction * 100).toFixed(1)}%)`)
      svg.appendChild(path)
      startAngle = endAngle
    }
  }

  // Center total readout
  svg.appendChild(
    createSvgEl(
      doc,
      'text',
      {
        x: cx,
        y: cy - 6,
        'text-anchor': 'middle',
        fill: 'var(--fg-3)',
        'font-size': 10.5,
        'font-weight': 600,
      },
      '합계',
    ),
  )
  svg.appendChild(
    createSvgEl(
      doc,
      'text',
      {
        x: cx,
        y: cy + 14,
        'text-anchor': 'middle',
        fill: 'var(--fg-1)',
        'font-size': 16,
        'font-weight': 700,
        style: 'font-variant-numeric: tabular-nums;',
      },
      formatDataValueNumber(total, Math.max(...ser.decimals)),
    ),
  )

  const legendX = legendBelow ? 12 : 278
  const legendStartY = legendBelow ? 236 : Math.max(24, (height - legendHeight) / 2 + 12)
  const legendEnd = legendBelow ? width - 12 : 620
  const shares = slices.map(({ value, decimals }) => {
    const pct = total > 0 ? ((value / total) * 100).toFixed(1) : '0.0'
    return `${formatDataValueNumber(value, decimals)} (${pct}%)`
  })
  const sliceNames = cutNames(
    slices.map(({ label }) => label),
    12,
    (i) => legendEnd - estimateTextWidthPx(shares[i]!, 11.5) - 10 - (legendX + 18),
  )
  for (let i = 0; i < slices.length; i += 1) {
    const slice = slices[i]!
    const y = legendStartY + i * rowHeight

    svg.appendChild(
      createSvgEl(doc, 'rect', {
        x: legendX,
        y: y - 9,
        width: 10,
        height: 10,
        rx: 2,
        fill: slice.color,
      }),
    )
    const nameEl = createSvgEl(
      doc,
      'text',
      {
        x: legendX + 18,
        y,
        fill: 'var(--fg-1)',
        'font-size': 12,
      },
      sliceNames[i]!,
    )
    appendTitle(doc, nameEl, slice.label)
    svg.appendChild(nameEl)

    svg.appendChild(
      createSvgEl(
        doc,
        'text',
        {
          x: legendEnd,
          y,
          'text-anchor': 'end',
          fill: 'var(--fg-2)',
          'font-size': 11.5,
          style: 'font-variant-numeric: tabular-nums;',
        },
        shares[i]!,
      ),
    )
  }

  return height
}

/** What a screen reader hears of the notes, which are on the drawing and not in the table. */
function spokenNotes(data: MascChartData): readonly string[] {
  if (data.kind !== 'line' && data.kind !== 'area') return []
  return data.notes.flatMap((note, category) => (note ? [`${data.categories[category]!}: ${note}`] : []))
}

function buildMascChartSvg(doc: Document, data: MascChartData, caption: string, width: number): SVGElement {
  const svg = createSvgEl(doc, 'svg', {
    class: 'masc-chart-svg',
    [width === NARROW ? 'data-masc-chart-narrow' : 'data-masc-chart-preview']: data.kind,
    role: 'img',
    'aria-label': [caption || '차트', ...spokenNotes(data)].join('. '),
  })

  let height = 280
  switch (data.kind) {
    case 'column':
      height = renderColumnChart(doc, svg, data, width)
      break
    case 'stacked':
      height = renderStackedChart(doc, svg, data, width)
      break
    case 'bar':
      height = renderBarChart(doc, svg, data, width)
      break
    case 'line':
    case 'area':
      height = renderLineChart(doc, svg, data, width)
      break
    case 'pie':
      height = renderPieChart(doc, svg, data, width)
      break
    case 'heatmap':
      height = renderHeatmap(doc, svg, data, width)
      break
  }

  svg.setAttribute('viewBox', `0 0 ${width} ${height}`)
  return svg
}

export function enhanceMascChartFigures(doc: Document): void {
  const figures = doc.querySelectorAll('figure[data-masc-chart]')
  for (const figure of figures) {
    if (figure.querySelector('[data-masc-chart-preview], svg')) continue
    const kind = parseMascChartKind(figure.getAttribute('data-masc-chart'))
    if (kind === null) continue

    const table = figure.querySelector('table')
    if (!table) continue

    const parsedData = parseMascChartTable(table, kind)
    if (!parsedData) continue

    const figcaption = Array.from(figure.children).find(
      (child) => child.tagName.toUpperCase() === 'FIGCAPTION',
    )
    const captionText = figcaption?.textContent?.trim() || '차트'

    const wrap = doc.createElement('div')
    wrap.setAttribute('class', 'masc-chart-wrap')
    for (const width of [WIDE, NARROW]) {
      wrap.appendChild(buildMascChartSvg(doc, parsedData, captionText, width))
    }

    if (figcaption && figcaption.parentNode === figure) {
      figcaption.after(wrap)
    } else {
      figure.insertBefore(wrap, figure.firstChild)
    }

    if (table.parentElement?.tagName.toUpperCase() !== 'DETAILS') {
      const details = doc.createElement('details')
      details.setAttribute('class', 'masc-chart-data')
      const summary = doc.createElement('summary')
      summary.textContent = '원본 데이터 표'
      details.appendChild(summary)
      table.replaceWith(details)
      details.appendChild(table)
    }
  }
}

