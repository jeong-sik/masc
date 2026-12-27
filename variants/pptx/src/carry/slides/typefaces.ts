// Which font draws a letter, and what that is called where it is installed. An
// installed font goes by the names in its own file, and those are not always
// the ones that Google Fonts has: Nanum Gothic is NanumGothic there.
import { families, type Family } from '../../faces.ts'
import { type FontFolder, styleFor } from '../../fonts.ts'
import { levelled } from '../../level.ts'
import { axesOf, type Font, glyphOf } from '../../sfnt.ts'
import type { Odd } from './odd.ts'
import type { Read } from './read.ts'

/** What a style says of its letters. */
export interface Dress { readonly stack: readonly string[]; readonly weight: number; readonly italic: boolean }
export interface Face {
  /** Its name in the list of fonts. Every weight beside the usual two has one of its own. */
  readonly typeface: string
  readonly bold: boolean
  readonly italic: boolean
  readonly weight: number
  /** How large its letters are drawn, as a share of the size that the sheet says: https://www.w3.org/TR/css-fonts-5/#size-adjust-desc. */
  readonly scale: number
  /** What its lines keep above and below their baseline, in em. */
  readonly up: number
  readonly down: number
  /** What it is called at Google Fonts, for one that has to be installed from there. */
  readonly family: string | undefined
  /** What the sheet does with it that a presentation has no word for. */
  readonly odd: readonly Odd[]
}
/** The font that draws the letter. There is none where the machine has to look for one, as it does for emoji. */
export type Faces = (dress: Dress, letter: string) => Face | undefined

/** The names that a font gives itself (OpenType, `name`), in English and for Windows, which every font of Google Fonts has. */
function namesOf({ bytes, tables }: Font): ReadonlyMap<number, string> {
  const at = tables.get('name'), WINDOWS = 3, ENGLISH = 0x409, ROW = 12, found = new Map<number, string>()
  if (at === undefined) return found
  const store = at + bytes.readUInt16BE(at + 4)
  for (let i = 0, row = at + 6; i < bytes.readUInt16BE(at + 2); i++, row += ROW) {
    if (bytes.readUInt16BE(row) !== WINDOWS || bytes.readUInt16BE(row + 4) !== ENGLISH) continue
    const from = store + bytes.readUInt16BE(row + 10)
    found.set(bytes.readUInt16BE(row + 6), Buffer.from(bytes.subarray(from, from + bytes.readUInt16BE(row + 8))).swap16().toString('utf16le'))
  }
  return found
}
const FAMILY = 1, KIND = 2, WIDER_FAMILY = 16, REGULAR = 400, HEAVY = 600, BOLD = 700

interface Kind { readonly weight: number; readonly name: string }
/** The weights that have a name in a font with an axis for them (OpenType, `fvar`), while its other axes stay where they begin. */
function kindsOf(font: Font): readonly Kind[] {
  const { bytes, tables } = font, fvar = tables.get('fvar'), tags = axesOf(font), names = namesOf(font), FIXED = 0x10000, COORDINATES = 4
  if (fvar === undefined) return []
  const axes = fvar + bytes.readUInt16BE(fvar + 4), each = bytes.readUInt16BE(fvar + 10), size = bytes.readUInt16BE(fvar + 14), fixed = (at: number) => bytes.readInt32BE(at) / FIXED
  return Array.from({ length: bytes.readUInt16BE(fvar + 12) }, (_, i) => axes + tags.length * each + i * size).flatMap(one => {
    const name = names.get(bytes.readUInt16BE(one)), place = (axis: number) => fixed(one + COORDINATES + axis * 4), weight = place(tags.indexOf('wght'))
    return name !== undefined && tags.every((tag, axis) => tag === 'wght' || place(axis) === fixed(axes + axis * each + 8)) ? [{ weight, name: name.replace(/ ?Italic$/, '') }] : []
  })
}

/** What LibreOffice takes for the height of a font (vcl, fontmetric.cxx): `hhea`, or the typographic values where the font asks for these. */
function heightsOf({ bytes, tables }: Font): Pick<Face, 'up' | 'down'> {
  const head = tables.get('head'), hhea = tables.get('hhea'), os2 = tables.get('OS/2'), TYPOGRAPHIC = 1 << 7
  if (head === undefined || hhea === undefined) return OWN_HEIGHTS
  const em = bytes.readUInt16BE(head + 18), at = os2 !== undefined && bytes.readUInt16BE(os2 + 62) & TYPOGRAPHIC ? os2 + 68 : hhea + 4
  return { up: bytes.readInt16BE(at) / em, down: -bytes.readInt16BE(at + 2) / em }
}

function faceOf(font: Font, family: Family, style: ReturnType<typeof styleFor>, wanted: number): Face {
  const [low = wanted, high = low] = style.weight.split(' ').map(Number), drawn = Math.min(Math.max(wanted, low), high), names = namesOf(font), own = names.get(WIDER_FAMILY) ?? names.get(FAMILY) ?? family.family
  const same = { italic: style.italic, scale: family.level ? levelled(family.level).scale : 1, family: family.family, ...heightsOf(font) }, sized: readonly Odd[] = family.axes.opsz ? ['drawn'] : []
  if (!family.axes.wght) return { ...same, typeface: names.get(FAMILY) ?? own, bold: /^Bold\b/.test(names.get(KIND) ?? ''), weight: drawn, odd: sized }
  // Of two that are as near as each other the heavier one.
  const [kind = drawn < HEAVY ? { weight: REGULAR, name: 'Regular' } : { weight: BOLD, name: 'Bold' }] = [...kindsOf(font)].sort((a, b) => Math.abs(a.weight - drawn) - Math.abs(b.weight - drawn) || b.weight - a.weight)
  return { ...same, typeface: /^(Regular|Bold|)$/.test(kind.name) ? own : `${own} ${kind.name}`, bold: kind.name === 'Bold', weight: kind.weight, odd: kind.weight === drawn ? sized : [...sized, 'weight'] }
}

/** The fonts for Latin and for Hangul that Office has by itself, on Windows and on a Mac, for what a sheet names only by its kind. */
const OWN: Readonly<Record<string, readonly [latin: string, asian: string]>> = { serif: ['Times New Roman', 'Batang'], monospace: ['Courier New', 'GulimChe'] }, PLAIN = ['Arial', 'Malgun Gothic'] as const
/** Those of Arial, which most fonts of a machine come near. */
const OWN_HEIGHTS = { up: 0.905, down: 0.212 }
/** The kinds of https://www.w3.org/TR/css-fonts-4/#generic-font-families, and what older browsers have for the font of the machine. */
const KINDS = /^(serif|sans-serif|cursive|fantasy|monospace|system-ui|math|emoji|fangsong|ui-(serif|sans-serif|monospace|rounded)|-apple-system|blinkmacsystemfont)$/i

/** Letters that Office sets in the font for East Asian ones: those that the standard lists for Word (ECMA-376-1, 17.3.2.26). */
export const isAsian = (letter: string): boolean => /[\u1100-\u11ff\u2e80-\ua4cf\uac00-\ud7ff\ue000-\ufaff\ufe30-\ufe6f\uff00-\uffef\u{10000}-\u{10ffff}]/u.test(letter)

export const stackOf = (list: string): readonly string[] => list.split(',').map(name => name.replace(/["']/g, '').trim())

/** A font of the machine for what no font of the list draws. */
export function ownFace({ stack, weight, italic }: Dress, letter: string): Face {
  const kind = stack.find(name => KINDS.test(name))?.toLowerCase().replace('ui-', '') ?? '', [latin, asian] = OWN[kind] ?? PLAIN
  return { typeface: isAsian(letter) ? asian : latin, bold: weight >= HEAVY, italic, weight: weight >= HEAVY ? BOLD : REGULAR, scale: 1, ...OWN_HEIGHTS, family: undefined, odd: [] }
}

/** Opens the fonts that these are drawn with, and then tells of each letter without waiting. */
export async function facesFor(dresses: readonly Dress[], fonts: Pick<FontFolder, 'find'>, draws: Read['draws']): Promise<Faces> {
  const opened = new Map<string, Font | undefined>(), keyOf = (family: Family, { weight, italic }: ReturnType<typeof styleFor>) => `${family.family}|${weight}|${italic}`
  const wanted = new Map(dresses.flatMap(dress => dress.stack.flatMap(name => { const family = families.get(name.toLowerCase()), style = family && styleFor(family, dress); return family && style ? [[keyOf(family, style), { family, style }] as const] : [] })))
  for (const [key, { family, style }] of wanted) opened.set(key, await fonts.find(family, style))
  const known = new Map<string, Face>()
  return (dress, letter) => {
    for (const name of dress.stack) {
      const family = families.get(name.toLowerCase())
      // The engine brings no font that Google Fonts does not serve, but a draft can, and the machine can have it.
      if (!family) { if (!KINDS.test(name) && draws(name, letter)) return { ...ownFace(dress, letter), typeface: name }; continue }
      const style = styleFor(family, dress), key = keyOf(family, style), font = opened.get(key)
      if (!font || !glyphOf(font, letter)) continue
      const full = `${key}|${dress.weight}`, face = known.get(full) ?? faceOf(font, family, style, dress.weight)
      known.set(full, face)
      return face
    }
    return dress.stack.some(name => families.has(name.toLowerCase())) ? undefined : { ...ownFace(dress, letter), odd: ['unnamed'] }
  }
}
