// The colours and the fonts of a screen, under names that its code uses.
import type { Hex } from '../../colour.ts'
import { capped, type Code, naming, number } from '../code.ts'
import type { Type } from '../screen.ts'
import { faceKey, roomOf, type Typeface } from '../typeface.ts'
import { made, nameFor, quoted } from './code.ts'

/** The name or the value of a colour in Kotlin. */
export type Ink = (colour: Hex) => string
/** Android has how much a colour covers before the colour. */
export const literal = (hex: Hex): string => { const share = hex.length > 7 ? hex.slice(7) : 'ff'; return share === '00' ? 'Color.Transparent' : `Color(0x${(share + hex.slice(1, 7)).toUpperCase()})` }

export interface Theme { readonly ink: Ink; /** `also` are the fonts that are asked for a letter that this one does not have. */ readonly face: (type: Type, also?: readonly Type[]) => string; readonly code: () => Code; readonly worn: () => readonly Typeface[] }
/** `named` are the colours that the design has a name for. */
export function theming(faces: ReadonlyMap<string, Typeface>, named: ReadonlyMap<Hex, string>): Theme {
  const inks = new Map<Hex, string>(), inkOnce = naming(), used = new Map<string, { readonly name: string; readonly face: Typeface }>(), faceOnce = naming()
  const ink: Ink = hex => {
    const wanted = nameFor(named.get(hex) ?? '')
    if (wanted === undefined) return literal(hex)
    if (!inks.has(hex)) inks.set(hex, inkOnce(wanted))
    return `Colors.${inks.get(hex)}`
  }
  const nameOf = (type: Type): string | undefined => {
    const one = faces.get(faceKey(type)), known = one && used.get(one.file)
    if (!one || known) return known?.name
    const name = faceOnce(`${nameFor(one.family) ?? 'text'}${one.style.replace('Regular', '')}`)
    used.set(one.file, { name, face: one })
    return name
  }
  const joints = new Map<string, string>()
  const face: Theme['face'] = (type, also = []) => {
    // Android asks its own fonts last by itself.
    const [first, ...others] = [type, ...also].map(nameOf), names = first === undefined ? [] : [first, ...others.filter(one => one !== undefined)], made = names.join(' or ')
    if (names.length > 1 && !joints.has(made)) joints.set(made, faceOnce(names.map((one, i) => (i ? capped(one) : one)).join('Or')))
    return first === undefined ? `Face(null, ${type.weight})` : `Faces.${joints.get(made) ?? first}`
  }
  const code = (): Code => [
    ...(inks.size ? ['/** The colours of this design. */', ...made('object Colors', [], [...inks].toSorted(([, a], [, b]) => (a < b ? -1 : 1)).map(([hex, name]) => `val ${name} = ${literal(hex)}`)), ''] : []),
    // The code has to know whether its lines are lower than its letters before Android asks the font.
    ...(used.size ? ['/** The fonts of this design, and how far each of them reaches above and below the line that its letters stand on. */'] : []),
    ...(used.size ? made('object Faces', [], [
      ...[...used.values()].map(({ name, face: one }) => { const { above, below } = roomOf(one.font) ?? { above: one.tall, below: 0 }; return `val ${name} = Face(${quoted(one.file)}, ${one.weight}, above = ${thousandths(above)}, below = ${thousandths(below)})` }),
      ...[...joints].map(([made, name]) => `val ${name} = ${made}`),
    ]) : []),
  ]
  return { ink, face, code, worn: () => [...used.values()].map(({ face: one }) => one) }
}
const thousandths = (n: number): string => `${number(Math.round(n * 1000) / 10) === '0' ? 0 : Math.round(n * 1000) / 1000}f`
