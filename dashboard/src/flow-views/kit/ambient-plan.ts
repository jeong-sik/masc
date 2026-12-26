/** Questions and flows share the left margin. The roster has its own columns
 * so a new question never shuffles the people under a reader's hand. */
import type { Box } from '../look'
import type { FlowScene } from '../scene'
import type { Layout, Region, View } from './canvas'
import { rect } from './canvas-words'
import { notices } from './rail'

export interface Spacing {
  readonly column: number
  readonly row: number
}

export interface Spread extends Layout {
  readonly landscape: Box
  readonly questions: Box
  readonly flows: Box
  readonly roster: Box
}

/** Distribute spare pixels between complete rows so the first view never
 * ends mid-name. A list below the fold keeps its natural line height. */
function rowHeight(room: number, minimum: number) {
  const count = Math.floor(room / minimum)
  return count > 0 ? room / count : minimum
}

export function spreadOf(scene: FlowScene, view: View, spacing: Spacing): Spread {
  const { width, height } = view
  const margin = Math.round(width * 0.052)
  const divider = Math.round(width * 0.414)
  const left = divider - 2 * margin
  const right = width - divider - margin
  const title = 32
  const sky = Math.max(186, Math.min(304, Math.round(height * 0.32)))
  const row = Math.max(64, Math.min(84, Math.floor((sky - title - 30) / 2)))
  const band = notices(scene.asks, rect(margin, 0, left, row), left, 0)
  const top = Math.max(14, Math.round((sky - title - band.height) / 2))
  const questions = rect(margin, top, left, title)
  const regions: Region[] = band.regions.map(r => ({ ...r, y: r.y + top + title }))
  const flows = rect(margin, Math.max(sky, top + title + band.height + 12), left, title)
  const roster = rect(divider, sky, right, title)
  const gap = 14
  const step = rowHeight(height - flows.y - title - gap, 60)
  for (const [i, flow] of (scene.flows ?? []).entries()) {
    regions.push({ kind: 'flow', flow, ...rect(margin, flows.y + title + gap + i * step, left, step) })
  }
  const across = Math.max(1, Math.floor(right / spacing.column))
  const pitch = right / across
  const stride = rowHeight(height - roster.y - title - gap, spacing.row)
  for (const [i, keeper] of scene.keepers.entries()) {
    regions.push({ kind: 'keeper', keeper, ...rect(
      divider + i % across * pitch, roster.y + title + gap + Math.floor(i / across) * stride,
      pitch, stride,
    ) })
  }
  const bottom = regions.reduce((y, r) => Math.max(y, r.y + r.height), flows.y + title)
  return { height: Math.max(height, bottom + 30), regions, questions, flows, roster,
    landscape: rect(divider, 0, width - divider, sky) }
}
