// The font files that a screen is set in, and which of them draws which words.
// Every weight has a file of its own, with a name of its own: all toolkits can
// ask for that. Not all of them can move along the axes of a variable font, or
// go on to the next family for a letter that the first one does not have.
import { heldFont } from '../cut.ts'
import type { Axis, Family } from '../faces.ts'
import { type Finder, NO_LETTER, styleFor } from '../fonts.ts'
import { levelled } from '../level.ts'
import type { Loss } from '../loss.ts'
import { type Font, glyphOf, openFont } from '../sfnt.ts'
import { weightName, WEIGHTS } from './code.ts'
import { outlined, typesDrawn } from './outline.ts'
import { ownFont } from './own-font.ts'
import { type Node, nodesOf, type Run, type Screen, turned, type Type, withEach } from './screen.ts'
import { koreanSpace } from './spaces.ts'

export interface Typeface {
  readonly family: string
  /** Whether the file was made of that font, and is not the font itself. */
  readonly isMade: boolean
  /** What the file calls itself. */
  readonly postscript: string
  readonly file: string
  readonly weight: number
  /** Its weight and what else is its own among the files of the family, as a name. */
  readonly style: string
  readonly font: Font
  /** How high it has a line by itself, for letters of one px. */
  readonly tall: number
}
/** One for every way that a family is set. */
export const faceKey = ({ families: [first = ''], weight, italic, stretch, drawnFor = 0 }: Type): string => [first.toLowerCase(), weight, italic, stretch, drawnFor].join('|')

/** The room over and under the baseline that a font asks for, in em. */
function tallOf({ bytes, tables }: Font): number {
  const hhea = tables.get('hhea')!
  return (bytes.readInt16BE(hhea + 4) - bytes.readInt16BE(hhea + 6)) / bytes.readUInt16BE(tables.get('head')! + 18)
}
const WINDOWS = 3, POSTSCRIPT = 6
function postscriptOf({ bytes, tables }: Font): string {
  const name = tables.get('name')!, texts = name + bytes.readUInt16BE(name + 4)
  for (let i = 0; i < bytes.readUInt16BE(name + 2); i++) {
    const at = name + 6 + 12 * i
    if (bytes.readUInt16BE(at) !== WINDOWS || bytes.readUInt16BE(at + 6) !== POSTSCRIPT) continue
    const from = texts + bytes.readUInt16BE(at + 10)
    return Buffer.from(bytes.subarray(from, from + bytes.readUInt16BE(at + 8))).swap16().toString('utf16le')
  }
  return ''
}
/** One weight of the family, level with the other fonts of the design. A font of the author's own that does not vary goes out as it came. */
async function held(family: Family, called: string, isKorean: boolean, font: Font, { weight, italic, stretch, size, drawnFor }: Type): Promise<Pick<Typeface, 'postscript' | 'style' | 'font' | 'isMade'>> {
  const { axes, level } = family, varies = Object.keys(axes).length > 0, before = postscriptOf(font), said = before.split('-')[1] ?? weightName(weight)
  if (!varies && !level) return { postscript: before, style: said, font, isMade: false }
  const at = (axis: Axis, wanted: number) => { const range = axes[axis]; return range ? { [axis]: Math.min(Math.max(wanted, range[0]), range[1]) } : {} }
  const places = { ...at('wght', weight), ...at('wdth', stretch * 100), ...at('opsz', size) }, wide = 'wdth' in places && stretch !== 1 ? `Width${Math.round(stretch * 100)}` : ''
  const style = varies ? `${wide}${WEIGHTS.find(([one]) => one === weight)?.[1] ?? `W${weight}`}${italic ? 'Italic' : ''}${drawnFor ? `${drawnFor}pt` : ''}` : said, postscript = `${called.replace(/[^A-Za-z\d]/g, '')}-${style}`
  const one = varies ? openFont(await heldFont(font.bytes, places)) : font
  return { postscript, style, font: openFont(ownFont(one, { names: { family: called, style, postscript }, space: isKorean ? koreanSpace(one) : undefined, level: level && levelled(level) })), isMade: true }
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
const mostOf = (sizes: Sizes): number => [...Map.groupBy(sizes, n => n).values()].toSorted((a, b) => b.length - a.length)[0]![0]!

/** The families of a list that draw some words, in the order in which they are asked for a letter. */
interface Stack { readonly name: string; readonly family: Family; readonly font: Font }
const drawnBy = (stack: readonly Stack[], letter: string): Stack | undefined => stack.find(({ font }) => glyphOf(font, letter))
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

export interface Dressed { readonly screen: Screen; readonly faces: ReadonlyMap<string, Typeface>; readonly lost: readonly Loss[] }
/** The screen with every run in one font, and the words of its drawings as strokes. `calls` gives a font that was changed the name that it has from then on. */
export async function dressed(screen: Screen, fonts: Finder, calls: (family: Family) => string = family => family.family): Promise<Dressed> {
  const nodes = nodesOf(screen), lost: Loss[] = [], stacks = new Map<string, Promise<readonly Stack[]>>()
  const stackKey = ({ families: all, weight, italic }: Type) => [weight, italic, ...all].join('|')
  const asked = nodes.flatMap(node => (node.is === 'words' ? node.runs.map(({ text, type }) => ({ text, type })) : node.is === 'field' ? [{ text: node.value + node.hint, type: node.type }] : node.is === 'drawing' ? typesDrawn(node.svg) : []))
  // A page that does not say its language is in the one that its words are in.
  const isKorean = screen.lang ? /^ko\b/i.test(screen.lang) : asked.some(({ text }) => /\p{Script=Hangul}/u.test(text))
  for (const [key, all] of Map.groupBy(asked, ({ type }) => stackKey(type))) stacks.set(key, (async () => {
    const { families: names, weight, italic } = all[0]!.type, stack: Stack[] = []
    let left = [...new Set(all.map(({ text }) => text).join(''))].filter(letter => !NO_LETTER.test(letter))
    for (const name of names) {
      if (stack.length && !left.length) break
      const family = fonts.familyOf(name), font = family && await fonts.find(family, styleFor(family, { weight, italic }))
      if (family && font) { stack.push({ name, family, font }); left = left.filter(letter => !glyphOf(font, letter)) }
    }
    return stack
  })())
  const ready = new Map(await Promise.all([...stacks].map(async ([key, stack]) => [key, await stack] as const))), stackOf = (type: Type) => ready.get(stackKey(type)) ?? []

  // -- Every run in one font, and a file for every way that it is set. --
  const spelled = (node: Node): Node => { const all = withEach(node, spelled); return all.is === 'words' ? { ...all, runs: all.runs.flatMap(run => split(run, stackOf(run.type))) } : all }
  const spoken = turned(screen, spelled)
  const wornBy = (all: Screen): readonly Type[] => nodesOf(all).flatMap(node => (node.is === 'words' ? node.runs.map(run => run.type) : node.is === 'field' ? [node.type] : node.is === 'drawing' ? typesDrawn(node.svg).flatMap(({ text, type }) => [...new Set([...text].flatMap(letter => drawnBy(stackOf(type), letter)?.name ?? []))].map(name => only(type, name))) : []))
  const inRange = (type: Type): number | undefined => { const range = fonts.familyOf(type.families[0] ?? '')?.axes.opsz; return range && Math.min(Math.max(type.size, range[0]), range[1]) }
  const cuts = new Map([...Map.groupBy(wornBy(spoken), faceKey)].map(([key, all]) => [key, cutsOf(all.flatMap(type => inRange(type) ?? []))] as const))
  const cut = (type: Type): Type => { const size = inRange(type), at = size === undefined ? 0 : cuts.get(faceKey(type))?.findIndex(sizes => sizes.includes(size)) ?? 0; return at > 0 ? { ...type, drawnFor: Math.round(mostOf(cuts.get(faceKey(type))![at]!)) } : type }
  const fitted = (node: Node): Node => { const all = withEach(node, fitted); return all.is === 'words' ? { ...all, runs: all.runs.map(run => ({ ...run, type: cut(run.type) })) } : all.is === 'field' ? { ...all, type: cut(all.type) } : all }
  const said = turned(spoken, fitted), worn = wornBy(said).map(type => (type.drawnFor === undefined ? cut(type) : type))
  const faces = new Map((await Promise.all([...Map.groupBy(worn, faceKey)].map(async ([key, all]): Promise<readonly (readonly [string, Typeface])[]> => {
    // Letters drawn for one size serve all of them best at the one that most are in.
    const type = [...Map.groupBy(all, t => t.size).values()].toSorted((a, b) => b.length - a.length)[0]![0]!, family = fonts.familyOf(type.families[0] ?? ''), whole = family && await fonts.find(family, styleFor(family, type))
    if (!whole) { lost.push({ in: 'fonts/', what: `${type.families[0] ?? 'a font'} ${type.weight}`, outcome: 'approximated', say: 'Its file is not in the font folder, so these words are set in the font of the system.' }); return [] }
    const { postscript, style, font, isMade } = await held(family, calls(family), isKorean, whole, type)
    return [[key, { family: family.family, postscript, file: `${postscript}.${font.bytes.toString('latin1', 0, 4) === 'OTTO' ? 'otf' : 'ttf'}`, weight: type.weight, style, isMade, font, tall: tallOf(font) }]]
  }))).flat())

  const stroked = (node: Node): Node => { const all = withEach(node, stroked); return all.is === 'drawing' ? { ...all, svg: outlined(all.svg, (type, letter) => { const one = drawnBy(stackOf(type), letter); return one && faces.get(faceKey(cut(only(type, one.name))))?.font }) } : all }
  const done = turned(said, stroked)
  for (const node of nodesOf(done)) if (node.is === 'drawing' && node.svg.includes('<text')) lost.push({ in: 'screen.json', what: `${node.mark ?? 'a drawing'}: words in a drawing`, outcome: 'approximated', say: 'No font of the design has some of their letters, so they are left to the font of the system.' })
  return { screen: done, faces, lost }
}
