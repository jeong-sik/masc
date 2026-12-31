/** Print geometry and card hit areas. The ink is a measurement of the same
 * half hours as the rack. The rest of the flows have a line in the ledger. */
import type { Layout, Region, Terminal, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { byWork, hold } from '../kit/places'
import type { Box } from '../look'
import { DAY_SLOTS, isPresent, type FlowScene, type SceneFlow } from '../scene'

export interface Band {
  readonly flow: SceneFlow
  readonly legend: Box
  /** One band per reported interval. Null means no observation. */
  readonly columns: readonly (Box | null)[]
}

export interface Page extends Layout {
  readonly mast: Box
  readonly chart: Box
  readonly endpoints: Box
  readonly bands: readonly Band[]
  readonly terminals: readonly Terminal[]
  readonly photos: ReadonlySet<string>
  readonly ledger: Box
  readonly directory: Box
  readonly faces: Box
  readonly active: readonly string[]
  readonly quotes: ReadonlySet<string>
}

const PAD = 14, HEAD = 28, RULE = 4, ROW = 30
/** Those with nothing to do stand apart, each over a name. */
const FACE = { width: 92, height: 66 } as const
/** The day is the lead of the front page. It keeps this height, and the rest goes on below the fold. */
const CHART = 330
const PHOTO_COLUMNS = 3, FRONT_PAGE = 6

/** The left margin is always the click target. Within the graph each slot
 * is drawn at its own recorded thickness, with one scale for all flows.
 * Never extend one sample into an unread or quiet interval. */
export function bandsOf(flows: readonly SceneFlow[], chart: Box, left: number): readonly Band[] {
  const levels = flows.map(f => Array.from({ length: DAY_SLOTS }, (_, i) => f.day?.[i] ?? null))
  const peaks = levels.map(day => Math.max(0, ...day.map(n => n ?? 0)))
  const sum = peaks.reduce((a, b) => a + b, 0)
  const line = Math.min(ROW, chart.height / Math.max(1, flows.length))
  const extra = chart.height - flows.length * line
  const x = chart.x, w = chart.width / DAY_SLOTS
  const height = (i: number) => line + extra * (sum === 0 ? 1 / flows.length : (peaks[i] ?? 0) / sum)
  let y = chart.y
  return flows.map((flow, i) => {
    const h = height(i)
    const legend = rect(left, y, x - left, h)
    const columns = (levels[i] ?? []).map((n, index) => {
      if (n === null) return null
      const thick = sum === 0 ? 0 : n * extra / sum
      return rect(x + index * w, y + (h - thick) / 2, w, thick)
    })
    y += h
    return { flow, legend, columns }
  })
}

const order = (a: SceneFlow, b: SceneFlow) =>
  (b.delivered ?? -1) - (a.delivered ?? -1) || a.id.localeCompare(b.id)

function table(box: Box, count: number, across: number, index: number): Box {
  const rows = Math.ceil(count / across), width = box.width / across
  return rect(box.x + Math.floor(index / rows) * width, box.y + HEAD + index % rows * ROW, width, ROW)
}

export function pageOf(s: FlowScene, view: View, previous: Page | null = null): Page {
  const { width, height } = view, span = width - 2 * PAD
  const regions: Region[] = []
  const asks = s.asks ?? [], flows = s.flows ?? []
  const lead = asks[0]
  const titleH = lead ? Math.round(Math.min(158, width / 10)) : 84
  const mast = rect(PAD, PAD, span, titleH)
  if (lead) regions.push({ kind: 'ask', ask: lead, ...rect(PAD, PAD, span - 110, titleH) })
  const columns = Math.max(1, Math.floor(span / 498)), rest = asks.slice(1)
  for (const [i, ask] of rest.entries()) {
    const row = Math.floor(i / columns), across = Math.min(columns, rest.length - row * columns)
    regions.push({ kind: 'ask', ask, ...rect(PAD + i % columns * span / across, PAD + titleH + row * 36, span / across, 36) })
  }
  const section = PAD + titleH + Math.ceil(rest.length / columns) * 36 + RULE + HEAD
  const printed = s.keepers.filter(k => k.backlog !== null && k.backlog > 0).sort(byWork).slice(0, PHOTO_COLUMNS)
  const photos = new Set(printed.map(k => k.name))
  const working = s.keepers.filter(k => isPresent(k) && !photos.has(k.name))
  const seats = hold(previous?.active ?? [], working.map(k => k.name))
  const active = seats.filter((name): name is string => name !== null)
  const waiting = s.keepers.filter(k => !isPresent(k))
  const front = flows.filter(f => f.on && f.day !== null && f.delivered !== null && f.delivered > 0).sort(order).slice(0, FRONT_PAGE)
  const others = flows.filter(f => !front.includes(f))
  const flowCols = others.length === 0 ? 0 : Math.min(Math.ceil(others.length / 8), Math.max(1, Math.floor(span / 580)))
  const onFlow = flowCols * Math.min(218, span * 0.2)
  const onPeople = span - onFlow
  const cols = Math.max(1, Math.min(Math.ceil(active.length / 8), Math.floor(onPeople / 292)))
  const tableRows = Math.max(Math.ceil(others.length / Math.max(1, flowCols)), Math.ceil(active.length / cols))
  const across = Math.max(1, Math.floor(span / FACE.width))
  // Reserve the first row while people are active. The first person to
  // finish can return to it without moving every article above the fold.
  const footer = Math.max(s.keepers.length ? 1 : 0, Math.ceil(waiting.length / across)) * FACE.height
  const lines = tableRows === 0 ? 0 : HEAD + tableRows * ROW
  const chartH = Math.max(CHART, height - PAD - section - lines - Math.min(footer, FACE.height) - HEAD)
  const aside = printed.length > 0 ? Math.round(span * 0.215) : 0
  const legend = Math.round((span - aside) * 0.275)
  const names = Math.min(182, span * 0.13)
  const chart = rect(PAD + legend, section, span - aside - legend - names, chartH)
  const endpoints = rect(chart.x + chart.width, section, names, chartH)
  const bands = bandsOf(front, chart, PAD)
  const terminals = bands.flatMap(({ flow, legend: at }) => {
    const end = flow.receivers[0]?.end
    if (!end || flow.receivers.length !== 1 || end.kind !== 'keeper') return []
    return [{ flow, end: end.key, ...rect(endpoints.x + endpoints.width - 28, at.y + (at.height - 24) / 2, 24, 24) }]
  })
  for (const band of bands) regions.push({ kind: 'flow', flow: band.flow,
    ...rect(PAD, band.legend.y, span - aside, band.legend.height) })
  const photoH = chartH / Math.max(1, printed.length)
  for (const [i, keeper] of printed.entries()) {
    regions.push({ kind: 'keeper', keeper, ...rect(width - PAD - aside, chart.y + i * photoH, aside, photoH) })
  }
  const bottom = chart.y + chart.height + HEAD
  const ledger = rect(PAD, bottom, onFlow, lines)
  const directory = rect(PAD + onFlow, bottom, onPeople, lines)
  for (const [i, flow] of others.entries()) {
    regions.push({ kind: 'flow', flow, ...table(ledger, others.length, flowCols, i) })
  }
  const byName = new Map(working.map(k => [k.name, k]))
  const quotes = new Set<string>()
  for (const [i, name] of active.entries()) {
    const keeper = byName.get(name)
    if (!keeper) continue
    const box = table(directory, active.length, cols, i)
    if (keeper.activity === 'turning' && keeper.tail && box.width > 428) quotes.add(name)
    regions.push({ kind: 'keeper', keeper, ...box })
  }
  const faces = rect(PAD, bottom + lines, span, footer)
  const pitch = span / across
  for (const [i, keeper] of waiting.entries()) {
    regions.push({ kind: 'keeper', keeper, ...rect(PAD + i % across * pitch, faces.y + Math.floor(i / across) * FACE.height, pitch, FACE.height) })
  }
  return { regions, mast, chart, endpoints, bands, terminals, photos, ledger, directory, active, faces, quotes,
    height: Math.max(height, faces.y + faces.height + PAD) }
}
