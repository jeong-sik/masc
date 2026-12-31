// The fonts a sheet carries. A drawing cannot reach the network, so its fonts
// are put inside it, cut down here to the letters of each sheet. Custom brand
// fonts supplied with a draft are resolved first, before Google Fonts. They are
// taken from a folder of whole files, which `fetch` fills. Nothing in this
// module reaches the network: a font that is not in the folder is told as missing.
import { createHash, randomUUID } from 'node:crypto'
import { mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import type { Cut } from './compose.ts'
import { cutFont, toWoff2Aside } from './cut.ts'
import type { Used } from './eyes/cuts.ts'
import { families, type Family, namesOf } from './faces.ts'
import type { CustomFontType } from './protocol.ts'
import { customFontOf, type Font, fontOf, glyphOf, weightRangeOf, woff2FontOf } from './sfnt.ts'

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

/** Load outcome for an uploaded custom/brand font family. */
export type FontLoadStatus = 'loaded' | 'partial_fallback' | 'partial_hangul_fallback' | 'corrupt'

export interface CustomFontAsset {
  readonly family: string
  readonly type: CustomFontType
  readonly data: Buffer
  readonly weight?: string
  readonly italic?: boolean
}

export interface CustomFontReport {
  readonly family: string
  readonly status: FontLoadStatus
  /** True when the custom font covered at least one requested letter; false when 0 letters matched (e.g. Latin-only font on Hangul-only text). */
  readonly covered?: boolean
  readonly detail?: string
  readonly missingHangul?: string
  readonly missingOther?: string
}

/** `unfetched` names the families that can be had by their name and that the folder does not hold. */
export interface Worn {
  readonly cuts: readonly Cut[]
  readonly unfetched: readonly Unfetched[]
  readonly lacking: readonly Lacking[]
  readonly unheld: readonly Unheld[]
  readonly custom?: readonly CustomFontReport[]
}

/** Nothing is seen of most of these, and an emoji has a font of its own. */
export const NO_LETTER = /[\p{C}\p{Z}\p{Default_Ignorable_Code_Point}\p{Emoji_Presentation}]/u
/** What is `left` of the letters once every font of their list was asked. One that did not come may have them. */
export function unheldIn({ stack: [first = ''] }: Used, left: readonly string[], { cuts, unfetched }: Pick<Worn, 'cuts' | 'unfetched'>): Unheld[] {
  const letters = left.filter(letter => !NO_LETTER.test(letter)).join(''), last = cuts.at(-1)
  return last && letters && !unfetched.length ? [{ first, last: last.family, letters }] : []
}

/** A font with the letters of one drawing alone, and those of them that it does not have. */
interface Trimmed { readonly data: Buffer; readonly lacks: ReadonlySet<string> }

export type CutFontFn = (whole: Buffer, letters: Iterable<string>, named?: readonly string[]) => Promise<Buffer>

export interface FontStore {
  /** The fonts that draw these words, cut down to these letters, unless the drawing is `over`. A family that is not served is passed over. */
  wear(used: Used, letters: ReadonlySet<string>, axes: readonly string[], over?: AbortSignal): Promise<Worn>
}

/** A font as it came, only packed for the web, and the text that has to go wherever it goes. A page can call its family by another name than this one. */
export interface Whole { readonly family: string; readonly data: Buffer; readonly licence: Buffer }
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
  licence(family: Family): Promise<Buffer | undefined>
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
export const digest = (data: Buffer): string => createHash('sha256').update(data).digest('hex')

const STATUS_RANK: Readonly<Record<FontLoadStatus, number>> = {
  loaded: 0,
  partial_fallback: 1,
  partial_hangul_fallback: 2,
  corrupt: 3,
}

function missingDetail(missingHangul: string, missingOther: string): string | undefined {
  const parts = [
    ...(missingHangul ? [`missing Hangul glyphs: ${[...missingHangul].join(', ')}`] : []),
    ...(missingOther ? [`missing non-Hangul glyphs: ${[...missingOther].join(', ')}`] : []),
  ]
  return parts.length ? parts.join('; ') : undefined
}

/** Merges two load reports for the same custom family, keeping the more severe failure status and unioning missing glyphs. */
export function mergeCustomReport(before: CustomFontReport | undefined, next: CustomFontReport): CustomFontReport {
  if (!before) return next
  const missingHangul = [...new Set([...(before.missingHangul ?? ''), ...(next.missingHangul ?? '')])].join('')
  const missingOther = [...new Set([...(before.missingOther ?? ''), ...(next.missingOther ?? '')])].join('')
  const winner = STATUS_RANK[next.status] >= STATUS_RANK[before.status] ? next : before
  const covered = before.covered !== undefined || next.covered !== undefined
    ? Boolean(before.covered || next.covered)
    : undefined
  const detail = winner.status === 'corrupt' ? winner.detail : (missingDetail(missingHangul, missingOther) ?? winner.detail)
  return {
    family: winner.family,
    status: winner.status,
    ...(covered === undefined ? {} : { covered }),
    ...(detail === undefined ? {} : { detail }),
    ...(missingHangul ? { missingHangul } : {}),
    ...(missingOther ? { missingOther } : {}),
  }
}

interface ParsedCustomFace {
  readonly asset: CustomFontAsset
  readonly font: Font | undefined
  readonly weight: string
  readonly low: number
  readonly high: number
  readonly italic: boolean
}

function parseWeightBounds(weight: string): readonly [number, number] {
  const [low = REGULAR, high = low] = weight.split(' ').map(Number)
  return [low, high]
}

function pickCustomFace<Face extends ParsedCustomFace>(faces: readonly Face[], wanted: Pick<Used, 'weight' | 'italic'>): Face {
  const byStyle = faces.filter(f => f.italic === wanted.italic)
  const pool = byStyle.length ? byStyle : faces
  const covering = pool.find(f => wanted.weight >= f.low && wanted.weight <= f.high)
  if (covering) return covering
  const representatives = pool.map(f => (wanted.weight < f.low ? f.low : f.high))
  const chosen = weightFor(representatives, wanted.weight)
  return pool.find((f, i) => representatives[i] === chosen) ?? pool[0]!
}

function cutCovers(cut: Cut, letter: string): boolean {
  const parsed = cut.format === 'woff2' ? woff2FontOf(cut.data) : fontOf(cut.data)
  return parsed !== undefined && glyphOf(parsed, letter) !== 0
}

/**
 * The names of a list that are left for the families that come by their name, when fonts came with a draft. `own` has the
 * names of those, in lower case. Such a font is meant for every name of its family: "Pretendard Variable", Pretendard.
 */
export function besides(stack: readonly string[], own: ReadonlySet<string>): readonly string[] {
  const rows = stack.map(name => ({ name, isOwn: own.has(name.toLowerCase()), family: families.get(name.toLowerCase()) }))
  const theirs = new Set(rows.flatMap(({ isOwn, family }) => (isOwn && family ? [family] : [])))
  return rows.flatMap(({ name, isOwn, family }) => (isOwn || (family && theirs.has(family)) ? [] : [name]))
}

/**
 * Resolves uploaded custom/brand font assets FIRST before consulting Google Fonts (`base`).
 * Valid WOFF2 files are preserved directly; TTF/OTF files are subsetted via HarfBuzz (`cut`).
 * Records per-family load status (`loaded`, `partial_fallback`, `partial_hangul_fallback`, `corrupt`) cleanly.
 */
export function withCustomFonts(
  base: FontStore,
  customFonts: readonly CustomFontAsset[],
  options: { readonly cut?: CutFontFn } = {},
): FontStore {
  if (!customFonts.length) return base
  const cutter = options.cut ?? cutFont
  const byFamily = new Map<string, ParsedCustomFace[]>()
  for (const asset of customFonts) {
    const font = customFontOf(asset.data, asset.type)
    const weight = asset.weight ?? (font ? weightRangeOf(font) : String(REGULAR))
    const [low, high] = parseWeightBounds(weight)
    const face: ParsedCustomFace = { asset, font, weight, low, high, italic: asset.italic ?? false }
    const key = asset.family.toLowerCase(), list = byFamily.get(key)
    if (list) list.push(face); else byFamily.set(key, [face])
  }

  type CustomTrimmed =
    | { readonly ok: true; readonly cut: Cut; readonly lacks: ReadonlySet<string> }
    | { readonly ok: false; readonly why: string }

  const cache = new WeakMap<ReadonlySet<string>, Map<string, Promise<CustomTrimmed>>>()
  const prepare = (face: ParsedCustomFace, letters: ReadonlySet<string>, axes: readonly string[]): Promise<CustomTrimmed> => {
    const bucket = cache.get(letters) ?? new Map<string, Promise<CustomTrimmed>>()
    const key = `${face.asset.family.toLowerCase()}|${face.weight}|${face.italic}|${face.asset.type}|${digest(face.asset.data)}|${axes.join(',')}`
    const existing = bucket.get(key)
    if (existing) return existing
    const work = (async (): Promise<CustomTrimmed> => {
      if (!face.font) return { ok: false, why: `corrupt or invalid ${face.asset.type} font data` }
      const lacks = new Set([...letters].filter(letter => !glyphOf(face.font!, letter)))
      if (face.asset.type === 'font/woff2') {
        return {
          ok: true,
          cut: { family: face.asset.family, weight: face.weight, italic: face.italic, stretch: undefined, level: undefined, data: face.asset.data, format: 'woff2' },
          lacks,
        }
      }
      try {
        const subset = await cutter(face.font.bytes, letters, axes)
        return {
          ok: true,
          cut: {
            family: face.asset.family, weight: face.weight, italic: face.italic, stretch: undefined, level: undefined,
            data: subset, format: face.asset.type === 'font/otf' ? 'otf' : 'ttf',
          },
          lacks,
        }
      } catch (problem) {
        return { ok: false, why: problem instanceof Error ? problem.message : String(problem) }
      }
    })()
    bucket.set(key, work)
    cache.set(letters, bucket)
    return work
  }

  return {
    async wear(used, letters, axes, over) {
      if (!used.stack.some(name => byFamily.has(name.toLowerCase()))) {
        return base.wear(used, letters, axes, over)
      }
      const cuts: Cut[] = [], unfetched: Unfetched[] = [], lacking: Lacking[] = [], others = new Set(besides(used.stack, new Set(byFamily.keys())))
      const customReports = new Map<string, CustomFontReport>()
      const recordCustom = (report: CustomFontReport) => {
        const key = report.family.toLowerCase()
        customReports.set(key, mergeCustomReport(customReports.get(key), report))
      }
      let left = [...used.letters]
      for (const name of used.stack) {
        if (!left.length) break
        over?.throwIfAborted()
        const faces = byFamily.get(name.toLowerCase())
        if (faces) {
          const chosen = pickCustomFace(faces, used)
          const prepared = await prepare(chosen, letters, axes)
          if (!prepared.ok) {
            recordCustom({ family: chosen.asset.family, status: 'corrupt', detail: prepared.why })
            continue
          }
          cuts.push(prepared.cut)
          const stillMissing = left.filter(letter => prepared.lacks.has(letter))
          const covered = stillMissing.length < left.length
          const missingHangul = [...new Set(stillMissing.filter(letter => HANGUL.test(letter)))].join('')
          const missingOther = [...new Set(stillMissing.filter(letter => !HANGUL.test(letter)))].join('')
          left = stillMissing
          if (missingHangul) {
            lacking.push({ family: chosen.asset.family, letters: missingHangul })
            const detail = missingDetail(missingHangul, missingOther)
            recordCustom({
              family: chosen.asset.family,
              status: 'partial_hangul_fallback',
              covered,
              missingHangul,
              ...(missingOther ? { missingOther } : {}),
              ...(detail === undefined ? {} : { detail }),
            })
          } else if (missingOther) {
            const detail = missingDetail('', missingOther)
            recordCustom({
              family: chosen.asset.family,
              status: 'partial_fallback',
              covered,
              missingOther,
              ...(detail === undefined ? {} : { detail }),
            })
          } else {
            recordCustom({ family: chosen.asset.family, status: 'loaded', covered })
          }
        } else if (others.has(name)) {
          const delegated = await base.wear({ ...used, stack: [name], letters: left.join('') }, letters, axes, over)
          cuts.push(...delegated.cuts)
          unfetched.push(...delegated.unfetched)
          lacking.push(...delegated.lacking)
          if (delegated.cuts.length) {
            left = left.filter(letter => !delegated.cuts.some(cut => cutCovers(cut, letter)))
          }
        }
      }
      return {
        // An uploaded font tells all the letters that it does not have, and those that no other one has are among them.
        cuts, unfetched, lacking, unheld: [],
        ...(customReports.size ? { custom: [...customReports.values()] } : {}),
      }
    },
  }
}

const CUSTOM_LICENCE = Buffer.from('Custom font asset supplied by the design author.\n', 'utf8')

/** A font as it lies in its folder or as somebody uploaded it, and the text that has to go wherever it goes. */
export interface Found { readonly font: Font; readonly licence: Buffer | undefined }
/** Finds a family by the name that a page has for it, and then the file that draws its words in some weight. */
export interface Finder { familyOf(name: string): Family | undefined; find(family: Family, wanted: Pick<Used, 'weight' | 'italic'>): Promise<Found | undefined> }
/** Finds uploaded custom fonts ahead of the others, each as a family of its own. */
export function withCustomFound(base: Pick<FontFolder, 'find' | 'licence'>, customFonts: readonly CustomFontAsset[]): Finder {
  type Opened = ParsedCustomFace & { readonly font: Font }
  const all = Map.groupBy(customFonts.flatMap((asset): Opened[] => {
    const font = customFontOf(asset.data, asset.type)
    if (!font) return []
    const weight = asset.weight ?? weightRangeOf(font), [low, high] = parseWeightBounds(weight)
    return [{ asset, font, weight, low, high, italic: asset.italic ?? false }]
  }), face => face.asset.family.toLowerCase())
  const own = new Map([...all].map(([key, faces]): readonly [string, { readonly family: Family; readonly faces: readonly Opened[] }] => {
    const low = Math.min(...faces.map(f => f.low)), high = Math.max(...faces.map(f => f.high))
    return [key, { faces, family: {
      family: faces[0]!.asset.family, category: 'sans serif', korean: false, italic: faces.some(f => f.italic), weights: [...new Set(faces.map(f => f.low))].sort((a, b) => a - b),
      axes: faces.some(f => f.low !== f.high) ? { wght: [low, high] } : {}, level: undefined,
    } }]
  }))
  return {
    familyOf: name => own.get(name.toLowerCase())?.family ?? families.get(name.toLowerCase()),
    async find(family, wanted) {
      const mine = own.get(family.family.toLowerCase())
      if (mine?.family === family) return { font: pickCustomFace(mine.faces, wanted).font, licence: CUSTOM_LICENCE }
      const font = await base.find(family, styleFor(family, wanted))
      return font && { font, licence: await base.licence(family) }
    },
  }
}

/** Serves uploaded custom fonts ahead of Google Fonts when packaging a release (`carry`). */
export function withCustomWhole(base: WholeFonts, customFonts: readonly CustomFontAsset[]): WholeFonts {
  if (!customFonts.length) return base
  const byFamily = new Map<string, ParsedCustomFace[]>()
  for (const asset of customFonts) {
    const font = customFontOf(asset.data, asset.type)
    if (!font) continue
    const weight = asset.weight ?? weightRangeOf(font)
    const [low, high] = parseWeightBounds(weight)
    const face: ParsedCustomFace = { asset, font, weight, low, high, italic: asset.italic ?? false }
    const key = asset.family.toLowerCase(), list = byFamily.get(key)
    if (list) list.push(face); else byFamily.set(key, [face])
  }
  return {
    async whole(family, style) {
      const faces = byFamily.get(family.toLowerCase())
      if (faces) {
        const exact = faces.find(f => same({ weight: f.weight, italic: f.italic }, style))
        const chosen = exact ?? pickCustomFace(faces, { weight: parseWeightBounds(style.weight)[0], italic: style.italic })
        const data = chosen.asset.type === 'font/woff2' ? chosen.asset.data : await toWoff2Aside(chosen.font!.bytes)
        return { family: chosen.asset.family, data, licence: CUSTOM_LICENCE }
      }
      return base.whole(family, style)
    },
  }
}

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
    // Where the table knows the files of a family, an older one in the folder does not count.
    const known = family.open?.files.map(f => `${f.sha256}.ttf`)
    const kept = (await read())[family.family]?.find(k => same(k, style) && (known?.includes(k.file) ?? true))
    const data = kept && await readFile(join(folder, kept.file)).catch(() => undefined)
    // An error page saved under its own digest also passes the name check.
    return data && kept.file === `${digest(data)}.ttf` ? fontOf(data) : undefined
  }
  const textFor = (family: Family) => `${family.family}.licence.txt`, there = (file: string) => readFile(join(folder, file)).catch(() => undefined)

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
      if (licence) await write(textFor(family), licence)
      await enter(family.family, { ...style, file })
    },
    licence: family => there(textFor(family)),
    miss(family, why) { missed.set(family.family, why) },
    async wear(used, letters, axes, over) {
      const cuts: Cut[] = [], unfetched: Unfetched[] = [], lacking: Lacking[] = []
      const tried = new Set<Family>()
      let left = [...used.letters]
      for (const name of used.stack) {
        const family = families.get(name.toLowerCase())
        // A later family is needed only for letters that no earlier one has.
        if (!left.length) break
        // A list can have two names of one family, as in "Pretendard Variable", Pretendard.
        if (!family || tried.has(family)) continue
        tried.add(family)
        over?.throwIfAborted()
        const style = styleFor(family, used), one = await trim(family, style, letters, axes)
        if (!one) { unfetched.push({ family: family.family, why: missed.get(family.family) ?? NOT_HERE }); continue }
        // A browser finds it by the name that the page has for it.
        const called = namesOf(family).find(own => own.toLowerCase() === name.toLowerCase()) ?? family.family
        cuts.push({ family: called, ...style, stretch: family.axes.wdth?.map(w => `${w}%`).join(' '), level: family.level, data: one.data })
        left = left.filter(letter => one.lacks.has(letter))
        const hangul = family.korean ? left.filter(letter => HANGUL.test(letter)).join('') : ''
        if (hangul) lacking.push({ family: family.family, letters: hangul })
      }
      return { cuts, unfetched, lacking, unheld: unheldIn(used, left, { cuts, unfetched }) }
    },
    async whole(name, style) {
      const family = families.get(name.toLowerCase()), font = family && await find(family, style), licence = family && await there(textFor(family))
      if (!font || !licence) return undefined
      // Packing takes seconds, so it is done once for each font.
      const file = `${digest(font.bytes)}.woff2`, before = await there(file), data = before ?? await toWoff2Aside(font.bytes)
      if (!before) await write(file, data)
      return { family: family.family, data, licence }
    },
  }
}
