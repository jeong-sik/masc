// What a release has for apps: the page as its elements came out on a phone, in
// a form that any program can read, and that page as code for each toolkit.
import { type Hex, toHex } from '../colour.ts'
import type { LayoutBox } from '../eyes/layout.ts'
import type { Frame } from '../eyes/look.ts'
import type { Family } from '../faces.ts'
import type { Finder } from '../fonts.ts'
import type { Loss } from '../loss.ts'
import { typeFor } from '../native/code.ts'
import { reactNativeFiles } from '../native/react-native/files.ts'
import type { Screen } from '../native/screen.ts'
import { swiftFiles } from '../native/swift/files.ts'
import { SCREEN_JSON, screenOf } from '../native/tree.ts'
import { dressed } from '../native/typeface.ts'
import type { Values } from '../values.ts'
import { endingsOf, handed, SVG } from './pictures.ts'

export const SWIFT = 'swift/', REACT_NATIVE = 'react-native/'
/** The page as it came out on a phone, and where its fonts are found. */
export interface Phone { readonly frame: Frame; readonly layout: LayoutBox; readonly fonts: Finder }

/** Most phones are about so wide, and none is wider, in CSS px. */
const USUAL: Frame = { width: 390, height: 844, fixed: false, dark: false }, WIDEST = 480
/** The phone that the code for apps is read from: the one that somebody had the page drawn for, or a usual one. None for a poster, a card or a slide, which no app shows as its screen. */
export function phoneAmong(frames: readonly Frame[]): Frame | undefined {
  const pages = frames.filter(frame => !frame.fixed), offOf = (frame: Frame) => Math.abs(frame.width - USUAL.width)
  if (frames.length && !pages.length) return undefined
  return pages.filter(frame => frame.width <= WIDEST && !frame.dark).toSorted((a, b) => offOf(a) - offOf(b))[0] ?? USUAL
}

const COLOUR = /#[\da-f]{6}(?:[\da-f]{2})?\b/g, STEP = 1
const bytesOf = (hex: string): readonly number[] => [...Buffer.from(hex.slice(1).padEnd(8, 'f'), 'hex')]
/** What the foundation calls the colours of a screen. A browser can round one of them the other way. */
function namedIn(screen: Screen, values: Values): ReadonlyMap<Hex, string> {
  const decided = [...values].flatMap(([name, { light }]) => (light.kind === 'colour' ? [{ name, bytes: bytesOf(toHex(light.colour)) }] : []))
  const offOf = (one: readonly number[], other: readonly number[]) => Math.max(...one.map((byte, i) => Math.abs(byte - other[i]!)))
  return new Map([...new Set(JSON.stringify(screen).match(COLOUR))].flatMap(hex => {
    const bytes = bytesOf(hex), near = decided.map(({ name, bytes: its }) => ({ name, off: offOf(bytes, its) })).filter(({ off }) => off <= STEP).toSorted((a, b) => a.off - b.off)[0]
    return near ? [[hex as Hex, near.name] as const] : []
  }))
}

const RESERVES = /reserved font names?\s+([^\n]+)/gi, QUOTED = /(?<=["'“‘])[^"'“”‘’]+(?=["'”’])/g
const KINDS: Readonly<Record<Family['category'], string>> = { 'sans serif': 'Sans', 'serif': 'Serif', 'display': 'Display', 'handwriting': 'Hand', 'monospace': 'Mono' }
/** SIL lets nobody call a changed font by a name that its licence reserves: openfontlicense.org/ofl-faq, 2.6 and 2.8. One weight of a font that varies is such a font, and has the name of the design. */
function callsBy(design: string, licenceOf: (family: string) => string | undefined): (family: Family) => string {
  const given = new Map<string, string>()
  return ({ family, category, korean }) => {
    const words = ` ${family.toLowerCase()} `, reserved = [...(licenceOf(family) ?? '').matchAll(RESERVES)].flatMap(([, all = '']) => all.match(QUOTED) ?? [all.replace(/[.,;].*$/, '')])
    if (!reserved.some(name => name.trim() && words.includes(` ${name.trim().toLowerCase()} `))) return family
    const known = given.get(family), plain = `${typeFor(design)} ${KINDS[category]}${korean ? ' KR' : ''}`, same = [...given.values()].filter(name => name.startsWith(plain)).length
    if (known === undefined) given.set(family, same ? `${plain} ${same + 1}` : plain)
    return given.get(family)!
  }
}

/** A picture that is written out in the styles themselves. */
const INLINE = /^data:(image\/[\w.+-]+)((?:;[\w=-]+)*),([^]*)$/, BYTE = /(%[\da-f]{2})/i
/** A browser takes a % that stands for no byte as it is. */
const bytesIn = (text: string): Buffer => Buffer.concat(text.split(BYTE).map(piece => (BYTE.test(piece) ? Buffer.from(piece.slice(1), 'hex') : Buffer.from(piece))))
interface Given {
  readonly name: string
  readonly phone: Phone
  readonly values: Values | undefined
  /** The files of the pictures, by the address that the page has each of them under. */
  readonly pictures: ReadonlyMap<string, string>
  /** The text of those that are drawings, by their files. */
  readonly svgs: ReadonlyMap<string, string>
  readonly licenceOf: (family: string) => string | undefined
}
/** `asks` are the fonts and the pictures that the code for iOS needs. */
export interface Native { readonly files: ReadonlyMap<string, string | Buffer>; readonly asks: readonly string[]; readonly lost: readonly Loss[] }
export async function nativeOf({ name, phone: { frame, layout, fonts }, values, pictures, svgs: own, licenceOf }: Given): Promise<Native> {
  const known = new Map(pictures), svgs = new Map(own), files = new Map<string, string | Buffer>(), found: Loss[] = []
  const pictureAt = (address: string): string | undefined => {
    const before = known.get(address), [, type, how = '', text = ''] = INLINE.exec(address) ?? []
    if (before !== undefined || type === undefined) return before
    const taken = new Set(known.values())
    let file = '', n = 1
    do file = `styles-${n++}.${endingsOf(type)[0]}`; while (taken.has(file))
    const { data, lost } = handed(`pictures/${file}`, { type, data: how.includes('base64') ? Buffer.from(text, 'base64') : bytesIn(text) })
    if (type === SVG) svgs.set(file, data.toString())
    files.set(`pictures/${file}`, data)
    found.push(...lost)
    known.set(address, file)
    return file
  }
  const { screen: read, lost } = screenOf(layout, { frame, pictureAt }), { screen, faces, lost: unset } = await dressed(read, fonts, callsBy(name, licenceOf))
  const given = { name, screen, faces, named: values ? namedIn(screen, values) : new Map<Hex, string>(), svgs }, swift = swiftFiles(given), native = reactNativeFiles(given)
  files.set(SCREEN_JSON, `${JSON.stringify(screen, null, 1)}\n`)
  for (const [file, data] of swift.files) files.set(`${SWIFT}${file}`, data)
  for (const [file, data] of native.files) files.set(`${REACT_NATIVE}${file}`, data)
  const made = new Map([...faces.values()].map(face => [`fonts/${face.file}`, face]))
  for (const [file, { font }] of made) files.set(file, font.bytes)
  const at = (folder: string) => (one: Loss): Loss => (one.in.includes('/') ? one : { ...one, in: `${folder}${one.in}` })
  const renamed = [...made].flatMap(([file, { family, isMade, postscript }]): Loss[] => (isMade && !postscript.startsWith(`${family.replace(/[^A-Za-z\d]/g, '')}-`) ? [{ in: file, what: family, outcome: 'approximated', say: 'It is one weight of that font. The licence keeps the name for the whole font, so this file has another.' }] : []))
  const night: Loss[] = values && !frame.dark && [...values.values()].some(value => value.dark) ? [{ in: SCREEN_JSON, what: 'the colours of a dark screen', outcome: 'dropped', say: 'The code for apps has those of a light one, and shows them on a dark phone as well.' }] : []
  return {
    files, asks: [...new Set([...swift.fonts.map(face => `fonts/${face.file}`), ...swift.pictures.map(file => `pictures/${file}`)])],
    lost: [...found, ...lost, ...night, ...unset, ...renamed, ...swift.lost.map(at(SWIFT)), ...native.lost.map(at(REACT_NATIVE))],
  }
}
