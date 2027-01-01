// What a release has for apps: the page as its elements came out on a phone, in
// a form that any program can read, and that page as code for each toolkit.
import { screenTypes } from '../assets.ts'
import { type Hex, toHex } from '../colour.ts'
import type { LayoutBox } from '../eyes/layout.ts'
import type { Frame } from '../eyes/look.ts'
import type { Family } from '../faces.ts'
import type { Finder } from '../fonts.ts'
import type { Loss } from '../loss.ts'
import { typeFor } from '../native/code.ts'
import { composeFiles } from '../native/compose/files.ts'
import { GRADLE, gradleFile } from '../native/compose/package.ts'
import { flutterFiles } from '../native/flutter/files.ts'
import { PUBSPEC, pubspecFile } from '../native/flutter/package.ts'
import type { PictureAt } from '../native/grounds.ts'
import { reactNativeFiles } from '../native/react-native/files.ts'
import { nodesOf, type Screen } from '../native/screen.ts'
import { isWritten } from '../native/seen.ts'
import { swiftFiles } from '../native/swift/files.ts'
import { PACKAGE } from '../native/swift/package.ts'
import { SCREEN_JSON, SCREEN_TYPES, screenOf } from '../native/tree.ts'
import { dressed, type Names } from '../native/typeface.ts'
import { OTHER_WIDTHS } from '../native/widths.ts'
import type { Made } from '../native/writer.ts'
import type { Values } from '../values.ts'
import { licenceFile } from './fonts.ts'
import { forFlutter, inParts, type Source } from './native-parts.ts'
import { endingsOf, handed, SVG } from './pictures.ts'
import type { Kit } from './starts.ts'

export const SWIFT = 'swift/', REACT_NATIVE = 'react-native/', COMPOSE = 'compose/'
/** The page as it came out on a phone and on narrower and wider ones, and where its fonts are found. */
export interface Phone { readonly frame: Frame; readonly layout: LayoutBox; readonly others: readonly LayoutBox[]; readonly fonts: Finder }

/** Most phones are about so wide, and none is wider, in CSS px. */
const USUAL: Frame = { width: 390, height: 844, fixed: false, dark: false }, WIDEST = 480
/** The phone that the code for apps is read from: the one that somebody had the page drawn for, or a usual one. None for a poster, a card or a slide, which no app shows as its screen. */
export function phoneAmong(frames: readonly Frame[]): Frame | undefined {
  const pages = frames.filter(frame => !frame.fixed), offOf = (frame: Frame) => Math.abs(frame.width - USUAL.width)
  if (frames.length && !pages.length) return undefined
  return pages.filter(frame => frame.width <= WIDEST && !frame.dark).toSorted((a, b) => offOf(a) - offOf(b))[0] ?? USUAL
}

/** The page on this phone, and on the others that tell what goes with the width. */
export async function laidOn(frame: Frame, layout: (frame: Frame) => Promise<LayoutBox>): Promise<Pick<Phone, 'frame' | 'layout' | 'others'>> {
  const [here, ...others] = await Promise.all([frame.width, ...OTHER_WIDTHS].map(width => layout({ ...frame, width })))
  return { frame, layout: here!, others }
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

/** The names stand behind those words, on as many lines as they take. */
const RESERVES = /reserved font names?:?\s+((?:.|\n(?!\s*\n))+)/gi, QUOTED = /["'“‘]([^"'“”‘’]+)["'”’]/g
const KINDS: Readonly<Record<Family['category'], string>> = { 'sans serif': 'Sans', 'serif': 'Serif', 'display': 'Display', 'handwriting': 'Hand', 'monospace': 'Mono' }
const reservedBy = (licence: string): readonly string[] => [...licence.replaceAll('\r', '').matchAll(RESERVES)].flatMap(([, all = '']) => { const quoted = [...all.matchAll(QUOTED)].map(([, name = '']) => name); return quoted.length ? quoted : all.replace(/[.;\n][^]*$/, '').split(/,|\band\b/) })
const isReserved = (family: string, licence: string): boolean => reservedBy(licence).some(name => name.trim() && ` ${family.toLowerCase()} `.includes(` ${name.trim().toLowerCase()} `))
/** SIL lets nobody call a changed font by a name that its licence reserves: openfontlicense.org/ofl-faq, 2.6 and 2.8. One weight of a font that varies is such a font, and has the name of the design. So has one whose own name has no letter that a font file can be called by. */
const namesFor = (design: string): Names => worn => {
  const given = new Map<string, number>()
  return new Map(worn.map(([one, licence]) => {
    const { family, category, korean } = one, plain = `${typeFor(design)} ${KINDS[category]}${korean ? ' KR' : ''}`, before = given.get(plain) ?? 0
    if (/[A-Za-z]/.test(family) && !isReserved(family, licence.toString())) return [one, family]
    given.set(plain, before + 1)
    return [one, before ? `${plain} ${before + 1}` : plain]
  }))
}

/** A picture that is written out in the styles themselves. */
const INLINE = /^data:(image\/[\w.+-]+)((?:;[\w=-]+)*),([^]*)$/, BYTE = /(%[\da-f]{2})/i
/** A browser takes a % that stands for no byte as it is. */
const bytesIn = (text: string): Buffer => Buffer.concat(text.split(BYTE).map(piece => (BYTE.test(piece) ? Buffer.from(piece.slice(1), 'hex') : Buffer.from(piece))))
interface Given {
  readonly name: string
  readonly phone: Phone
  /** What the page is written as. Without it nobody can tell its parts from what else is on it. */
  readonly source?: Source
  readonly values: Values | undefined
  /** The files of the pictures, by the address that the page has each of them under. */
  readonly pictures: ReadonlyMap<string, string>
  /** The text of those that are drawings, by their files. */
  readonly svgs: ReadonlyMap<string, string>
  /** Whether every view tells where it came to lie. No release asks for that: scripts/phone.ts does. */
  readonly tells?: boolean
}
/** The fonts and the pictures that some code needs, by where they are in a release. */
const asksOf = ({ fonts, pictures }: Made): readonly string[] => [...new Set([...fonts.map(face => `fonts/${face.file}`), ...pictures.map(file => `pictures/${file}`)])]
/** The name of the first component of each part, whose file has the others too. */
const calledIn = ({ components }: Screen): ReadonlyMap<string, string> => new Map(components.toReversed().map(({ part, name }) => [part, name]))
/** The files of one toolkit: its code, what that asks for, the licences of its fonts, and where the links of the page lead. */
const takenBy = (code: readonly string[], made: Made): ReadonlySet<string> => new Set([...code, ...asksOf(made), ...made.fonts.map(face => licenceFile(face.family)), SCREEN_JSON])
/** `takes` has the files that each toolkit needs. `asks` are those of the code for iOS. `called` says what each part is called, and `widgets` what it is in Flutter. `isTyped` says whether somebody writes in the page. */
export interface Native { readonly files: ReadonlyMap<string, string | Buffer>; readonly takes: ReadonlyMap<Kit, ReadonlySet<string>>; readonly asks: readonly string[]; readonly called: ReadonlyMap<string, string>; readonly widgets: ReadonlyMap<string, string>; readonly isTyped: boolean; readonly lost: readonly Loss[] }
export async function nativeOf({ name, phone: { frame, layout, others, fonts }, source, values, pictures, svgs: own, tells = false }: Given): Promise<Native> {
  const known = new Map(pictures), svgs = new Map(own), files = new Map<string, string | Buffer>(), found: Loss[] = []
  const pictureAt: PictureAt = (address, called = 'styles') => {
    const before = known.get(address), [, type, how = '', text = ''] = INLINE.exec(address) ?? []
    if (before !== undefined || type === undefined) return before
    const taken = new Set(known.values())
    let file = '', n = 1
    do file = `${called}-${n++}.${endingsOf(type)[0]}`; while (taken.has(file))
    const { data, lost } = handed(`pictures/${file}`, { type, data: how.includes('base64') ? Buffer.from(text, 'base64') : bytesIn(text) })
    if (type === SVG) svgs.set(file, data.toString())
    files.set(`pictures/${file}`, data)
    found.push(...lost)
    known.set(address, file)
    return file
  }
  const readAs = (boxes: LayoutBox, uses: ReadonlyMap<string, string>) => screenOf(boxes, { frame, pictureAt, others, uses }), { screen: read, lost } = source?.parts.length ? inParts(source, layout, name, readAs) : readAs(layout, new Map())
  const { screen, faces, lost: unset } = await dressed(read, fonts, namesFor(name))
  const given = { name, screen, faces, named: values ? namedIn(screen, values) : new Map<Hex, string>(), svgs, tells }, swift = swiftFiles(given), native = reactNativeFiles(given), compose = composeFiles(given), dart = forFlutter(screen, name), flutter = flutterFiles({ ...given, screen: dart })
  const put = (all: Made['files'], folder = ''): readonly string[] => [...all].map(([file, data]) => { files.set(`${folder}${file}`, data); return `${folder}${file}` })
  files.set(SCREEN_JSON, `${JSON.stringify(screen, null, 1)}\n`).set(SCREEN_TYPES, screenTypes).set(GRADLE, gradleFile({ design: name, code: COMPOSE, files: compose.files, asks: asksOf(compose) })).set(PUBSPEC, pubspecFile(name, flutter))
  const takes = new Map<Kit, ReadonlySet<string>>([
    ['swiftui', takenBy([PACKAGE, ...put(swift.files, SWIFT)], swift)],
    ['compose', takenBy([GRADLE, ...put(compose.files, COMPOSE)], compose)],
    ['react-native', takenBy(put(native.files, REACT_NATIVE), native)],
    // Flutter has its code where it wants it, and in no folder that we name.
    ['flutter', takenBy([PUBSPEC, ...put(flutter.files)], flutter)],
    ['other', new Set([SCREEN_TYPES, ...[swift, native, compose, flutter].flatMap(one => [...takenBy([], one)])])],
  ])
  const made = new Map([...faces.values()].map(face => [`fonts/${face.file}`, face]))
  for (const [file, { family, font, licence }] of made) files.set(file, font.bytes).set(licenceFile(family), licence)
  const at = (folder: string) => (one: Loss): Loss => (one.in.includes('/') ? one : { ...one, in: `${folder}${one.in}` })
  const renamed = [...made].flatMap(([file, { family, called }]): Loss[] => (called === family ? [] : [{ in: file, what: family, outcome: 'approximated', say: `This file was made of that font and is called ${called}. A licence can keep the name of a font for the font as it was.` }]))
  const night: Loss[] = values && !frame.dark && [...values.values()].some(value => value.dark) ? [{ in: SCREEN_JSON, what: 'the colours of a dark screen', outcome: 'dropped', say: 'The code for apps has those of a light one, and shows them on a dark phone as well.' }] : []
  return {
    files, takes, asks: asksOf(swift), called: calledIn(screen), widgets: calledIn(dart), isTyped: nodesOf(screen).some(isWritten),
    lost: [...found, ...lost, ...night, ...unset, ...renamed, ...swift.lost.map(at(SWIFT)), ...native.lost.map(at(REACT_NATIVE)), ...compose.lost.map(at(COMPOSE)), ...flutter.lost],
  }
}
