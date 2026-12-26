/** The moons of a hall: how large, how high, and where the words of each stand. */

import { amount, fitLines, type FittedLines, type Measure } from '../kit/words'
import type { SceneFlow } from '../scene'
import { busiestOf, HORNED, radiusOf } from './arches'
import { fontAt } from './fonts'
import type { Hall } from './hall'
import { sourceOf } from './people'

export interface Moon {
  readonly flow: SceneFlow
  readonly x: number
  readonly y: number
  readonly r: number
  /** `vault` hangs upstairs and bleeds. The others are those of the crypt. */
  readonly as: 'vault' | 'named' | 'listed' | 'bead'
  /** Null for a flow that brought nothing, and for one whose count nobody knows: `unknown` tells them apart. */
  readonly number: { readonly text: string; readonly size: number; readonly y: number } | null
  readonly unknown: boolean
  readonly name: (FittedLines & { readonly inside: boolean; readonly x: number; readonly top: number; readonly align: 'middle' | 'left' }) | null
  readonly source: { readonly text: string; readonly y: number; readonly size: number } | null
}

/** The disc inside the ring that shows the day. */
export const coreOf = (r: number): number => r * (r > 100 ? 0.69 : r > 60 ? 0.75 : 0.8)

const LINE = 1.14
const COUNT_W = 200

export function moonsOf(hall: Hall, flows: readonly SceneFlow[], measure: Measure): readonly Moon[] {
  const { lines, vault, crypt } = hall, known = new Map(flows.map((f) => [f.id, f])), hanging = new Set(vault.moons.map((m) => m.flow)), busiest = busiestOf(flows.filter((f) => hanging.has(f.id)))
  const numberIn = (flow: SceneFlow, room: number, from: number): { text: string; size: number } | null => {
    if (flow.delivered === null || flow.delivered === 0) return null
    const text = amount(flow.delivered)
    return { text, size: Math.min(from, Math.floor(from * room / measure(text, fontAt('number')(from)))) }
  }
  const floorOfVault = lines.gallery === null ? lines.lip * 0.62 : lines.gallery - 58 * lines.s

  const hung = vault.moons.flatMap(({ flow: id, x }) => { const flow = known.get(id); return flow === undefined ? [] : [{ x, r: radiusOf(flow, vault.r, busiest) }] }).sort((a, b) => a.x - b.x)
  const low = lines.band === 6 ? Math.min(70, Math.max(0, floorOfVault - 90) * 0.24) : 0, smalls = hung.filter((m) => m.r < HORNED), steps = floorOfVault - lines.band - low > 150
  const levelOf = (at: { readonly x: number; readonly r: number }) => at.r >= HORNED || !steps ? 0 : smalls.indexOf(at) % 2
  /** How wide words over this moon may be, so that they touch no moon, no wax and no words beside them. */
  const roomOver = (x: number): number => {
    const i = hung.findIndex((m) => m.x === x), own = hung[i], level = own === undefined ? 0 : levelOf(own)
    const half = [-2, -1, 1, 2].map((by) => {
      const other = hung[i + by]
      if (other === undefined) return Infinity
      const apart = Math.abs(other.x - x), beside = levelOf(other) === level
      return Math.abs(by) === 2 ? (beside ? apart / 2 - 3 : Infinity) : other.r >= HORNED ? Math.max(apart / 2 - 3, apart - other.r * 1.24 - 4) : beside ? apart / 2 - 3 : level === 1 ? apart - other.r - 5 : apart - 8
    })
    return 2 * Math.max(22, Math.min(74, x - 5, hall.width - 5 - x, ...half))
  }

  const up = vault.moons.flatMap(({ flow: id, x, room }): Moon[] => {
    const flow = known.get(id)
    if (flow === undefined) return []
    const r = radiusOf(flow, vault.r, busiest), core = coreOf(r), unknown = flow.delivered === null
    const arch = vault.arches.find((a) => a.flows.includes(id)), titled = arch?.title !== null && hallHasTitles(hall) ? 26 : 0
    const sky = lines.band === 6 && x + Math.max(r * 1.24, 50) > hall.width - COUNT_W ? 174 * lines.s : lines.band + low
    if (r >= HORNED) {
      const large = r >= 90, held = r >= 52 ? fitLines(flow.name, core * (large ? 1.62 : 1.46), { from: large ? r * 0.19 : Math.max(12.5, r * 0.2), to: large ? 14 : 12.5 }, 2, fontAt('korean'), measure) : null
      const whole = held !== null && (large || !held.lines.some((line) => line.endsWith('…')))
      const above = whole ? null : fitLines(flow.name, Math.max(r * 2, Math.min(room + 30, roomOver(x))), { from: 17, to: 13 }, 2, fontAt('korean'), measure)
      const head = above === null ? 0 : above.lines.length * above.size * LINE + 2
      const y = id === vault.main ? Math.max(r * 1.05 + 8, lines.band > 6 ? 157 * lines.s : r * 1.05 + 14 + head + low * 0.6) : Math.min(sky + titled + head + r * 1.05 + 5, Math.max(floorOfVault - r - 2, sky + head + r))
      const number = numberIn(flow, core * 1.72, whole ? r * (large ? 0.56 : 0.6) : r * 0.78)
      const nameTop = whole ? y + (held.lines.length > 1 ? r * 0.08 : r * 0.15) : y - r * 1.04 - head
      const from = large && whole ? sourceOf(flow)?.title ?? null : null, sourceSize = Math.max(12.5, r * 0.125)
      return [{
        flow, x, y, r, as: 'vault', unknown,
        number: number === null ? null : { ...number, y: whole ? y - r * (held.lines.length > 1 ? 0.2 : 0.14) : y },
        name: { ...(whole ? held : above ?? { size: 13, lines: [] }), inside: whole, x, top: nameTop, align: 'middle' },
        source: from === null || measure(from, fontAt('small')(sourceSize)) > core * 1.3 ? null : { text: from, y: y - core * 0.72, size: sourceSize },
      }]
    }
    const held = fitLines(flow.name, roomOver(x), { from: 14.5, to: 12.5 }, 2, fontAt('small'), measure), head = held.lines.length * held.size * LINE
    const highest = sky + titled + head + r + 6, deepest = Math.max(highest, floorOfVault - r - 6)
    const own = hung.find((m) => m.x === x), y = Math.min(deepest, highest + (own === undefined ? 0 : levelOf(own)) * Math.max(44, 2 * r + 18))
    const number = numberIn(flow, r * 1.75, Math.max(14, r * 0.95))
    return [{ flow, x, y, r, as: 'vault', unknown, number: number === null ? null : { ...number, size: Math.max(12, number.size), y }, name: { ...held, inside: false, x, top: y - r - 5 - head, align: 'middle' }, source: null }]
  })

  const down = (crypt?.moons ?? []).flatMap(({ flow: id, x, y, w, as }): Moon[] => {
    const flow = known.get(id)
    if (flow === undefined) return []
    const unknown = flow.delivered === null
    if (as === 'named') {
      const held = fitLines(flow.name, w - 2, { from: 13, to: 12 }, 2, fontAt('small'), measure), number = numberIn(flow, 24, 16)
      return [{ flow, x, y, r: 14.5, as, unknown, number: number === null ? null : { ...number, size: Math.max(12, number.size), y }, name: { ...held, inside: false, x, top: y + 23, align: 'middle' }, source: null }]
    }
    const r = as === 'bead' ? 11 : 7
    return [{ flow, x: as === 'bead' ? x : x + 7, y, r, as, unknown, number: null, name: as === 'bead' ? null : { ...fitLines(flow.name, w - 20, { from: 13, to: 12 }, 1, fontAt('small'), measure), inside: false, x: x + 20, top: y - 7.5, align: 'left' }, source: null }]
  })
  return [...up, ...down]
}

/** The name of a module over an arch needs a high hall. */
export const hallHasTitles = ({ lines }: Hall): boolean => lines.gallery !== null && lines.gallery - lines.band > 240
