// What came of a draft, told of all its pages together. A sheet that names no
// pages is one, and what came of that is all there is.
import { type A11yCheck, evaluateSemanticA11y } from './a11y.ts'
import { below, type Below } from './between.ts'
import { type BriefFinding, checkBriefFidelity } from './brief.ts'
import type { Built } from './built.ts'
import type { Composed, Cut } from './compose.ts'
import { type Font, fontsIn } from './drawn-fonts.ts'
import type { Expanded } from './expand.ts'
import { asWritten, type Drawn, type Frame, type Seen } from './eyes/look.ts'
import type { Written } from './eyes/styles.ts'
import { few } from './few.ts'
import { type CustomFontReport, type Lacking, mergeCustomReport, type Unfetched, type Unheld } from './fonts.ts'
import { SCREEN } from './foundation.ts'
import { house } from './house.ts'
import { unnamed, unused } from './names.ts'
import { pageIn } from './page-name.ts'
import { NUMBERS } from './pages.ts'
import { hold } from './promises.ts'
import type { Bound } from './protocol.ts'
import { type Leads, sayCrowded } from './specimen/crowded.ts'
import { isJudged } from './specimen.ts'
import { type Stray, strays } from './stray.ts'
import type { Job } from './studio.ts'
import type { Together } from './together.ts'
import { type Shared, usualIn } from './usual.ts'
import type { Values } from './values.ts'

export interface Shown {
  readonly seen: Seen
  readonly picture: Buffer
  readonly glance: Buffer
  /** The parts on it. */
  readonly built: Built
}

export interface Dressed {
  readonly cuts: readonly Cut[]
  readonly unfetched: readonly Unfetched[]
  readonly lacking: readonly Lacking[]
  readonly unheld: readonly Unheld[]
  readonly custom: readonly CustomFontReport[]
  readonly leads: Leads
}

/** What came of one page. */
export interface Leaf {
  /** The one page of a sheet that names none has no name. */
  readonly name: string | undefined
  readonly composed: Composed
  /** The page as it stands alone, with parts, fonts and pictures inside it. */
  readonly html: string
  readonly shown: readonly Shown[]
  /** Measured without a picture, at widths that nobody asked for. */
  readonly glimpsed: readonly Seen[]
  /** Not looked at, though the page can break there. */
  readonly left: readonly Frame[]
  readonly dressed: Dressed
  readonly drawn: readonly Drawn[]
  readonly styles: readonly Written[]
  readonly refused: readonly string[]
}

/** Pages that were seen on wide screens alone, by their names. The one page of a sheet that names none has none here, either. */
export interface WideOnly extends Below { readonly pages: readonly string[] }

export interface Made extends Omit<Composed, 'source' | 'drawn' | 'leaving' | 'outside'> {
  /** Nobody has written a page yet. Then nothing is held to a promise about one, and nothing is told of the styles of the specimen, which no author can mend. */
  readonly specimen: boolean
  /** The decided leads at which its lines lay on each other, before they were moved apart. */
  readonly crowded: readonly string[]
  readonly pages: readonly Pick<Leaf, 'name' | 'html'>[]
  readonly shown: readonly Shown[]
  /** What a size stands for by itself where the sheet names pages. */
  readonly together: readonly Together[]
  /** Too many for one question. */
  readonly undrawn: readonly Frame[]
  /** What was written as a page, or asked for as one, and is not there. */
  readonly lost: readonly string[]
  /** Widths that nobody asked for, some of them measured without a picture. What is below all of them is told where no reason stands behind the screens. */
  readonly between: { readonly measured: readonly Frame[]; readonly left: readonly Frame[]; readonly below: WideOnly | undefined }
  /** What the foundation promises and what every drawing does, with all that was measured. */
  readonly bounds: readonly Bound[]
  readonly fonts: readonly Font[]
  /** The families that it has the fonts of, in lower case. */
  readonly carried: readonly string[]
  readonly unfetched: readonly Unfetched[]
  readonly lacking: readonly Lacking[]
  readonly unheld: readonly Unheld[]
  readonly stray: readonly Stray[]
  /** Custom properties that nothing gives a value. */
  readonly unnamed: readonly string[]
  /** Names of the foundation that nothing uses. */
  readonly unused: readonly string[]
  /** The addresses that it would fetch from outside, whether they were left out of it or the browser asked for them. */
  readonly refused: readonly string[]
  /** Structured a11y checks recorded separately from WCAG 2.2 house bounds (APCA and semantic checks). */
  readonly a11y: readonly A11yCheck[]
  /** Concrete factual entities on the page that do not appear in `brief`. */
  readonly briefFindings: readonly BriefFinding[]
  /** What its pages share with many that models drew, each read where it is widest, and in the light if it was drawn so. */
  readonly usual: Shared | undefined
}

const byWidth = (shown: readonly Shown[], glimpsed: readonly Seen[]): Seen[] => [...shown.map(({ seen }) => seen), ...glimpsed].sort((a, b) => a.frame.width - b.frame.width)

/** What is told of the pages, and once what several of them have. */
function gathered<T>(leaves: readonly Leaf[], of: (leaf: Leaf) => readonly T[], key: (one: T) => string = one => JSON.stringify(one)): T[] {
  const told = new Set<string>()
  return leaves.flatMap(leaf => { const own = of(leaf).filter(one => !told.has(key(one))); for (const one of own) told.add(key(one)); return own })
}

function allParts(leaves: readonly Leaf[]): Expanded {
  const each = <T>(of: (parts: Expanded) => readonly T[]) => gathered(leaves, ({ composed }) => of(composed.parts)), built = leaves.map(({ composed }) => composed.parts.built)
  return {
    used: each(p => p.used), unknown: each(p => p.unknown), circular: each(p => p.circular), inDrawing: each(p => p.inDrawing),
    unplaced: each(p => p.unplaced), untaken: each(p => p.untaken), unclosed: each(p => p.unclosed),
    built: { places: Object.fromEntries(built.flatMap(({ places }) => Object.entries(places))), parts: Object.fromEntries(built.flatMap(({ parts }) => Object.entries(parts))) },
  }
}

/** Each check once. One about a page as a whole, or about what stands on all of them, says which pages it is on when that is not every one. */
function a11yOf(all: readonly Seen[], specimen: boolean): A11yCheck[] {
  const found = new Map<string, { readonly check: A11yCheck; readonly on: Set<string> }>(), failed = new Set<string>(), pages = new Set(all.map(({ frame }) => frame.page)).size
  const note = (check: A11yCheck, { frame: { page = '' } }: Seen, words: string) => {
    const key = `${check.id}|${check.at ?? ''}|${check.status}|${check.measured ?? ''}${words}`, before = found.get(key)
    if (before) before.on.add(page); else found.set(key, { check, on: new Set([page]) })
  }
  for (const one of all) for (const { apca, meant } of one.measured) if (apca && meant === undefined) note(apca, one, '')
  if (!specimen) for (const one of all) for (const check of evaluateSemanticA11y(one.facts.a11y)) {
    if (check.status !== 'pass') failed.add(check.id)
    note(check, one, `|${check.say}`)
  }
  return [...found.values()].filter(({ check }) => check.status !== 'pass' || !failed.has(check.id))
    .map(({ check, on }) => (on.size < pages && pageIn(check.at ?? '') === undefined ? { ...check, say: `${few([...on])}: ${check.say}` } : check))
}

/** What several pages say of one font is one thing, with the letters of all of them. */
const lettersIn = <T extends { readonly letters: string }>(all: readonly T[], key: (one: T) => string): T[] =>
  [...Map.groupBy(all, key).values()].map(same => ({ ...same[0]!, letters: [...new Set(same.flatMap(({ letters }) => [...letters]))].join('') }))

/** What stands outside of the pages is read on each of them, so a value counts as often as on the page that has the most of it. */
const writtenIn = (leaves: readonly Leaf[]): Written[] =>
  [...Map.groupBy(leaves.flatMap(({ styles }) => styles), ({ sort, value }) => `${sort} ${value}`).values()].map(same => same.reduce((most, one) => (one.times > most.times ? one : most)))

/** What is counted is read of a page where it is widest. The pages that were counted before were not read in the dark. */
const widest = ({ shown }: Leaf): Seen[] => shown.map(({ seen }) => seen).toSorted((a, b) => Number(a.frame.dark) - Number(b.frame.dark) || b.frame.width - a.frame.width).slice(0, 1)

/** None where somebody saw every page on a phone. */
function wideOnlyIn(leaves: readonly Leaf[]): WideOnly | undefined {
  const framesOf = (seen: readonly Seen[]) => seen.map(({ frame }) => frame)
  const unseen = leaves.map(({ name, shown, glimpsed }) => ({ name, seen: byWidth(shown, glimpsed) })).filter(({ seen }) => below(framesOf(seen), []))
  const is = below(unseen.flatMap(({ seen }) => framesOf(seen)), unseen.flatMap(({ seen: [narrowest] }) => narrowest?.worn.rules.map(r => r.when) ?? []))
  return is && { ...is, pages: unseen.flatMap(({ name }) => name ?? []) }
}

/** `css` is what the foundation comes to. */
export function madeOf(job: Job, css: string, leaves: readonly Leaf[]): Omit<Made, 'together' | 'undrawn' | 'lost'> {
  const { html, parts, foundation, specimen = false, brief } = job
  const shown = leaves.flatMap(leaf => leaf.shown), glimpsed = leaves.flatMap(leaf => leaf.glimpsed), all = byWidth(shown, glimpsed)
  const each = <T>(of: (leaf: Leaf) => readonly T[]) => gathered(leaves, of), named = leaves.some(({ name }) => name !== undefined)
  const values: Values = foundation?.values ?? new Map(), carried = new Set(leaves.flatMap(({ dressed }) => dressed.cuts.map(c => c.family.toLowerCase()))), sources = [html, ...parts.map(p => p.html)]
  const isMeant = foundation?.read.definitions.some(d => d.name === SCREEN && d.because !== undefined)
  // One family can have other letters to draw on another page.
  const drawn = [...Map.groupBy(leaves.flatMap(leaf => leaf.drawn), ({ asked }) => asked)].map(([asked, same]): Drawn => ({ asked, drew: [...new Set(same.flatMap(({ drew }) => drew))] }))
  const custom = [...Map.groupBy(leaves.flatMap(({ dressed }) => dressed.custom), ({ family }) => family.toLowerCase()).values()].map(same => same.reduce((before, next) => mergeCustomReport(before, next)))
  const lacking = lettersIn(leaves.flatMap(({ dressed }) => dressed.lacking), ({ family }) => family), unheld = lettersIn(leaves.flatMap(({ dressed }) => dressed.unheld), ({ first, last }) => `${first}|${last}`)
  return {
    specimen, crowded: foundation ? leaves.flatMap(({ dressed }) => sayCrowded(foundation, dressed.leads)) : [],
    pages: leaves.map(({ name, html }) => ({ name, html })), shown, parts: allParts(leaves),
    misplaced: each(({ composed }) => composed.misplaced), vain: each(({ composed }) => composed.vain), stilled: each(({ composed }) => composed.stilled),
    missing: each(({ composed }) => composed.missing), leads: each(({ composed }) => composed.leads),
    between: { measured: glimpsed.map(({ frame }) => frame), left: leaves.flatMap(({ left }) => left), below: specimen || isMeant ? undefined : wideOnlyIn(leaves) },
    fonts: fontsIn(drawn, custom, carried, [css, ...sources].join('\n').toLowerCase()), carried: [...carried], lacking, unheld,
    unfetched: gathered(leaves, ({ dressed }) => dressed.unfetched, ({ family }) => family),
    stray: strays(writtenIn(leaves), values),
    bounds: [...(foundation?.read.promises ?? []).flatMap(promise => hold([promise], values, specimen && !isJudged(promise) ? [] : all)), ...house(all)],
    unnamed: unnamed(sources.join('\n'), foundation?.read, named ? Object.values(NUMBERS) : []),
    // What a part is given is only in the page, and a part that stands nowhere is not in it.
    unused: foundation && !specimen ? unused([...leaves.map(({ composed }) => composed.drawn), ...parts.map(p => p.html)].join('\n'), foundation.read) : [],
    refused: [...new Set(leaves.flatMap(({ composed, refused }) => [...composed.outside.map(asWritten), ...refused]))],
    a11y: a11yOf(all, specimen),
    briefFindings: !specimen && brief?.trim() ? gathered(leaves, ({ composed }) => checkBriefFidelity(composed.drawn, brief), ({ key }) => key) : [],
    usual: usualIn(leaves.flatMap(widest), foundation?.read, specimen),
  }
}
