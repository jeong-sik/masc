import type { View } from './canvas'
import { rect } from './canvas-words'
import { notices } from './rail'
import type { SceneAsk } from '../scene'

/** Fit notices at the foot of a single sheet. On a scrolling sheet they
 * precede the picture so the first question never starts below the fold. */
export function withDrawers<T extends { readonly bottom: number }>(
  view: View, asks: readonly SceneAsk[] | null, from: number,
  draw: (start: number, height: number) => T, size: number, width: number, space: number,
) {
  const band = notices(asks, rect(space, 0, view.width - 2 * space, size), width, space)
  const occupied = band.height > 0 ? band.height + space : 0
  const height = Math.max(0, view.height - from - occupied)
  let content = draw(from, height)
  const above = occupied > 0 && content.bottom > from + height
  if (above) content = draw(from + occupied, height)
  const y = above ? from : view.height - occupied
  const drawers = band.regions.map(r => ({ ...r, y: y + r.y }))
  return { content, drawers, height: Math.max(view.height, content.bottom) }
}
