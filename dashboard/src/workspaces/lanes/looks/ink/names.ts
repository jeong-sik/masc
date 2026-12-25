/** How the name of a Keeper fits under it: on one line, else the part it shares with its family on a small line of its own. */

import { fitName, tailStart, type FittedName, type Measure } from '../kit/words'
import { clamp } from './brush'
import { FONT } from './faces'
import { candleW, type Lot } from './shore'

/** Between the foot of a candle and its name. */
export const LABEL_GAP = 9
/** Line height of the names, as in the style sheet. */
const LEADING = 1.08

export interface NameOn { readonly head: FittedName | null; readonly own: FittedName; readonly w: number; readonly h: number }

export function nameOn(name: string, lot: Lot, measure: Measure): NameOn {
  const room = lot.heavy ? candleW(lot.u) * 2.4 : lot.w - 6, at = tailStart(name)
  const made = (head: FittedName | null, own: FittedName): NameOn => {
    const wide = (one: FittedName | null) => one === null ? 0 : measure(one.head + one.tail, FONT.pen(one.size))
    return { head, own, w: Math.max(wide(head), wide(own)), h: (head === null ? 0 : head.size * LEADING) + own.size * LEADING }
  }
  if (lot.row === 'bank') return made(null, fitName(name, lot.w - 3, { from: clamp(13 * lot.u, 14, 20), to: 12 }, FONT.pen, measure))
  const sizes = { from: Math.min(lot.row === 'near' ? 20 : 16, 11 + lot.u * 4.4), to: 12 }
  if (at === 0 || !lot.tall || measure(name, FONT.pen(sizes.from)) <= room) return made(null, fitName(name, room, sizes, FONT.pen, measure))
  return made(fitName(name.slice(0, at), room, { from: Math.max(12, sizes.from * 0.82), to: 12 }, FONT.pen, measure), fitName(name.slice(at), room, sizes, FONT.pen, measure))
}
