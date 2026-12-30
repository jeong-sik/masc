// What a release has for apps: the page as its elements came out on a phone, in
// a form that any program can read, and that page as code for each toolkit.
import { type Hex, toHex } from '../colour.ts'
import { type Asset, dataUrl } from '../compose.ts'
import type { LayoutBox } from '../eyes/layout.ts'
import type { Frame } from '../eyes/look.ts'
import type { Family } from '../faces.ts'
import type { Finder } from '../fonts.ts'
import type { Loss } from '../loss.ts'
import { reactNativeFiles } from '../native/react-native/files.ts'
import { typeFor } from '../native/code.ts'
import type { Screen } from '../native/screen.ts'
import { swiftFiles } from '../native/swift/files.ts'
import { SCREEN_JSON, screenOf } from '../native/tree.ts'
import { dressed } from '../native/typeface.ts'
import type { Values } from '../values.ts'

export const SWIFT = 'swift/', REACT_NATIVE = 'react-native/'
/** The page as it came out in one frame. */
export interface Measured { readonly frame: Frame; readonly layout: LayoutBox }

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
const INLINE = /^data:(image\/[\w.+-]+)((?:;[\w=-]+)*),([^]*)$/, SVG = 'image/svg+xml'
interface Given {
  readonly name: string
  readonly measured: Measured
  readonly values: Values | undefined
  /** The pictures of the design that go out, each with its file. */
  readonly pictures: ReadonlyMap<Asset, string>
  readonly fonts: Finder
  readonly licenceOf: (family: string) => string | undefined
}
export interface Native { readonly files: ReadonlyMap<string, string | Buffer>; readonly lost: readonly Loss[] }
export async function nativeOf({ name, measured: { frame, layout }, values, pictures, fonts, licenceOf }: Given): Promise<Native> {
  const known = new Map([...pictures].map(([{ type, data }, file]) => [dataUrl(type, data), file])), svgs = new Map([...pictures].flatMap(([{ type, data }, file]) => (type === SVG ? [[file, data.toString('utf8')] as const] : [])))
  const files = new Map<string, string | Buffer>()
  const pictureAt = (address: string): string | undefined => {
    const before = known.get(address), [, type = '', how = '', text = ''] = INLINE.exec(address) ?? []
    if (before !== undefined || !type) return before
    const data = how.includes('base64') ? Buffer.from(text, 'base64') : Buffer.from(decodeURIComponent(text)), file = `styles-${svgs.size + files.size + 1}.${type === SVG ? 'svg' : type.slice('image/'.length)}`
    if (type === SVG) svgs.set(file, data.toString('utf8'))
    files.set(`pictures/${file}`, data)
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
  return { files, lost: [...lost, ...unset, ...renamed, ...swift.lost.map(at(SWIFT)), ...native.lost.map(at(REACT_NATIVE))] }
}
