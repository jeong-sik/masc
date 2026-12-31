// The colours and the fonts of a screen, under names that its code uses.
import type { Hex } from '../../colour.ts'
import { type Code, indented, naming } from '../code.ts'
import type { Type } from '../screen.ts'
import { faceKey, roomOf, type Typeface } from '../typeface.ts'
import { type Dart, listed, made, nameFor, quoted, written } from './code.ts'

/** The name or the value of a colour in Dart. */
export type Ink = (colour: Hex) => Dart
/** Flutter has how much a colour covers before the colour. */
const literal = (hex: Hex): Dart => made('Color', {}, [`0x${((hex.length > 7 ? hex.slice(7) : 'ff') + hex.slice(1, 7)).toUpperCase()}`])

export interface Theme { readonly ink: Ink; /** `also` are the fonts that are asked for a letter that this one does not have. */ readonly face: (type: Type, also?: readonly Type[]) => Dart; readonly code: () => Code; readonly worn: () => readonly Typeface[] }
const holder = (about: string, name: string, all: Code): Code => [`/// ${about}`, `abstract final class ${name} {`, ...indented(all), '}']
/** Large letters show the fourth digit of it. */
const reach = (n: number): Dart => String(Math.round(n * 1e4) / 1e4)
const constant = (name: string, value: Dart): Code => written(value, { before: `static const ${name} = `, after: ';', isConst: true, deep: 2 })
/** What the fonts of a design are called in its package: each file by its own name. */
export const familyOf = (face: Typeface): string => face.file.replace(/\.\w+$/, '')
/** `named` are the colours that the design has a name for. */
export function theming(faces: ReadonlyMap<string, Typeface>, named: ReadonlyMap<Hex, string>): Theme {
  const inks = new Map<Hex, string>(), inkOnce = naming(), used = new Map<string, Typeface>(), known = new Map<string, { readonly name: string; readonly value: Dart }>(), faceOnce = naming()
  const ink: Ink = hex => {
    const wanted = nameFor(named.get(hex) ?? '')
    if (wanted === undefined) return literal(hex)
    if (!inks.has(hex)) inks.set(hex, inkOnce(wanted))
    return `Inks.${inks.get(hex)}`
  }
  const fileOf = (type: Type): Typeface | undefined => { const one = faces.get(faceKey(type)); if (one) used.set(one.file, one); return one }
  const nameOf = ({ family, style }: Typeface): string => `${nameFor(family) ?? 'text'}${style.replace('Regular', '')}`
  const face: Theme['face'] = (type, also = []) => {
    const [first, ...others] = [type, ...also].map(fileOf), more = others.filter(one => one !== undefined && one !== first) as readonly Typeface[]
    if (!first) return made('Face', { weight: String(type.weight) }, ['null'])
    const key = [first, ...more].map(one => one.file).join('|'), before = known.get(key)
    if (before) return `Faces.${before.name}`
    const { above, below } = roomOf(first.font) ?? { above: first.tall, below: 0 }, name = faceOnce([first, ...more].map(nameOf).map((one, i) => (i ? one[0]!.toUpperCase() + one.slice(1) : one)).join('Or'))
    known.set(key, { name, value: made('Face', { above: reach(above), below: reach(below), others: more.length > 0 && listed(more.map(one => quoted(familyOf(one)))) }, [quoted(familyOf(first))]) })
    return `Faces.${name}`
  }
  const code = (): Code => [
    ...(inks.size ? holder('The colours of this design.', 'Inks', [...inks].toSorted(([, a], [, b]) => (a < b ? -1 : 1)).flatMap(([hex, name]) => constant(name, literal(hex)))) : []),
    ...(inks.size && known.size ? [''] : []),
    ...(known.size ? holder('The fonts of this design.', 'Faces', [...known.values()].flatMap(({ name, value }) => constant(name, value))) : []),
  ]
  return { ink, face, code, worn: () => [...used.values()] }
}
