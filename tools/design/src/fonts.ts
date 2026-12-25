// The fonts a sheet carries. A drawing cannot reach the network, so its fonts
// are put inside it. The name of a family is all that is asked for outside:
// its files come whole, stay in a folder, and are cut down here to the letters
// of each sheet, so what a sheet says is told to nobody.
import { createHash } from 'node:crypto'
import { mkdir, readFile, rename, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import type { Cut } from './compose.ts'
import { cutFont } from './cut.ts'
import type { Used } from './eyes/cuts.ts'
import { families, type Family } from './faces.ts'
import { glyphOf, openFont } from './sfnt.ts'

/** One file of a family: a single weight, or all of them where the font varies. */
interface Style { readonly weight: string; readonly italic: boolean }
interface Kept extends Style { readonly file: string }
/** What the folder holds of each family. */
type Index = Record<string, Kept[]>

export interface Unfetched { readonly family: string; readonly why: string }
/** Hangul that a font with other Hangul does not have, so that the next font of its list draws it. */
export interface Lacking { readonly family: string; readonly letters: string }
export interface Worn { readonly cuts: readonly Cut[]; readonly unfetched: readonly Unfetched[]; readonly lacking: readonly Lacking[] }

export interface FontStore {
  /** The fonts that draw these words, cut down to these letters. A family that is not served is passed over. */
  wear(used: Used, letters: ReadonlySet<string>, axes: readonly string[]): Promise<Worn>
}

const LISTED = 'https://fonts.google.com/download/list?family='
const PATIENCE = 120_000

/** The one CSS takes for a weight: level or lighter below 400, level or heavier above 500, and up to 500 first between them. */
export function weightFor(weights: readonly number[], wanted: number): number {
  const up = weights.filter(w => w >= wanted).sort((a, b) => a - b), down = weights.filter(w => w < wanted).sort((a, b) => b - a)
  const REGULAR = 400, MEDIUM = 500
  const order = wanted > MEDIUM ? [...up, ...down] : wanted < REGULAR ? [...up.filter(w => w === wanted), ...down, ...up] : [...up.filter(w => w <= MEDIUM), ...down, ...up]
  return order[0]!
}

export const styleFor = (family: Family, { weight, italic }: Pick<Used, 'weight' | 'italic'>): Style =>
  ({ weight: family.axes.wght ? family.axes.wght.join(' ') : String(weightFor(family.weights, weight)), italic: italic && family.italic })

// The names that Google Fonts gives to the files of a family.
const NAMED: Record<string, number> = { Thin: 100, ExtraLight: 200, Light: 300, Regular: 400, Medium: 500, SemiBold: 600, Bold: 700, ExtraBold: 800, Black: 900 }

/** What a file of a family draws, read from its name. None for a file of another kind. */
export function styleOf(filename: string, family: Family): Style | undefined {
  const name = filename.slice(filename.lastIndexOf('/') + 1), variable = /^[^-]+(-Italic)?-VariableFont_.+\.ttf$/.exec(name)
  if (variable) return family.axes.wght ? { weight: family.axes.wght.join(' '), italic: !!variable[1] } : { weight: String(family.weights[0]), italic: !!variable[1] }
  const single = /-([A-Z][A-Za-z]*?)?(Italic)?\.ttf$/.exec(name), weight = single && NAMED[single[1] ?? 'Regular']
  return weight === null || weight === undefined ? undefined : { weight: String(weight), italic: !!single![2] }
}

const same = (a: Style, b: Style) => a.weight === b.weight && a.italic === b.italic

async function get(url: string): Promise<Buffer> {
  const ask = () => fetch(url, { signal: AbortSignal.timeout(PATIENCE) })
  // A lost connection is tried once more: a picture in another font is worth little.
  const answer = await ask().catch(ask)
  if (!answer.ok) throw new Error(`${new URL(url).host} answered ${answer.status}`)
  return Buffer.from(await answer.arrayBuffer())
}

/** What went wrong. A failed fetch keeps it in its cause. */
function reason(problem: unknown): string {
  if (!(problem instanceof Error)) return String(problem)
  return problem.cause instanceof Error ? `${problem.message}, ${problem.cause.message}` : problem.message
}

interface Listing { readonly manifest: { readonly files: readonly { filename: string; contents: string }[]; readonly fileRefs: readonly { filename: string; url: string }[] } }

const HANGUL = /[가-힣]/

export function openFonts(folder: string): FontStore {
  const listed = join(folder, 'fonts.json')
  let index: Promise<Index> | undefined
  const read = (): Promise<Index> => (index ??= readFile(listed, 'utf8').then(t => JSON.parse(t) as Index, (problem: NodeJS.ErrnoException) => { if (problem.code === 'ENOENT') return {} as Index; throw problem }))
  const write = async (name: string, data: Buffer | string) => {
    const stage = join(folder, `.${name}.${process.pid}`)
    await writeFile(stage, data)
    await rename(stage, join(folder, name))
  }

  /** Fetches the file of a style, with the licence that goes wherever it goes. */
  const fetched = async (family: Family, style: Style): Promise<Kept> => {
    const { manifest } = JSON.parse((await get(LISTED + encodeURIComponent(family.family))).toString('utf8').replace(/^\)\]\}'\n?/, '')) as Listing
    const styled = manifest.fileRefs.flatMap(ref => { const s = styleOf(ref.filename, family); return s && same(s, style) ? [ref] : [] })
    // Of the files that draw one style, the variable one has all of its axes.
    const ref = styled.find(r => r.filename.includes('-VariableFont_')) ?? styled[0]
    if (!ref) throw new Error(`the font service has no file for weight ${style.weight}${style.italic ? ' italic' : ''}`)
    const data = await get(ref.url), file = `${createHash('sha256').update(data).digest('hex')}.ttf`
    await mkdir(folder, { recursive: true })
    await write(file, data)
    const licence = manifest.files.find(f => /^(OFL|LICENSE|UFL)\.txt$/i.test(f.filename))
    if (licence) await write(`${family.family}.licence.txt`, licence.contents)
    const kept = await read(), one = { ...style, file }
    ;(kept[family.family] ??= []).push(one)
    await write('fonts.json', JSON.stringify(kept))
    return one
  }

  return {
    async wear(used, letters, axes) {
      const cuts: Cut[] = [], unfetched: Unfetched[] = [], lacking: Lacking[] = []
      let left = [...used.letters]
      for (const name of used.stack) {
        const family = families.get(name.toLowerCase())
        // A later family is needed only for letters that no earlier one has.
        if (!left.length) break
        if (!family) continue
        const style = styleFor(family, used)
        try {
          const kept = (await read())[family.family]?.find(k => same(k, style)) ?? await fetched(family, style)
          const whole = await readFile(join(folder, kept.file)), font = openFont(whole)
          cuts.push({ family: family.family, ...style, stretch: family.axes.wdth?.map(w => `${w}%`).join(' '), level: family.level, data: await cutFont(whole, letters, axes) })
          left = left.filter(letter => !glyphOf(font, letter))
          const hangul = family.korean ? left.filter(letter => HANGUL.test(letter)).join('') : ''
          if (hangul) lacking.push({ family: family.family, letters: hangul })
        } catch (problem) { unfetched.push({ family: family.family, why: reason(problem) }) }
      }
      return { cuts, unfetched, lacking }
    },
  }
}
