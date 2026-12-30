// The font files that a screen is set in, and what a toolkit has to know of them.
import { families, type Family } from '../faces.ts'
import { type FontStore, type Style, styleFor } from '../fonts.ts'
import { levelled } from '../level.ts'
import type { Font } from '../sfnt.ts'
import type { Node, Screen, Type } from './screen.ts'

/** What a font file says of itself. The heights are shares of its size, from the baseline up and down. */
export interface Told { readonly postscript: string; readonly family: string; readonly above: number; readonly below: number; readonly between: number }
const POSTSCRIPT = 6, FAMILY = 1, TYPOGRAPHIC_FAMILY = 16, WINDOWS = 3
export function toldBy({ bytes, tables }: Font): Told {
  const name = tables.get('name')!, head = tables.get('head')!, hhea = tables.get('hhea')!, em = bytes.readUInt16BE(head + 18), texts = name + bytes.readUInt16BE(name + 4)
  const read = (wanted: number): string | undefined => {
    for (let i = 0; i < bytes.readUInt16BE(name + 2); i++) {
      const at = name + 6 + 12 * i
      if (bytes.readUInt16BE(at) !== WINDOWS || bytes.readUInt16BE(at + 6) !== wanted) continue
      const from = texts + bytes.readUInt16BE(at + 10), letters = Buffer.from(bytes.subarray(from, from + bytes.readUInt16BE(at + 8)))
      return letters.swap16().toString('utf16le')
    }
    return undefined
  }
  const postscript = read(POSTSCRIPT) ?? '', family = read(TYPOGRAPHIC_FAMILY) ?? read(FAMILY) ?? postscript
  return { postscript, family, above: bytes.readInt16BE(hhea + 4) / em, below: -bytes.readInt16BE(hhea + 6) / em, between: bytes.readInt16BE(hhea + 8) / em }
}

export interface Typeface {
  readonly family: Family
  readonly style: Style
  readonly weight: number
  readonly stretch: number
  readonly font: Font
  readonly told: Told
  /** How many times the size that the design writes its letters are drawn, and how far the middle of them stands above the baseline, for one of that size. */
  readonly scale: number
  readonly middle: number
}
/** One for every way that a family is set. */
export const faceKey = ({ families: [first = ''], weight, italic, stretch }: Type): string => [first.toLowerCase(), weight, italic, stretch].join('|')

const typesIn = (node: Node): readonly Type[] => [
  ...(node.is === 'words' ? node.runs.map(r => r.type) : node.is === 'field' ? [node.type] : node.is === 'row' || node.is === 'column' ? node.kids.flatMap(typesIn) : node.is === 'grid' ? node.cells.flatMap(c => typesIn(c.node)) : []),
  ...[...node.under, ...node.over].flatMap(f => typesIn(f.node)),
]
export const typesOf = ({ body, over, under }: Screen): readonly Type[] => [body, ...[...under, ...over].map(f => f.node)].flatMap(typesIn)

/** The file of the first family of each that there is one for. A type without any is set in what the system has. */
export async function facesFor(types: readonly Type[], fonts: Pick<FontStore, 'find'>): Promise<ReadonlyMap<string, Typeface>> {
  const wanted = new Map(types.map(type => [faceKey(type), type]))
  const found = await Promise.all([...wanted].map(async ([key, type]): Promise<readonly (readonly [string, Typeface])[]> => {
    for (const name of type.families) {
      const family = families.get(name.toLowerCase()), style = family && styleFor(family, { weight: type.weight, italic: type.italic }), font = style && await fonts.find(family, style)
      if (!font) continue
      const { scale } = family.level ? levelled(family.level) : { scale: 1 }
      return [[key, { family, style, weight: type.weight, stretch: type.stretch, font, told: toldBy(font), scale, middle: (family.level?.middle ?? 0) * scale }]]
    }
    return []
  }))
  return new Map(found.flat())
}
