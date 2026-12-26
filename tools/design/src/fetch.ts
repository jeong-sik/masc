// Fills the folder of fonts from Google Fonts. The name of a family is all that
// is asked for outside: its files come whole, stay in the folder, and are cut
// down on this machine, so what a sheet says is told to nobody.
import { families, type Family } from './faces.ts'
import { type FontFolder, same, type Style, styleFor, type Unfetched } from './fonts.ts'
import { glyphOf, openFont } from './sfnt.ts'
import type { Wanted } from './wanted.ts'

const LISTED = 'https://fonts.google.com/download/list?family='
const FILES = 'https://fonts.gstatic.com/'
const PATIENCE = 120_000

// The names that Google Fonts gives to the files of a family.
const NAMED: Record<string, number> = { Thin: 100, ExtraLight: 200, Light: 300, Regular: 400, Medium: 500, SemiBold: 600, Bold: 700, ExtraBold: 800, Black: 900 }

/** What a file of a family draws, read from its name. None for a file of another kind. */
export function styleOf(filename: string, family: Family): Style | undefined {
  const name = filename.slice(filename.lastIndexOf('/') + 1), variable = /^[^-]+(-Italic)?-VariableFont_.+\.ttf$/.exec(name)
  if (variable) return family.axes.wght ? { weight: family.axes.wght.join(' '), italic: !!variable[1] } : { weight: String(family.weights[0]), italic: !!variable[1] }
  // The regular italic is `-Italic` alone. That is no name of a weight, so a name is looked for last.
  const single = /-([A-Z][A-Za-z]*?)??(Italic)?\.ttf$/.exec(name), weight = single && NAMED[single[1] ?? 'Regular']
  return weight === null || weight === undefined ? undefined : { weight: String(weight), italic: !!single![2] }
}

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

export interface Fetcher {
  /** Brings the fonts that are not in the folder yet, and tells which did not come. */
  bring(wanted: readonly Wanted[]): Promise<Unfetched[]>
}

export function openFetcher(folder: FontFolder): Fetcher {
  /** The files of these styles, each fetched where the folder does not have it. */
  const complete = async (family: Family, styles: readonly Style[]): Promise<Buffer[]> => {
    const there = await Promise.all(styles.map(async style => ({ style, data: await folder.find(family, style) })))
    if (there.every(t => t.data)) return there.map(t => t.data!)
    const { manifest } = JSON.parse((await get(LISTED + encodeURIComponent(family.family))).toString('utf8').replace(/^\)\]\}'\n?/, '')) as Listing
    const licence = manifest.files.find(f => /^(OFL|LICENSE|UFL)\.txt$/i.test(f.filename))?.contents
    return Promise.all(there.map(async ({ style, data }) => {
      if (data) return data
      const styled = manifest.fileRefs.flatMap(ref => { const s = styleOf(ref.filename, family); return s && same(s, style) ? [ref] : [] })
      // Of the files that draw one style, the variable one has all of its axes.
      const ref = styled.find(r => r.filename.includes('-VariableFont_')) ?? styled[0]
      if (!ref) throw new Error(`the font service has no file for weight ${style.weight}${style.italic ? ' italic' : ''}`)
      if (!ref.url.startsWith(FILES)) throw new Error(`the font service names a file that is not its own: ${ref.url.slice(0, 100)}`)
      const fresh = await get(ref.url)
      // What came instead of a font would be found in the folder from then on.
      openFont(fresh)
      await folder.add(family, style, fresh, licence)
      return fresh
    }))
  }
  // One question at a time fetches a family. The next one finds it in the folder.
  const last = new Map<string, Promise<unknown>>()
  const inTurn = (family: Family, styles: readonly Style[]): Promise<Buffer[]> => {
    const turn = (last.get(family.family) ?? Promise.resolve()).then(() => complete(family, styles))
    last.set(family.family, turn.catch(() => undefined))
    return turn
  }

  const along = async ({ stack, weights, italic, letters }: Wanted): Promise<Unfetched[]> => {
    const missing: Unfetched[] = []
    let left = [...letters]
    for (const name of stack) {
      const family = families.get(name.toLowerCase())
      // A later family is needed only for letters that no earlier one has.
      if (!left.length) break
      if (!family) continue
      const all = weights.flatMap(weight => (italic ? [false, true] : [false]).map(i => styleFor(family, { weight, italic: i })))
      try {
        const [first] = await inTurn(family, all.filter((style, i) => all.findIndex(s => same(s, style)) === i))
        const font = openFont(first!)
        left = left.filter(letter => !glyphOf(font, letter))
      } catch (problem) { const why = reason(problem); folder.miss(family, why); missing.push({ family: family.family, why }) }
    }
    return missing
  }

  return {
    async bring(wanted) {
      const missing = (await Promise.all(wanted.map(along))).flat()
      return [...new Map(missing.map(m => [m.family, m])).values()]
    },
  }
}
