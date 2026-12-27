// Fills the folder of fonts from Google Fonts, and with a few free families that
// it does not list from the repositories that have them. The name of a family is
// all that is asked for outside: its files come whole, stay in the folder, and are
// cut down on this machine, so what a sheet says is told to nobody.
import { families, type Family, type Open, type Pinned } from './faces.ts'
import { digest, type FontFolder, same, type Style, styleFor, type Unfetched } from './fonts.ts'
import { reason } from './reason.ts'
import { type Font, glyphOf, openFont } from './sfnt.ts'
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

async function get(url: string, ending: AbortSignal | undefined): Promise<Buffer> {
  const ask = () => fetch(url, { signal: AbortSignal.any([AbortSignal.timeout(PATIENCE), ...(ending ? [ending] : [])]) })
  // A lost connection is tried once more: a picture in another font is worth little.
  const answer = await ask().catch(ask)
  if (!answer.ok) throw new Error(`${new URL(url).host} answered ${answer.status}`)
  return Buffer.from(await answer.arrayBuffer())
}

/** Which file of the folder it was stands in the log alone. */
function unusable(problem: unknown): never {
  console.error(`the font folder cannot be used: ${String(problem)}`)
  throw new Error(`the font folder cannot be used, ${reason(problem)}`)
}

/** The files of a family, wherever they come from, and the text that goes along with them. */
interface Source { readonly licence: string | undefined; file(style: Style): Promise<Buffer> }

interface Listing { readonly manifest: { readonly files: readonly { filename: string; contents: string }[]; readonly fileRefs: readonly { filename: string; url: string }[] } }
async function atGoogle(family: Family, ending: AbortSignal | undefined): Promise<Source> {
  const { manifest } = JSON.parse((await get(LISTED + encodeURIComponent(family.family), ending)).toString('utf8').replace(/^\)\]\}'\n?/, '')) as Listing
  return {
    licence: manifest.files.find(f => /^(OFL|LICENSE|UFL)\.txt$/i.test(f.filename))?.contents,
    async file(style) {
      const styled = manifest.fileRefs.flatMap(ref => { const s = styleOf(ref.filename, family); return s && same(s, style) ? [ref] : [] })
      // Of the files that draw one style, the variable one has all of its axes.
      const ref = styled.find(r => r.filename.includes('-VariableFont_')) ?? styled[0]
      if (!ref) throw new Error(`the font service has no file for weight ${style.weight}${style.italic ? ' italic' : ''}`)
      if (!ref.url.startsWith(FILES)) throw new Error(`the font service names a file that is not its own: ${ref.url.slice(0, 100)}`)
      return get(ref.url, ending)
    },
  }
}

/** The file that was there when its licence was read, and no other. */
async function exact({ from, sha256 }: Pinned, ending: AbortSignal | undefined): Promise<Buffer> {
  const data = await get(from, ending)
  if (digest(data) !== sha256) throw new Error(`${new URL(from).host} sent another file than the one that is known here, so it is not used`)
  return data
}

const BETWEEN_LICENCES = `\n${'-'.repeat(72)}\n\n`
async function atItsAddress({ files, licence }: Open, ending: AbortSignal | undefined): Promise<Source> {
  const texts = await Promise.all(licence.map(one => exact(one, ending)))
  return {
    licence: texts.join(BETWEEN_LICENCES),
    async file({ weight, italic }) {
      const pinned = files.find(f => f.weight === weight && !!f.italic === italic)
      if (!pinned) throw new Error(`no file is known here for weight ${weight}${italic ? ' italic' : ''}`)
      return exact(pinned, ending)
    },
  }
}

export interface Fetcher {
  /** Brings the fonts that are not in the folder yet, and tells which did not come. */
  bring(wanted: Wanted): Promise<Unfetched[]>
}

// A sheet is set in two or three families, each with one behind it for letters
// that it lacks, and one that compares faces shows about ten. A family can weigh
// tens of megabytes.
const FAMILIES = 12

/** The families that one draft may bring in: the first choice of each of its lists, then the second ones. */
function allowed(stacks: readonly (readonly string[])[]): ReadonlySet<Family> {
  const found = new Set<Family>(), longest = stacks.reduce((most, stack) => Math.max(most, stack.length), 0)
  for (let i = 0; i < longest; i++) for (const stack of stacks) {
    const family = families.get(stack[i]?.toLowerCase() ?? '')
    if (family && found.add(family).size === FAMILIES) return found
  }
  return found
}

/** The files that a family draws these weights with. */
function* stylesOf(family: Family, { weights, italic }: Wanted): Generator<Style> {
  const told = new Set<string>()
  for (const weight of weights) for (const leaning of italic ? [false, true] : [false]) {
    const style = styleFor(family, { weight, italic: leaning }), key = `${style.weight}|${style.italic}`
    if (!told.has(key)) { told.add(key); yield style }
  }
}

/** Nothing is fetched any longer once `ending` says so, and whoever waits for it is told why. */
export function openFetcher(folder: FontFolder, ending?: AbortSignal): Fetcher {
  /** The files that these words need, each fetched where the folder does not have it and `may` allows it. */
  const complete = async (family: Family, wanted: Wanted, may: boolean): Promise<Font[]> => {
    const there: { style: Style; font: Font | undefined }[] = []
    for (const style of stylesOf(family, wanted)) {
      const font = await folder.find(family, style).catch(unusable)
      if (!font && !may) throw new Error(`a draft brings in ${FAMILIES} families at most, and the one that asked for it names more`)
      there.push({ style, font })
    }
    const cached = there.flatMap(({ font }) => font ? [font] : [])
    if (cached.length === there.length) return cached
    const source = await (family.open ? atItsAddress(family.open, ending) : atGoogle(family, ending))
    return Promise.all(there.map(async ({ style, font }) => {
      if (font) return font
      const fresh = openFont(await source.file(style))
      await folder.add(family, style, fresh, source.licence).catch(unusable)
      return fresh
    }))
  }
  // One question at a time fetches a family. The next one finds it in the folder.
  const last = new Map<string, Promise<unknown>>()
  const inTurn = (family: Family, wanted: Wanted, may: boolean): Promise<Font[]> => {
    const turn = (last.get(family.family) ?? Promise.resolve()).then(() => complete(family, wanted, may))
    last.set(family.family, turn.catch(() => undefined))
    return turn
  }

  return {
    async bring(wanted) {
      const { stacks, letters } = wanted, may = allowed(stacks), missing: Unfetched[] = [], asked = new Map<Family, Promise<ReadonlySet<string>>>()
      /** Asks for a family, once however many lists name it, and tells the letters that it leaves to the next one of a list. */
      const leaves = (family: Family): Promise<ReadonlySet<string>> => {
        const before = asked.get(family)
        if (before) return before
        const left = inTurn(family, wanted, may.has(family)).then(([font]) => {
          if (!font) throw new Error(`no style was requested for ${family.family}`)
          return new Set([...letters].filter(letter => !glyphOf(font, letter)))
        }).catch((problem: unknown) => {
          // What this program did not wait for is not missing.
          ending?.throwIfAborted()
          const why = reason(problem)
          folder.miss(family, why); missing.push({ family: family.family, why })
          return letters
        })
        asked.set(family, left)
        return left
      }
      await Promise.all(stacks.map(async stack => {
        let left = letters
        for (const name of stack) {
          const family = families.get(name.toLowerCase())
          // A later family is needed only for letters that no earlier one has.
          if (!left.size) break
          if (!family) continue
          const rest = await leaves(family)
          left = new Set([...left].filter(letter => rest.has(letter)))
        }
      }))
      return missing
    },
  }
}
