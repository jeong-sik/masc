// The font files that a screen is set in, and which of them draws which words.
// Every weight has a file of its own, with a name of its own: all toolkits can
// ask for that. Not all of them can move along the axes of a variable font, or
// go on to the next family for a letter that the first one does not have.
// In a page the first family of a list leads: it draws the spaces and says how
// high a line is, also where another one draws all the letters. So the file of
// that other one has both from it.
import { heldFont } from '../cut.ts'
import type { Axis, Family } from '../faces.ts'
import { type Finder, type Found, NO_LETTER } from '../fonts.ts'
import { levelled } from '../level.ts'
import type { Loss } from '../loss.ts'
import { axesOf, type Font, type FontFile, glyphOf, isFile, openFont } from '../sfnt.ts'
import { naming, weightName, WEIGHTS } from './code.ts'
import { outlined, typesDrawn } from './outline.ts'
import { type Own, ownFont } from './own-font.ts'
import { type Face, type Node, nodesOf, type Run, type Screen, turned, type Type, withEach } from './screen.ts'
import { type Choice, isChoice, isLettered } from './seen.ts'
import { spaceOf } from './spaces.ts'

export interface Typeface {
  readonly family: string
  /** What the file calls its family. A font that was changed can have another name than the one it was made of. */
  readonly called: string
  /** What the file calls itself. */
  readonly postscript: string
  /** Its name in the folder of the fonts, which no other of them has. */
  readonly file: string
  readonly licence: Buffer
  readonly weight: number
  /** Its weight and what else is its own among the files of the family, as a name. */
  readonly style: string
  readonly font: FontFile
  /** How far it goes above and below the line that its letters stand on, for letters of one px. */
  readonly above: number
  readonly below: number
}
const setKey = ({ families: [first = ''], weight, italic, stretch }: Type): string => [first.toLowerCase(), weight, italic, stretch].join('|')
/** One for every way that a family is set. */
export const faceKey = (type: Type): string => `${setKey(type)}|${type.drawnFor ?? 0}`

interface Room { readonly above: number; readonly below: number }
/** The room over and under the baseline that a font asks for, in em. None for one that does not say it. */
function roomOf({ bytes, tables }: Font): Room | undefined {
  const hhea = tables.get('hhea'), head = tables.get('head')
  if (hhea === undefined || head === undefined) return undefined
  const em = bytes.readUInt16BE(head + 18)
  return { above: bytes.readInt16BE(hhea + 4) / em, below: -bytes.readInt16BE(hhea + 6) / em }
}
const WINDOWS = 3, POSTSCRIPT = 6
function postscriptOf({ bytes, tables }: Font): string {
  const name = tables.get('name')
  if (name === undefined) return ''
  const texts = name + bytes.readUInt16BE(name + 4)
  for (let i = 0; i < bytes.readUInt16BE(name + 2); i++) {
    const at = name + 6 + 12 * i
    if (bytes.readUInt16BE(at) !== WINDOWS || bytes.readUInt16BE(at + 6) !== POSTSCRIPT) continue
    const from = texts + bytes.readUInt16BE(at + 10)
    return Buffer.from(bytes.subarray(from, from + bytes.readUInt16BE(at + 8))).swap16().toString('utf16le')
  }
  return ''
}
/** A font that goes along to a phone, or why it stays behind. */
type Goes = { readonly font: FontFile; readonly licence: Buffer; readonly room: Room } | { readonly stays: string }
function goesAs({ font, licence }: Found): Goes {
  const room = roomOf(font)
  if (!isFile(font)) return { stays: 'It came as WOFF2, the form for web pages. As a TTF or an OTF it goes along.' }
  if (!licence) return { stays: 'Its licence is not in the font folder.' }
  return room ? { font, licence, room } : { stays: 'It does not say how high its lines are.' }
}

const varies = ({ axes }: Family): boolean => Object.keys(axes).length > 0
/** A font that varies, held where words of that type have it. */
async function heldFor(family: Family, font: FontFile, { weight, stretch, size }: Type): Promise<FontFile> {
  const at = (axis: Axis, wanted: number) => { const range = family.axes[axis]; return range ? { [axis]: Math.min(Math.max(wanted, range[0]), range[1]) } : {} }
  return varies(family) && axesOf(font).length ? openFont(await heldFont(font.bytes, { ...at('wght', weight), ...at('wdth', stretch * 100), ...at('opsz', size) })) : font
}
/** What all words of a list have from its first font, for letters of one px. */
type Lead = Pick<Own, 'above' | 'below' | 'space'>
function leadOf({ level }: Family, font: Font, isKorean: boolean): Lead | undefined {
  const { scale } = level ? levelled(level) : { scale: 1 }, room = level ? levelled(level) : roomOf(font), space = spaceOf(font, isKorean)
  return room && { above: scale * room.above, below: scale * room.below, space: space === undefined ? undefined : scale * space }
}
const lettersOf = (name: string): string => name.replace(/[^A-Za-z\d]/g, '')
/** One weight of the family, level with the other fonts of the design. A font of the author's own that does not vary goes out as it came, unless it says no name: a phone asks for it by that. */
function madeOf({ family, axes, level }: Family, called: string, font: FontFile, isHeld: boolean, { weight, italic, stretch, drawnFor }: Type, lead: Lead): Pick<Typeface, 'called' | 'postscript' | 'style' | 'font'> {
  const before = postscriptOf(font), said = lettersOf(before.split('-')[1] ?? '') || weightName(weight)
  if (!isHeld && !level && before) return { called: family, postscript: before, style: said, font }
  const wide = axes.wdth && stretch !== 1 ? `Width${Math.round(stretch * 100)}` : ''
  const style = isHeld ? `${wide}${WEIGHTS.find(([one]) => one === weight)?.[1] ?? `W${weight}`}${italic ? 'Italic' : ''}${drawnFor ? `${drawnFor}pt` : ''}` : said, postscript = `${lettersOf(called)}-${style}`
  return { called, postscript, style, font: openFont(ownFont(font, { names: { family: called, style, postscript }, scale: level ? levelled(level).scale : 1, ...lead })) }
}

type Made = Omit<Typeface, 'file'>
/** What a path of a release can have, and no more letters than a font has in its name. */
const PATH = /^[\w-][\w.-]{0,62}$/
/** Each in a file that is called as the font calls itself. Some that people upload have a name that is no path, or two of them the same one. */
function filed(all: readonly (readonly [string, Made])[]): ReadonlyMap<string, Typeface> {
  const files: Typeface[] = [], once = naming()
  return new Map(all.map(([key, one]) => {
    const { bytes } = one.font, same = files.find(({ font }) => font.bytes.equals(bytes))
    const named = () => `${once(PATH.test(one.postscript) ? one.postscript : `${lettersOf(one.called) || 'Font'}-${one.style}`)}.${bytes.toString('latin1', 0, 4) === 'OTTO' ? 'otf' : 'ttf'}`
    const face: Typeface = { ...one, file: same?.file ?? named() }
    if (!same) files.push(face)
    return [key, face] as const
  }))
}

/** Sizes this near each other are served by the same letters. */
const NEAR = 1.6
type Sizes = readonly number[]
/** Some fonts draw their letters in another way for each size. These are the sizes that share a file, those of the most words first. */
function cutsOf(sizes: Sizes): readonly Sizes[] {
  const all: number[][] = []
  for (const size of sizes.toSorted((a, b) => a - b)) { const last = all.at(-1); if (last && size <= last[0]! * NEAR) last.push(size); else all.push([size]) }
  return all.toSorted((a, b) => b.length - a.length)
}
/** The one that comes most often. */
const mostOf = <T>(all: readonly T[]): T | undefined => [...Map.groupBy(all, one => one).values()].toSorted((a, b) => b.length - a.length)[0]?.[0]

/** The families of a list that draw some words, in the order in which they are asked for a letter. One that stays behind draws none, and can still lead the others. */
interface Stack { /** That of the family, where a page can call it by another. */ readonly name: string; readonly family: Family; readonly font: Font; readonly goes: Goes }
const drawnBy = (stack: readonly Stack[], letter: string): Stack | undefined => stack.find(({ goes }) => 'font' in goes && glyphOf(goes.font, letter))
const only = (type: Type, name: string): Type => ({ ...type, families: [name, ...type.families.filter(other => other !== name)] })
/** One run for every font that draws some of it. A space goes with the words before it. */
function split(run: Run, stack: readonly Stack[]): readonly Run[] {
  const all: { name: string | undefined; text: string }[] = []
  for (const letter of run.text) {
    const name = NO_LETTER.test(letter) ? undefined : drawnBy(stack, letter)?.name, last = all.at(-1)
    if (last && (name === undefined || last.name === undefined || last.name === name)) { last.text += letter; last.name ??= name } else all.push({ name, text: letter })
  }
  return all.map(({ name, text }) => ({ ...run, text, type: name === undefined ? run.type : only(run.type, name) }))
}
/** What a component is given stays one run, since nobody knows its words. It says every font that draws some of those that it is given on the page. */
function together({ letters = '', ...run }: Run, stack: readonly Stack[]): Run {
  const drawn = new Set([...letters].flatMap(letter => (NO_LETTER.test(letter) ? [] : drawnBy(stack, letter) ?? []))), [first, ...others] = stack.filter(one => drawn.has(one)).map(one => only(run.type, one.name))
  return first ? { ...run, type: first, ...(others.length ? { also: others } : {}) } : run
}

/** All that a list can say: what is chosen, and what it offers. */
const saidIn = ({ value, offers = [], letters = '' }: Choice): string => [value, ...offers.map(({ text }) => text), letters].join('')

/** What the files are called that are made of the families that a screen wears. */
export type Names = (worn: readonly (readonly [family: Family, licence: Buffer])[]) => ReadonlyMap<Family, string>
export interface Dressed { readonly screen: Screen; readonly faces: ReadonlyMap<string, Typeface>; readonly lost: readonly Loss[] }
/** The screen with every run in one font, and the words of its drawings as strokes. */
export async function dressed(screen: Screen, fonts: Finder, names: Names): Promise<Dressed> {
  const nodes = nodesOf(screen), lost = new Map<string, Loss>(), stackKey = ({ families: all, weight, italic }: Type) => [weight, italic, ...all].join('|')
  const tell = (family: string, weight: number, say: string) => { const what = `${family} ${weight}`; lost.set(what, { in: 'fonts/', what, outcome: 'approximated', say }) }
  const asked = nodes.flatMap(node => (node.is === 'words' ? node.runs.map(({ text, type }) => ({ text, type })) : isLettered(node) ? [{ text: isChoice(node) ? saidIn(node) : node.value + node.hint, type: node.type }] : node.is === 'drawing' ? typesDrawn(node.svg) : []))
  // A page that does not say its language is in the one that its words are in.
  const isKorean = screen.lang ? /^ko\b/i.test(screen.lang) : asked.some(({ text }) => /\p{Script=Hangul}/u.test(text))
  const once = <T>(all: Map<string, Promise<T>>, key: string, come: () => Promise<T>): Promise<T> => { const one = all.get(key) ?? come(); all.set(key, one); return one }
  const found = new Map<string, Promise<Found | undefined>>(), findFor = (family: Family, type: Type) => once(found, [family.family, type.weight, type.italic].join('|'), () => fonts.find(family, type))
  const ready = new Map(await Promise.all([...Map.groupBy(asked, ({ type }) => stackKey(type))].map(async ([key, all]) => {
    const { type } = all[0]!, stack: Stack[] = []
    let left = [...new Set(all.map(({ text }) => text).join(''))].filter(letter => !NO_LETTER.test(letter))
    for (const name of type.families) {
      if (stack.length && !left.length) break
      const family = fonts.familyOf(name), one = family && await findFor(family, type)
      if (!family || !one) continue
      const goes = goesAs(one)
      stack.push({ name: family.family, family, font: one.font, goes })
      if ('font' in goes) left = left.filter(letter => !glyphOf(goes.font, letter))
    }
    return [key, { type, stack }] as const
  })))
  const stackOf = (type: Type): readonly Stack[] => ready.get(stackKey(type))?.stack ?? []
  for (const { type, stack } of ready.values()) for (const { family: { family }, goes } of stack) if ('stays' in goes) tell(family, type.weight, `${goes.stays} The next font of its list that has them draws its words, or else that of the system.`)

  // -- Every run in one font, and a file for every way that it is set. --
  const drawing = (text: string, type: Type): readonly Stack[] => [...text].flatMap(letter => (NO_LETTER.test(letter) ? [] : drawnBy(stackOf(type), letter) ?? []))
  /** What is written in a field has one font, which is the one of most of its letters. */
  const mainly = (text: string, type: Type): Type => { const name = mostOf(drawing(text, type).map(one => one.name)) ?? stackOf(type).find(({ goes }) => 'font' in goes)?.name; return name === undefined ? type : only(type, name) }
  /** Somebody chooses other words of a list, so it says every font that draws some of them. */
  const offering = (list: Choice): Node => { const { letters, ...node } = list, { type, also } = together({ text: node.value, type: node.type, letters: saidIn(list) }, stackOf(node.type)); return { ...node, type, ...(also ? { also } : {}) } }
  const spelled = (node: Node): Node => {
    const all = withEach(node, spelled)
    return all.is === 'words' ? { ...all, runs: all.runs.flatMap(run => (run.letters === undefined ? split(run, stackOf(run.type)) : [together(run, stackOf(run.type))])) } : isChoice(all) ? offering(all) : all.is === 'field' ? { ...all, type: mainly(all.value || all.hint, all.type) } : all
  }
  /** The family that leads the words of a file. Where those of several do, it is the one of most letters. */
  const leaders = new Map([...Map.groupBy(asked.flatMap(({ text, type }) => drawing(text, type).map(({ name }) => ({ key: setKey(only(type, name)), first: stackOf(type)[0]!.family }))), one => one.key)].map(([key, all]) => [key, mostOf(all.map(one => one.first))] as const))
  const spoken = turned(screen, spelled)
  const writtenIn = (node: Node): readonly Type[] => (node.is === 'words' ? node.runs.map(run => run.type) : isLettered(node) ? [node.type, ...node.also ?? []] : [])
  const wornBy = (all: Screen): readonly Type[] => nodesOf(all).flatMap(node => (node.is === 'drawing' ? typesDrawn(node.svg).flatMap(({ text, type }) => [...new Set([...text].flatMap(letter => drawnBy(stackOf(type), letter)?.name ?? []))].map(name => only(type, name))) : writtenIn(node)))
  const inRange = (type: Type): number | undefined => { const range = fonts.familyOf(type.families[0] ?? '')?.axes.opsz; return range && Math.min(Math.max(type.size, range[0]), range[1]) }
  const cuts = new Map([...Map.groupBy(wornBy(spoken), faceKey)].map(([key, all]) => [key, cutsOf(all.flatMap(type => inRange(type) ?? []))] as const))
  const cut = (type: Type): Type => { const size = inRange(type), at = size === undefined ? 0 : cuts.get(faceKey(type))?.findIndex(sizes => sizes.includes(size)) ?? 0; return at > 0 ? { ...type, drawnFor: Math.round(mostOf(cuts.get(faceKey(type))![at]!)!) } : type }
  const fitted = (node: Node): Node => { const all = withEach(node, fitted); return all.is === 'words' ? { ...all, runs: all.runs.map(run => ({ ...run, type: cut(run.type), ...(run.also ? { also: run.also.map(cut) } : {}) })) } : all.is === 'field' ? { ...all, type: cut(all.type), ...(all.also ? { also: all.also.map(cut) } : {}) } : all }
  const said = turned(spoken, fitted), worn = wornBy(said).map(type => (type.drawnFor === undefined ? cut(type) : type)), families = new Set(worn.map(type => fonts.familyOf(type.families[0] ?? '')))
  const called = names([...new Map([...ready.values()].flatMap(({ stack }) => stack.flatMap(({ family, goes }) => ('font' in goes && families.has(family) ? [[family, goes.licence] as const] : []))))])

  const held = new Map<string, Promise<FontFile>>(), heldIn = (family: Family, font: FontFile, type: Type) => once(held, [family.family, type.weight, type.italic, type.stretch, family.axes.opsz ? type.size : 0].join('|'), () => heldFor(family, font, type))
  /** The font that leads, to measure it. That can be done as well with one that stays behind. */
  const seenIn = async (family: Family, type: Type): Promise<Font | undefined> => { const one = await findFor(family, type); return one && isFile(one.font) ? heldIn(family, one.font, type).catch(() => one.font) : one?.font }
  /** The file that draws words of that type, or why there is none. */
  const madeFor = async (type: Type): Promise<Made | string> => {
    const family = fonts.familyOf(type.families[0] ?? ''), one = family && await findFor(family, type)
    if (!family || !one) return 'Its file is not in the font folder.'
    const goes = goesAs(one)
    if ('stays' in goes) return goes.stays
    try {
      const own = await heldIn(family, goes.font, type), first = leaders.get(setKey(type)) ?? family, lead = leadOf(first, await seenIn(first, type) ?? own, isKorean) ?? { ...goes.room, space: undefined }
      const made = madeOf(family, called.get(family) ?? family.family, own, own !== goes.font, type, lead), { above, below } = roomOf(made.font) ?? goes.room
      return { ...made, family: family.family, licence: goes.licence, weight: type.weight, above, below }
    } catch (problem) { return `No file for phones could be made of it: ${problem instanceof Error ? problem.message : String(problem)}.` }
  }
  // Letters drawn for one size serve all of them best at the one that most are in.
  const came = await Promise.all([...Map.groupBy(worn, faceKey)].map(async ([key, all]) => { const type = [...Map.groupBy(all, t => t.size).values()].toSorted((a, b) => b.length - a.length)[0]![0]!; return { key, type, made: await madeFor(type) } }))
  for (const { type, made } of came) if (typeof made === 'string') tell(type.families[0] ?? 'a font', type.weight, `${made} These words are set in the font of the system.`)
  const faces = filed(came.flatMap(({ key, made }) => (typeof made === 'string' ? [] : [[key, made] as const])))

  const stroked = (node: Node): Node => { const all = withEach(node, stroked); return all.is === 'drawing' ? { ...all, svg: outlined(all.svg, (type, letter) => { const one = drawnBy(stackOf(type), letter); return one && faces.get(faceKey(cut(only(type, one.name))))?.font }) } : all }
  const done = turned(said, stroked)
  for (const node of nodesOf(done)) if (node.is === 'drawing' && node.svg.includes('<text')) { const what = `${node.mark ?? 'a drawing'}: words in a drawing`; lost.set(what, { in: 'screen.json', what, outcome: 'approximated', say: 'No font of the design has some of their letters, so they are left to the font of the system.' }) }
  const thousandth = (n: number) => Math.round(n * 1000) / 1000
  // The words of a drawing are strokes now, so nobody asks for a font that only those had.
  const written = new Set(nodesOf(done).flatMap(writtenIn).map(faceKey)), needed = new Map([...faces].filter(([key]) => written.has(key)))
  const listed = came.flatMap(({ key, type: { families: [family = ''], weight, stretch, italic, drawnFor } }): Face[] => { const face = needed.get(key); return face ? [{ file: face.file, family, weight, stretch, italic, ...(drawnFor === undefined ? {} : { drawnFor }), above: thousandth(face.above), below: thousandth(face.below) }] : [] })
  return { screen: { ...done, fonts: listed }, faces: needed, lost: [...lost.values()] }
}
