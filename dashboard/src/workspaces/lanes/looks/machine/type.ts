/** Letters of the machine, and small helpers every part of it uses. */

import type { FontAt } from '../kit/words'

export interface Rect { readonly x: number; readonly y: number; readonly w: number; readonly h: number }

export const FIGURES = "'look-machine-figures', 'look-machine-korean', 'Apple SD Gothic Neo', sans-serif"
const NARROW = "'look-machine-narrow', 'look-machine-korean', 'Apple SD Gothic Neo', sans-serif"
export const KOREAN = "'look-machine-korean', 'Apple SD Gothic Neo', 'Noto Sans KR', sans-serif"

export const keeperFont: FontAt = (size) => `600 ${size}px ${NARROW}`
export const flowFont: FontAt = (size) => `800 ${size}px ${KOREAN}`
export const figureFont: FontAt = (size) => `600 ${size}px ${FIGURES}`
export const textFont: FontAt = (size) => `700 ${size}px ${KOREAN}`

export const clamp = (low: number, value: number, high: number): number => Math.min(high, Math.max(low, value))
export const within = (r: Rect, x: number, y: number): boolean => x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h

/** A drawing made of numbers and constants only. Names never go in here. */
export function drawn(markup: string): SVGElement {
  const template = document.createElement('template')
  template.innerHTML = markup
  const made = template.content.firstElementChild
  if (!(made instanceof SVGElement)) throw new Error('no drawing')
  return made
}
