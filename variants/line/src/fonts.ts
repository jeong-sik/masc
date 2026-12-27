// The fonts a sheet carries. A drawing cannot reach the network, so its fonts
// are put inside it, cut down here to the letters of each sheet. They are taken
// from a folder of whole files, which `fetch` fills. Nothing in this module
// reaches the network: a font that is not in the folder is told as missing.
import { createHash, randomUUID } from 'node:crypto'
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import type { Cut } from './compose.ts'
import { cutFont, toWoff2Aside } from './cut.ts'
import type { Used } from './eyes/cuts.ts'
import { families, type Family } from './faces.ts'
import { type Font, fontOf, glyphOf } from './sfnt.ts'

/** One file of a family: a single weight, or all of them where the font varies. */
export interface Style { readonly weight: string; readonly italic: boolean }
interface Kept extends Style { readonly file: string }
/** What the folder holds of each family. */
type Index = Record<string, Kept[]>
const isKept = (one: unknown): one is Kept => typeof one === 'object' && one !== null
  && 'weight' in one && typeof one.weight === 'string' && 'italic' in one && typeof one.italic === 'boolean' && 'file' in one && typeof one.file === 'string'

/** An index that was damaged tells of nothing, so that its fonts are fetched again and it is written anew. */
function indexIn(text: string): Index {
  let told: unknown
  try { told = JSON.parse(text) } catch { return {} }
  const rows = typeof told === 'object' && told !== null ? Object.entries(told) : []
  return Object.fromEntries(rows.map(([family, kept]) => [family, Array.isArray(kept) ? kept.filter(isKept) : []]))
}

export interface Unfetched { readonly family: string; readonly why: string }
/** Hangul that a font with other Hangul does not have, so that the next font of its list draws it. */
export interface Lacking { readonly family: string; readonly letters: string }
/** Letters that no font has which comes with the page. `first` is the font that they ask for before all others, and `last` the last one of its list that is here. */
export interface Unheld { readonly first: string; readonly last: string; readonly letters: string }
/** `unfetched` names the families that Google Fonts serves and the folder does not hold. */
export interface Worn { readonly cuts: readonly Cut[]; readonly unfetched: readonly Unfetched[]; readonly lacking: readonly Lacking[]; readonly unheld: readonly Unheld[] }

/** Nothing is seen of most of these, and an emoji has a font of its own. */
const NO_LETTER = /[\p{C}\p{Z}\p{Default_Ignorable_Code_Point}\p{Emoji_Presentation}]/u
/** What is `left` of the letters once every font of their list was asked. One that did not come may have them. */
export function unheldIn({ stack: [first = ''] }: Used, left: readonly string[], { cuts, unfetched }: Pick<Worn, 'cuts' | 'unfetched'>): Unheld[] {
  const letters = left.filter(letter => !NO_LETTER.test(letter)).join(''), last = cuts.at(-1)
  return last && letters && !unfetched.length ? [{ first, last: last.family, letters }] : []
}

/** A font with the letters of one drawing alone, and those of them that it does not have. */
interface Trimmed { readonly data: Buffer; readonly lacks: ReadonlySet<string> }

export interface FontStore {
  /** The fonts that draw these words, cut down to these letters, unless the drawing is `over`. A family that is not served is passed over. */
  wear(used: Used, letters: ReadonlySet<string>, axes: readonly string[], over?: AbortSignal): Promise<Worn>
}

/** A font as it came, only packed for the web, and the text that has to go wherever it goes. */
export interface Whole { readonly data: Buffer; readonly licence: Buffer }
/** Where a design that leaves takes its fonts from. */
export interface WholeFonts {
  /** None when the font or its licence is not there. */
  whole(family: string, style: Style): Promise<Whole | undefined>
}

/** The folder, for the one who fills it. */
export interface FontFolder extends FontStore, WholeFonts {
  /** A missing, damaged or unreadable font can be fetched again. */
  find(family: Family, style: Style): Promise<Font | undefined>
  add(family: Family, style: Style, font: Font, licence: string | undefined): Promise<void>
  /** Why a family did not come, for whoever asks for it next. */
  miss(family: Family, why: string): void
}

const REGULAR = 400, MEDIUM = 500
/** The one CSS takes for a weight: level or lighter below 400, level or heavier above 500, and up to 500 first between them. */
export function weightFor(weights: readonly number[], wanted: number): number {
  const up = weights.filter(w => w >= wanted).sort((a, b) => a - b), down = weights.filter(w => w < wanted).sort((a, b) => b - a)
  const order = wanted > MEDIUM ? [...up, ...down] : wanted < REGULAR ? [...up.filter(w => w === wanted), ...down, ...up] : [...up.filter(w => w <= MEDIUM), ...down, ...up]
  return order[0]!
}

export function styleFor(family: Family, { weight, italic }: Pick<Used, 'weight' | 'italic'>): Style {
  // Molle has one file, which leans, and a browser sets every word in it.
  if (!family.weights.length) return { weight: String(REGULAR), italic: true }
  return { weight: family.axes.wght ? family.axes.wght.join(' ') : String(weightFor(family.weights, weight)), italic: italic && family.italic }
}

export const same = (a: Style, b: Style): boolean => a.weight === b.weight && a.italic === b.italic

/** A letter of another script than those that a family is known to have. */
const NOT_LATIN = /[^\P{L}\p{Script=Latin}]/u, NOT_KOREAN = /[^\P{L}\p{Script=Latin}\p{Script=Hangul}]/u
/** The weight that these words are drawn in when their style asks a family for this one. None where another family may draw them. */
export function weightIn(family: Family, words: string, wanted: number): number | undefined {
  if ((family.korean ? NOT_KOREAN : NOT_LATIN).test(words)) return undefined
  const [low, high = low] = styleFor(family, { weight: wanted, italic: false }).weight.split(' ').map(Number)
  return Math.min(Math.max(wanted, low!), high!)
}

const NOT_HERE = 'it is not in the font folder'
const HANGUL = /[가-힣]/
const digest = (data: Buffer) => createHash('sha256').update(data).digest('hex')

export function openFonts(folder: string): FontFolder {
  // Read anew each time: another program can have filled the folder since.
  const read = (): Promise<Index> => readFile(join(folder, 'fonts.json'), 'utf8')
    .then(indexIn, (problem: NodeJS.ErrnoException) => { if (problem.code === 'ENOENT') return {}; throw problem })
  const write = async (name: string, data: Buffer | string) => {
    const stage = join(folder, `.${name}.${randomUUID()}`)
    try {
      await writeFile(stage, data)
      await rename(stage, join(folder, name))
    } catch (problem) {
      await rm(stage, { force: true }).catch(() => undefined)
      throw problem
    }
  }
  const missed = new Map<string, string>()
  // Two files that come at once are entered one after the other. When another
  // program enters one at the same moment, one of the two is lost and is
  // fetched again the next time.
  let entering: Promise<void> = Promise.resolve()
  const enter = (family: string, one: Kept): Promise<void> => {
    const done = entering.then(async () => {
      const index = await read()
      await write('fonts.json', JSON.stringify({ ...index, [family]: [...(index[family] ?? []).filter(k => !same(k, one)), one] }))
    })
    entering = done.catch(() => undefined)
    return done
  }

  const find = async (family: Family, style: Style): Promise<Font | undefined> => {
    const kept = (await read())[family.family]?.find(k => same(k, style))
    const data = kept && await readFile(join(folder, kept.file)).catch(() => undefined)
    // An error page saved under its own digest also passes the name check.
    return data && kept.file === `${digest(data)}.ttf` ? fontOf(data) : undefined
  }

  // A sheet is set in many weights that come from one file. The letters are
  // those of one drawing, and what was cut for it goes when they do.
  const trimmed = new WeakMap<ReadonlySet<string>, Map<string, Promise<Trimmed | undefined>>>()
  const trim = (family: Family, style: Style, letters: ReadonlySet<string>, axes: readonly string[]): Promise<Trimmed | undefined> => {
    const done = trimmed.get(letters) ?? new Map<string, Promise<Trimmed | undefined>>(), key = [family.family, style.weight, style.italic, ...axes].join('|')
    const one = done.get(key) ?? find(family, style).then(async font => {
      if (!font) return undefined
      return { data: await cutFont(font.bytes, letters, axes), lacks: new Set([...letters].filter(letter => !glyphOf(font, letter))) }
    })
    trimmed.set(letters, done.set(key, one))
    return one
  }

  return {
    find,
    async add(family, style, { bytes: data }, licence) {
      const file = `${digest(data)}.ttf`
      await mkdir(folder, { recursive: true })
      await write(file, data)
      if (licence) await write(`${family.family}.licence.txt`, licence)
      await enter(family.family, { ...style, file })
    },
    miss(family, why) { missed.set(family.family, why) },
    async wear(used, letters, axes, over) {
      const cuts: Cut[] = [], unfetched: Unfetched[] = [], lacking: Lacking[] = []
      let left = [...used.letters]
      for (const name of used.stack) {
        const family = families.get(name.toLowerCase())
        // A later family is needed only for letters that no earlier one has.
        if (!left.length) break
        if (!family) continue
        over?.throwIfAborted()
        const style = styleFor(family, used), one = await trim(family, style, letters, axes)
        if (!one) { unfetched.push({ family: family.family, why: missed.get(family.family) ?? NOT_HERE }); continue }
        cuts.push({ family: family.family, ...style, stretch: family.axes.wdth?.map(w => `${w}%`).join(' '), level: family.level, data: one.data })
        left = left.filter(letter => one.lacks.has(letter))
        const hangul = family.korean ? left.filter(letter => HANGUL.test(letter)).join('') : ''
        if (hangul) lacking.push({ family: family.family, letters: hangul })
      }
      return { cuts, unfetched, lacking, unheld: unheldIn(used, left, { cuts, unfetched }) }
    },
    async whole(name, style) {
      const at = (file: string) => readFile(join(folder, file)).catch(() => undefined), family = families.get(name.toLowerCase())
      const font = family && await find(family, style), licence = family && await at(`${family.family}.licence.txt`)
      if (!font || !licence) return undefined
      // Packing takes seconds, so it is done once for each font.
      const file = `${digest(font.bytes)}.woff2`, before = await at(file), data = before ?? await toWoff2Aside(font.bytes)
      if (!before) await write(file, data)
      return { data, licence }
    },
  }
}
