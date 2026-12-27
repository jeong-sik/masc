// Writes fills and lines, which shapes and letters have in common (ECMA-376-1,
// 20.1.8 and 20.1.2.2.24).
import type { Ties } from './deck.ts'
import type { Fill } from './fills.ts'
import type { Line } from './forms.ts'
import type { Tell } from './odd.ts'
import { emu, sixtieths } from './place.ts'
import { paint, type Paint, type Theme } from './theme.ts'
import { tag, type Xml } from './xml.ts'

/** What all that lies on a slide is written with. */
export interface Paper { readonly theme: Theme; readonly unit: number; readonly lang: string; readonly ties: Ties; readonly tell: Tell }

/** So many make a whole, for shares and for the places of a gradient. */
export const WHOLE = 100_000

export const filled = (theme: Theme, colour: Paint): Xml => tag('a:solidFill', {}, paint(theme, colour))

export const fillXml = (theme: Theme, fill: Fill): Xml => (fill.kind === 'plain' ? filled(theme, fill.paint) : tag('a:gradFill', { rotWithShape: 1 },
  tag('a:gsLst', {}, ...fill.stops.map(({ at, paint: colour }) => tag('a:gs', { pos: Math.round(at * WHOLE) }, paint(theme, colour)))), tag('a:lin', { ang: sixtieths(fill.turn), scaled: 0 })))

/** Dashes and the gaps between them for a line one px thick, as a browser has them (DashEffectFromStrokeStyle in styled_stroke_data.cc). */
function dashes({ look, width }: Line): { readonly dash: number; readonly gap: number; readonly isRound?: boolean } | undefined {
  // A dot is a line that is as good as nothing, with round ends. Office takes none without a length ([MS-OI29500] 2.1.1292).
  const THICK = 3, DOT = 0.01
  return look === 'dashed' ? (width >= THICK ? { dash: 2, gap: 1 } : { dash: 3, gap: 2 }) : look === 'dotted' ? (width > THICK ? { dash: DOT, gap: 2, isRound: true } : { dash: 1, gap: 1 }) : undefined
}
/** Its corners are as sharp as they are on the sheet. `grown` is how much thicker it is there. */
export function lineXml(line: Line, { theme, unit }: Paper, grown: number): Xml {
  const MITRE = 8, dashed = dashes(line)
  return tag('a:ln', { w: emu(line.width * grown, unit), cap: dashed?.isRound ? 'rnd' : 'flat' },
    filled(theme, line.paint), dashed && tag('a:custDash', {}, tag('a:ds', { d: Math.round(dashed.dash * WHOLE), sp: Math.round(dashed.gap * WHOLE) })), tag('a:miter', { lim: MITRE * WHOLE }))
}
