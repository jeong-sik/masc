// Where things lie on a page, and what they take of it.
import type { Area } from '../eyes/layout.ts'
import type { Sides } from './screen.ts'

export const tenth = (n: number): number => Math.round(n * 10) / 10
export const middle = ({ y, h }: Area): number => y + h / 2
export function around(all: readonly Area[]): Area | undefined {
  if (!all.length) return undefined
  const x = Math.min(...all.map(a => a.x)), y = Math.min(...all.map(a => a.y))
  return { x, y, w: Math.max(...all.map(a => a.x + a.w)) - x, h: Math.max(...all.map(a => a.y + a.h)) - y }
}
export const within = ({ x, y, w, h }: Area, { top, right, bottom, left }: Sides): Area => ({ x: tenth(x + left), y: tenth(y + top), w: tenth(w - left - right), h: tenth(h - top - bottom) })
/** With what it keeps free above and below itself. */
export const taken = ({ x, y, w, h }: Area, { top, bottom }: Pick<Sides, 'top' | 'bottom'>): Area => ({ x, y: y - top, w, h: h + top + bottom })
/** The lines that letters stand in. A browser puts the letters in the middle of theirs, on a whole px above that. What is a hair less than nothing is nothing, and not a whole px. */
export const lined = (at: Area, h: number): Area => ({ ...at, y: at.y - Math.floor(tenth(h - at.h) / 2), h })
