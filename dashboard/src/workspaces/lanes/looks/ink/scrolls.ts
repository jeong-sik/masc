/** Questions hang from the top as scrolls. The oldest are open, the others wait rolled up beside them. */

import type { SceneAsk } from '../scene'
import type { Area } from './easel'
import type { Room } from './ridge'

export interface Scroll { readonly ask: SceneAsk; readonly open: boolean; readonly area: Area; readonly seal: Area | null }

const MOST_OPEN = 2
const ROLLED = 30

export function scrollsOf(asks: readonly SceneAsk[], room: Room, textHeight: (ask: SceneAsk, width: number) => number): readonly Scroll[] {
  const { w: W, k } = room, scrolls: Scroll[] = [], open = asks.slice(0, MOST_OPEN), rolled = asks.slice(MOST_OPEN)
  let x = W - 16
  for (const ask of [...open].reverse()) {
    const w = Math.round(Math.max(236, 312 * k)), h = Math.round(Math.max(96 * Math.max(k, 0.86), textHeight(ask, w - 40) + 78))
    x -= w
    const size = 54
    scrolls.unshift({ ask, open: true, area: { x, y: -6, w, h }, seal: ask.canAnswer ? { x: x + w - size - 12, y: h - size - 12, w: size, h: size } : null })
    x -= 22
  }
  const step = Math.min(ROLLED + 14, rolled.length === 0 ? 0 : (W * 0.24) / rolled.length)
  for (const ask of rolled) {
    x -= step
    scrolls.push({ ask, open: false, area: { x: x + 4, y: -6, w: Math.max(10, step - 14), h: 78 * k }, seal: null })
  }
  return scrolls
}
