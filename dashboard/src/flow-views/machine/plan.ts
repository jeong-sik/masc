/** The whole machine as places: what stands where, what lies under a point, and what box a thing has. */

import type { Grip, Ground } from '../kit/hand'
import { askOnPile, placeOnPile } from '../kit/pile'
import type { Measure } from '../kit/words'
import type { Box, StageSize, Thing } from '../look'
import type { FlowScene } from '../scene'
import { boardOf, type Board, type HeldBoard } from './board'
import { awayFrom, cablesOf, thicknessFor, trunkPath, type Cables, type Lead, type Point } from './cables'
import { paperOf, type Paper } from './paper'
import { rackOf, type HeldRack, type Rack } from './rack'
import { DOT, GLASS_EDGE, candleSlots, type Seats } from './display'
import { clamp, within, type Rect } from './type'

export interface Held { readonly room: string; readonly board: HeldBoard; readonly rack: HeldRack }

export interface Plan {
  readonly width: number
  readonly height: number
  readonly paper: Paper
  readonly display: Rect
  readonly glass: Rect
  readonly rack: Rack
  readonly boardBody: Rect
  readonly board: Board
  /** Null where the desk between the two panels has no room for it. */
  readonly clock: { readonly x: number; readonly y: number; readonly size: number } | null
  readonly cables: Cables
  /** The trunk of each cable at rest. */
  readonly paths: readonly (readonly Point[])[]
}

const BORDER = 11
/** What a panel has around its modules or keys. The clock may lean over that and no further. */
const RIM = 10

export function planOf(scene: FlowScene, { width, height }: Pick<StageSize, 'width' | 'height'>, unix: number, before: Held | null, steady: boolean, fresh: ReadonlySet<string>, measure: Measure): { readonly plan: Plan; readonly held: Held } {
  const side = clamp(12, width * 0.012, 24), top = clamp(10, height * 0.018, 18), gap = clamp(11, height * 0.0165, 18), foot = clamp(12, height * 0.018, 20)
  const strip = clamp(134, height * 0.171, 200), body = top + strip + gap, tall = height - body - foot
  const rackBox: Rect = { x: side, y: body, w: clamp(380, width * 0.307, 660), h: tall }
  const boardW = clamp(620, width * 0.49, 1180), boardBody: Rect = { x: width - side - boardW, y: body, w: boardW, h: tall }
  const asks = scene.asks ?? [], paper = paperOf(asks, { x: side, y: top, w: boardBody.x - side - 22, h: strip - 4 }, measure)
  const left = asks.length === 0 ? paper.body.x + paper.body.w + 16 : boardBody.x
  const display: Rect = { x: left, y: top, w: width - side - left, h: strip - 4 }
  // The glass holds whole dots.
  const across = Math.floor((display.w - 2 * BORDER - 2 * GLASS_EDGE) / DOT) * DOT, down = Math.floor((display.h - 2 * BORDER - 2 * GLASS_EDGE + 2) / DOT) * DOT
  const glass: Rect = { x: display.x + (display.w - across) / 2, y: display.y + (display.h - down) / 2 - 1, w: across, h: down }

  const room = `${width}x${height}`, held = before?.room === room ? before : null
  const { rack, held: rackHeld } = rackOf(scene.flows, rackBox, unix, held?.rack ?? null, steady)
  const flows = rack.modules.map((m) => m.flow), thick = thicknessFor(scene, width)
  const region: Rect = { x: boardBody.x + 12, y: boardBody.y + 9, w: boardBody.w - 24, h: boardBody.h - 18 }
  const { board, held: boardHeld } = boardOf(scene, flows, region, unix, held?.board ?? null, thick, steady)

  const desk = boardBody.x - rackBox.x - rackBox.w, size = clamp(120, Math.min(desk * 0.64, tall * 0.32), 240)
  const clock = desk < size - 2 * RIM ? null : { x: rackBox.x + rackBox.w + desk / 2 + 2, y: body + size / 2 + 8, size }
  const cables = cablesOf(scene, rack, board, boardBody.x, height - 12, clock === null ? body + 8 : clock.y + size / 2 + 16, fresh, thick, measure)
  return {
    plan: { width, height, paper, display, glass, rack, boardBody, board, clock, cables, paths: cables.trunks.map((t) => trunkPath(t, cables.floor)) },
    held: { room, board: boardHeld, rack: rackHeld },
  }
}

export function keeperAt(plan: Plan, x: number, y: number): string | null {
  // A neighbouring key's padding must never steal a point on the painted key.
  const exact = plan.board.cells.find(c => within(c, x, y)) ?? plan.board.studs.find(s => within(s, x, y))
  if (exact !== undefined) return exact.keeper
  const cell = plan.board.cells.find((c) => within({ x: c.x - 3, y: c.y - 3, w: c.w + 6, h: c.h + 6 }, x, y))
  if (cell !== undefined) return cell.keeper
  return plan.board.studs.find((s) => within({ x: s.x - 2, y: s.y - 2, w: s.w + 4, h: s.h + 3 }, x, y))?.keeper ?? null
}

const PLUG_REACH = 5
/** Nothing a hand presses is smaller than this, whatever it looks like. */
const LEAST_REACH = 26
const widened = ({ x, y, w, h }: Rect, least: number): Rect => { const wide = Math.max(w + 6, least), high = Math.max(h + 6, least); return { x: x + (w - wide) / 2, y: y + (h - high) / 2, w: wide, h: high } }

/** Prefer a visible plug or tag over any neighbouring plug's extra reach. */
function plugAt(plan: Plan, x: number, y: number): Lead | null {
  let nearest: Lead | null = null, distance = Infinity
  for (const trunk of plan.cables.trunks) {
    if (trunk.laying) continue
    for (const lead of trunk.leads) {
      const d = Math.hypot(lead.x - x, lead.y - y)
      if (d <= lead.r || (lead.tag !== null && within(lead.tag, x, y))) return lead
      if (d < distance && d <= Math.min(12, lead.r + PLUG_REACH)) {
        nearest = lead
        distance = d
      }
    }
  }
  return nearest
}

function flowAt(plan: Plan, x: number, y: number): string | null {
  const module = plan.rack.modules.find((m) => within({ x: m.x - 2, y: m.y - 2, w: m.w + 4, h: m.h + 5 }, x, y))
  if (module !== undefined) return module.flow.id
  let best: string | null = null, near = 9
  plan.cables.trunks.forEach((trunk, i) => {
    if (trunk.quiet) return
    const away = awayFrom(plan.paths[i] ?? [], x, y) - trunk.w / 2
    if (away < near && x > plan.rack.x + plan.rack.w && x < plan.boardBody.x) { near = away; best = trunk.flow }
  })
  return best
}

export function groundOf(plan: Plan, scene: FlowScene, seats: Seats): Ground {
  const askAt = (x: number, y: number): Thing | null => {
    const { slips, more, body } = plan.paper
    const id = slips.find((s) => within(s, x, y))?.ask.id ?? (more === null ? null : askOnPile(more, x, y)) ?? (within(body, x, y) ? slips[0]?.ask.id ?? null : null)
    return id === null ? null : { kind: 'ask', id }
  }
  const open = new Set(scene.flows?.filter((f) => f.canChange).map((f) => f.id))
  const leverAt = (x: number, y: number) => plan.rack.modules.find(({ lever }) => within(widened(lever, LEAST_REACH), x, y))
  const grip = (x: number, y: number): Grip | null => {
    const plug = plugAt(plan, x, y)
    if (plug !== null && plug.end !== '' && open.has(plug.flow)) return { kind: 'end', flow: plug.flow, end: plug.end }
    const module = plan.rack.modules.find((m) => within(m, x, y))
    return module === undefined || !module.flow.canChange || leverAt(x, y) !== undefined ? null : { kind: 'flow', id: module.flow.id }
  }
  return {
    thingAt(x, y) {
      const ask = askAt(x, y)
      if (ask !== null) return ask
      const plug = plugAt(plan, x, y)
      if (plug !== null) return { kind: 'flow', id: plug.flow }
      const keeper = keeperAt(plan, x, y) ?? (within(plan.glass, x, y) ? candleSlots(plan.glass, seats).find((c) => within(c, x, y))?.keeper ?? null : null)
      if (keeper !== null) return { kind: 'keeper', id: keeper }
      const flow = flowAt(plan, x, y)
      return flow === null ? null : { kind: 'flow', id: flow }
    },
    gripAt: grip,
    keeperAt: (x, y) => keeperAt(plan, x, y),
    switchAt(x, y) {
      const module = leverAt(x, y)
      return module === undefined || !module.flow.canChange ? null : { id: module.flow.id, on: !module.flow.on }
    },
    keepers: scene.keepers.map((k) => k.name),
  }
}

export function boxOf(plan: Plan, thing: Thing): Box | null {
  const { more } = plan.paper, piled = thing.kind === 'ask' && more !== null ? placeOnPile(more, thing.id) : null
  if (piled !== null) return piled
  const found: Rect | undefined = thing.kind === 'ask' ? plan.paper.slips.find((s) => s.ask.id === thing.id)
    : thing.kind === 'flow' ? plan.rack.modules.find((m) => m.flow.id === thing.id)
      : plan.board.cells.find((c) => c.keeper === thing.id) ?? plan.board.studs.find((s) => s.keeper === thing.id)
  return found === undefined ? null : { x: found.x, y: found.y, width: found.w, height: found.h }
}
