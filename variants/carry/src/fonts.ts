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
import { glyphOf, openFont } from './sfnt.ts'

/** One file of a family: a single weight, or all of them where the font varies. */
export interface Style { readonly weight: string; readonly italic: boolean }
interface Kept extends Style { readonly file: string }
/** What the folder holds of each family. */
type Index = Record<string, Kept[]>

export interface Unfetched { readonly family: string; readonly why: string }
/** Hangul that a font with other Hangul does not have, so that the next font of its list draws it. */
export interface Lacking { readonly family: string; readonly letters: string }
/** `unfetched` names the families that Google Fonts serves and the folder does not hold. */
export interface Worn { readonly cuts: readonly Cut[]; readonly unfetched: readonly Unfetched[]; readonly lacking: readonly Lacking[] }

export interface FontStore {
  /** The fonts that draw these words, cut down to these letters. A family that is not served is passed over. */
  wear(used: Used, letters: ReadonlySet<string>, axes: readonly string[]): Promise<Worn>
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
  /** The whole file of a style. None when it is not there, or is not what was put there. */
  find(family: Family, style: Style): Promise<Buffer | undefined>
  /** Puts a file there, with the licence that goes wherever it goes. */
  add(family: Family, style: Style, data: Buffer, licence: string | undefined): Promise<void>
  /** Why a family did not come, for whoever asks for it next. */
  miss(family: Family, why: string): void
}

/** The one CSS takes for a weight: level or lighter below 400, level or heavier above 500, and up to 500 first between them. */
export function weightFor(weights: readonly number[], wanted: number): number {
  const up = weights.filter(w => w >= wanted).sort((a, b) => a - b), down = weights.filter(w => w < wanted).sort((a, b) => b - a)
  const REGULAR = 400, MEDIUM = 500
  const order = wanted > MEDIUM ? [...up, ...down] : wanted < REGULAR ? [...up.filter(w => w === wanted), ...down, ...up] : [...up.filter(w => w <= MEDIUM), ...down, ...up]
  return order[0]!
}

export const styleFor = (family: Family, { weight, italic }: Pick<Used, 'weight' | 'italic'>): Style =>
  ({ weight: family.axes.wght ? family.axes.wght.join(' ') : String(weightFor(family.weights, weight)), italic: italic && family.italic })

export const same = (a: Style, b: Style): boolean => a.weight === b.weight && a.italic === b.italic

const NOT_HERE = 'it is not in the font folder'
const HANGUL = /[가-힣]/
const digest = (data: Buffer) => createHash('sha256').update(data).digest('hex')

export function openFonts(folder: string): FontFolder {
  // Read anew each time: another program can have filled the folder since.
  const read = (): Promise<Index> => readFile(join(folder, 'fonts.json'), 'utf8')
    .then(t => JSON.parse(t) as Index, (problem: NodeJS.ErrnoException) => { if (problem.code === 'ENOENT') return {}; throw problem })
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

  const find = async (family: Family, style: Style): Promise<Buffer | undefined> => {
    const kept = (await read())[family.family]?.find(k => same(k, style))
    const data = kept && await readFile(join(folder, kept.file)).catch(() => undefined)
    // A file is called by its digest, so one that was damaged shows.
    return data && kept.file === `${digest(data)}.ttf` ? data : undefined
  }

  return {
    find,
    async add(family, style, data, licence) {
      const file = `${digest(data)}.ttf`
      await mkdir(folder, { recursive: true })
      await write(file, data)
      if (licence) await write(`${family.family}.licence.txt`, licence)
      await enter(family.family, { ...style, file })
    },
    miss(family, why) { missed.set(family.family, why) },
    async wear(used, letters, axes) {
      const cuts: Cut[] = [], unfetched: Unfetched[] = [], lacking: Lacking[] = []
      let left = [...used.letters]
      for (const name of used.stack) {
        const family = families.get(name.toLowerCase())
        // A later family is needed only for letters that no earlier one has.
        if (!left.length) break
        if (!family) continue
        const style = styleFor(family, used), whole = await find(family, style)
        if (!whole) { unfetched.push({ family: family.family, why: missed.get(family.family) ?? NOT_HERE }); continue }
        const font = openFont(whole)
        cuts.push({ family: family.family, ...style, stretch: family.axes.wdth?.map(w => `${w}%`).join(' '), level: family.level, data: await cutFont(whole, letters, axes) })
        left = left.filter(letter => !glyphOf(font, letter))
        const hangul = family.korean ? left.filter(letter => HANGUL.test(letter)).join('') : ''
        if (hangul) lacking.push({ family: family.family, letters: hangul })
      }
      return { cuts, unfetched, lacking }
    },
    async whole(name, style) {
      const at = (file: string) => readFile(join(folder, file)).catch(() => undefined), family = families.get(name.toLowerCase())
      const font = family && await find(family, style), licence = family && await at(`${family.family}.licence.txt`)
      if (!font || !licence) return undefined
      // Packing takes seconds, so it is done once for each font.
      const file = `${digest(font)}.woff2`, before = await at(file), data = before ?? await toWoff2Aside(font)
      if (!before) await write(file, data)
      return { data, licence }
    },
  }
}
