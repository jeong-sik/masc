// Draws a sheet and tells its author what came of it.
import { type A11yCheck, evaluateSemanticA11y } from './a11y.ts'
import type { Browser } from './eyes/browser.ts'
import { FREE, type LayoutBox, PLAIN, readLayout } from './eyes/layout.ts'
import { allOf, asWritten, draw, type Drawing, type Drawn, type Frame, type Region, type Seen, TALLEST } from './eyes/look.ts'
import { below, type Below, between } from './between.ts'
import { type BriefFinding, checkBriefFidelity } from './brief.ts'
import { type Cased, type Cases, inCases } from './cases.ts'
import { type Asset, compose, type Composed, type Cut, face } from './compose.ts'
import { crew, PAGES } from './crew.ts'
import { toCss } from './css.ts'
import { toWoff2 } from './cut.ts'
import { find, type Found } from './eyes/found.ts'
import type { Prints } from './eyes/prints.ts'
import type { Written } from './eyes/styles.ts'
import { MARK, OURS, type Part } from './expand.ts'
import { families, type Family } from './faces.ts'
import {
  type CustomFontAsset, type CustomFontReport, type FontLoadStatus, type FontStore, type Lacking,
  mergeCustomReport, type Unfetched, type Unheld, withCustomFonts, type Worn,
} from './fonts.ts'
import { type Foundation, type Keep, SCREEN, type Unmeasurable } from './foundation.ts'
import { nameOf, readFrame } from './frames.ts'
import { fold, folded, type Sized } from './board.ts'
import { ground } from './ground.ts'
import { house } from './house.ts'
import { lettersOf } from './letters.ts'
import { atMoments, type Still, type Strip, type Timed } from './moments.ts'
import { unnamed, unused } from './names.ts'
import { hold } from './promises.ts'
import type { Bound } from './protocol.ts'
import type { Remembered } from './remember.ts'
import { crowdedIn, leadRules, type Leads, sayCrowded } from './specimen/crowded.ts'
import { isJudged, type Page } from './specimen.ts'
import { type Asked, inState, type Nothing, restOf, type Stage, type States } from './states.ts'
import { type Stray, strays } from './stray.ts'
import { type Other, type Stressed, type Unchanged, under } from './stress.ts'
import { type Shared, usualIn } from './usual.ts'
import { madeFor, type Values } from './values.ts'

export interface Job extends Page {
  readonly lang: string
  readonly foundation: { readonly read: Foundation; readonly values: Values } | undefined
  readonly parts: readonly Part[]
  readonly assets: ReadonlyMap<string, Asset>
  readonly frames: readonly Frame[]
  /** Uploaded custom/brand font assets resolved before Google Fonts. */
  readonly fonts?: readonly CustomFontAsset[]
  /** Design brief used for deterministic fact-fidelity verification on non-specimen pages. */
  readonly brief?: string
}

export interface Font {
  readonly asked: string
  readonly drew: string
  /** Browser-used platform families for words requesting this family, ordered by glyph count. */
  readonly used?: readonly string[]
  /** Its letters are inside the page, so it looks the same everywhere. */
  readonly carried: boolean
  /** Somebody wrote its name. Any other is what a browser takes for words that no style gives a font. */
  readonly named: boolean
  /** Load status when resolved from uploaded custom/brand font assets. */
  readonly status?: FontLoadStatus
  /** Diagnostic detail for corrupt, partial_fallback, or partial_hangul_fallback custom fonts. */
  readonly detail?: string
}

export interface Shown { readonly seen: Seen; readonly prints: Prints; readonly picture: Buffer; readonly glance: Buffer }

export interface Made extends Omit<Composed, 'drawn' | 'leaving' | 'outside'> {
  /** Nobody has written a page yet. Then nothing is held to a promise about one, and nothing is told of the styles of the specimen, which no author can mend. */
  readonly specimen: boolean
  /** The decided leads at which its lines lay on each other, before they were moved apart. */
  readonly crowded: readonly string[]
  /** The page as it stands alone, with parts, fonts and pictures inside it. */
  readonly page: string
  readonly shown: readonly Shown[]
  /** Widths that nobody asked for, some of them measured without a picture. What is below all of them is told where no reason stands behind the screens. */
  readonly between: { readonly measured: readonly Frame[]; readonly left: readonly Frame[]; readonly below: Below | undefined }
  /** What the foundation promises and what every drawing does, with all that was measured. */
  readonly bounds: readonly Bound[]
  readonly unmeasurable: readonly Unmeasurable[]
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
  /** What it shares with many pages that models drew, read where it is widest, and in the light if it was drawn so. */
  readonly usual: Shared | undefined
}

const SYSTEM = /^(-apple-system|blinkmacsystemfont|system-ui|ui-\w+(-\w+)?|serif|sans-serif|monospace|cursive|fantasy|math|emoji)$/i

const same = (asked: string, drew: string) => {
  const plain = (name: string) => name.toLowerCase().replace(/[\s_-]/g, '')
  return plain(drew).startsWith(plain(asked)) || plain(asked).startsWith(plain(drew))
}

/**
 * Classifies a custom/brand font family by combining static font-load status
 * with the platform font families actually reported by the browser.
 * Cleanly distinguishes `loaded`, `partial_fallback`, `partial_hangul_fallback`, and `corrupt`.
 */
export function classifyCustomFontUsage(
  asked: string,
  drew: readonly string[],
  report: CustomFontReport,
): { readonly status: FontLoadStatus; readonly drew: string; readonly used: readonly string[]; readonly detail?: string } {
  const own = drew.find(d => same(asked, d))
  const others = drew.filter(d => !same(asked, d))
  if (report.status === 'corrupt') {
    return {
      status: 'corrupt',
      drew: drew[0] ?? '',
      used: drew,
      ...(report.detail === undefined ? {} : { detail: report.detail }),
    }
  }
  if (own === undefined) {
    // A valid custom font that covered 0 glyphs of the requested text (e.g. a
    // Latin-only font on Hangul-only text, or a Hangul-only font on Latin-only
    // text) leaves Chromium rendering exclusively with the fallback family.
    // Keep this distinct from corrupt font load failure.
    if (
      (report.status === 'partial_hangul_fallback' || report.status === 'partial_fallback')
      && report.covered === false
      && drew.length > 0
    ) {
      return {
        status: report.status,
        drew: drew[0]!,
        used: drew,
        ...(report.detail === undefined ? {} : { detail: report.detail }),
      }
    }
    const fallback = drew[0]
    return {
      status: 'corrupt',
      drew: fallback ?? '',
      used: drew,
      detail: fallback ? `browser did not use "${asked}" and fell back to "${fallback}"` : (report.detail ?? `browser did not render with "${asked}"`),
    }
  }
  if (report.status === 'partial_hangul_fallback' || report.status === 'partial_fallback') {
    return {
      status: report.status,
      drew: own,
      used: drew,
      ...(report.detail === undefined ? {} : { detail: report.detail }),
    }
  }
  if (others.length > 0) {
    return {
      status: 'partial_fallback',
      drew: own,
      used: drew,
      detail: `browser fell back to ${others.join(', ')} for uncovered glyphs`,
    }
  }
  return { status: 'loaded', drew: own, used: drew }
}

export interface Scaled extends Sized {
  readonly scale: number
  /** What of the page is on it. */
  readonly region: Region
}

export interface Hand {
  make(job: Job): Promise<Made>
  /** The boxes of a sheet at a frame with how each was asked to lie, for whoever lays them out without a browser. */
  layout(job: Job, frame: Frame): Promise<LayoutBox>
  /** What a selector finds on a sheet as it is drawn at a frame. Null for a text that is no selector. */
  find(job: Job, frame: Frame, selector: string): Promise<Found | null>
  /** A sheet at one frame alone: what it is remembered by, but for its prints, and its picture. */
  see(job: Job, frame: Frame): Promise<{ readonly facts: Remembered; readonly picture: Buffer }>
  /** An element of a sheet, by a selector, or the whole of it, at the scale that is asked for or at the largest that a picture has room for. None when it is not drawn there. */
  look(job: Job, frame: Frame, where: string | undefined, scale: number): Promise<Scaled | undefined>
  /** What comes of elements of a sheet in a state, such as under a pointer. */
  during(job: Job, frame: Frame, asked: Asked): Promise<States | Nothing>
  /** What comes of other content in a sheet, such as longer names. */
  under(job: Job, frame: Frame, asked: Other): Promise<Stressed | Unchanged>
  /** A sheet at instants after it has opened, until it stands still. */
  after(job: Job, frame: Frame, asked: Timed): Promise<Strip | Still>
  /** A sheet at rest and in several states, or with other content, beside each other. None when there is no such element. */
  cases(job: Job, frame: Frame, asked: Cased): Promise<Cases | undefined>
}

// A page for a phone is looked at larger than it is, so its picture has more pixels than the page.
const NARROW = 480, FINE = 2
export const fineness = ({ frame, whole }: Pick<Seen, 'frame' | 'whole'>): number => (frame.width > NARROW ? 1 : Math.max(1, Math.min(FINE, TALLEST / whole.height)))

/** At so many more widths a page is measured, and at none when it is longer than this, in px. */
const MOST_BETWEEN = 4, LONGEST = 8000

const rules = (cuts: readonly Cut[], leads: Leads, packed: boolean) =>
  [...cuts.map(c => face(c, packed && c.format !== 'woff2' ? toWoff2(c.data) : undefined)), ...leadRules(leads)].join('\n')
/** What a drawing of this job can keep. A specimen keeps no promise about a page. */
const heldIn = ({ foundation, specimen }: Job): readonly Keep[] => (foundation?.read.promises ?? []).filter(promise => !specimen || isJudged(promise))
/** Where it is found what the lines of a specimen need. At the ends of its screens they need the same whichever frame is drawn, so one that is looked at alone shows them as all others do. */
const settledAt = ({ foundation, frames, specimen }: Job): readonly Frame[] => {
  if (!specimen || !foundation) return []
  const { narrow, wide } = madeFor(foundation.values)
  return [...new Map([...[narrow, wide].flatMap(width => readFrame(`${Math.round(width)}`) ?? []), ...frames].map(frame => [nameOf(frame), frame])).values()]
}
/** The families that its foundation leaves as large as they are by themselves. One line that says so counts for the whole page. */
const ownIn = ({ foundation }: Job): ReadonlySet<Family> => new Set([...foundation?.values.values() ?? []].flatMap(({ light, dark }) => [light, dark])
  .flatMap(value => (value?.kind === 'face' && value.own ? value.families : [])).flatMap(name => families.get(name.toLowerCase()) ?? []))
/** The axes that a sheet moves by their own names. */
const axesIn = (text: string) => [...new Set([...text.matchAll(/["']([A-Za-z]{4})["']\s+-?[\d.]/g)].map(m => m[1]!))]

interface Dressed {
  readonly cuts: readonly Cut[]
  readonly unfetched: readonly Unfetched[]
  readonly lacking: readonly Lacking[]
  readonly unheld: readonly Unheld[]
  readonly custom: readonly CustomFontReport[]
}

/** What several uses of fonts take together. Those of the families in `own` stay as large as they are by themselves. */
function together(all: Iterable<Worn>, own: ReadonlySet<Family>): Dressed {
  const cuts = new Map<string, Cut>(), unfetched = new Map<string, Unfetched>(), lacking = new Map<string, Lacking>(), unheld = new Map<string, Unheld>(), custom = new Map<string, CustomFontReport>()
  for (const worn of all) {
    for (const c of worn.cuts) {
      const family = families.get(c.family.toLowerCase())
      cuts.set(`${c.family}|${c.weight}|${c.italic}`, family && own.has(family) ? { ...c, level: undefined } : c)
    }
    for (const u of worn.unfetched) unfetched.set(u.family, u)
    for (const l of worn.lacking) lacking.set(l.family, l)
    for (const u of worn.unheld) {
      // The same list is asked once for each weight.
      const list = `${u.first}|${u.last}`
      unheld.set(list, { ...u, letters: [...new Set(`${unheld.get(list)?.letters ?? ''}${u.letters}`)].join('') })
    }
    for (const r of worn.custom ?? []) custom.set(r.family.toLowerCase(), mergeCustomReport(custom.get(r.family.toLowerCase()), r))
  }
  return { cuts: [...cuts.values()], unfetched: [...unfetched.values()], lacking: [...lacking.values()], unheld: [...unheld.values()], custom: [...custom.values()] }
}

/** The sheet in a page of the browser. */
interface Laid {
  readonly drawing: Drawing
  /** Brings in the fonts that it asks for at this frame. */
  readonly dress: (frame: Frame) => Promise<void>
  readonly see: (frame: Frame) => Promise<Seen>
}

/** What came of a sheet at all its frames. Its pages are closed by then. */
interface Came<T> {
  readonly composed: Composed
  readonly all: readonly T[]
  /** At the frames that nobody asked for. */
  readonly further: readonly Seen[]
  readonly dressed: Dressed
  readonly leads: Leads
  /** The addresses that it asked for at any of them. */
  readonly refused: readonly string[]
}

export function openHand(browser: Browser, fonts: FontStore): Hand {
  const css = ({ foundation }: Job) => (foundation ? toCss(foundation.read, foundation.values) + ground(foundation.values) : '')
  const written = (job: Job) => [css(job), job.html, ...job.parts.map(p => p.html)].join('\n')

  /** Puts the sheet up in as many pages as somebody asks for. They share the fonts that it takes. */
  const putUp = (job: Job) => {
    const activeFonts = job.fonts?.length ? withCustomFonts(fonts, job.fonts) : fonts
    const composed = compose({ html: job.html, lang: job.lang, css: css(job), parts: job.parts, assets: job.assets })
    const letters = lettersOf([job.html, ...job.parts.map(p => p.html)]), axes = axesIn(written(job)), own = ownIn(job)
    // What each use of a font takes that the words asked for at a frame, in the order that they did.
    const uses = new Map<Frame, Map<string, Worn>>()
    let leads: Leads = new Map()
    const lay = async (): Promise<Laid> => {
      const drawing = await draw(browser, composed.drawn), worn = new Map<string, Worn>(), cuts = () => together(worn.values(), own).cuts
      const dress = async (frame: Frame): Promise<void> => {
        const here = uses.get(frame) ?? new Map<string, Worn>()
        uses.set(frame, here)
        // Lines that are set in another font can end elsewhere and ask for more.
        for (;;) {
          const before = cuts().length
          for (const used of await drawing.wants(frame)) {
            const use = JSON.stringify(used), takes = worn.get(use) ?? await activeFonts.wear(used, letters, axes)
            worn.set(use, takes)
            here.set(use, takes)
          }
          if (cuts().length === before) return
          await drawing.carry(rules(cuts(), leads, false))
        }
      }
      const see = async (frame: Frame): Promise<Seen> => {
        await dress(frame)
        const seen = await drawing.see(frame), apart = job.specimen && job.foundation ? crowdedIn(seen, leads, job.foundation) : undefined
        if (!apart) return seen
        leads = apart
        await drawing.carry(rules(cuts(), leads, false))
        return drawing.see(frame)
      }
      return { drawing, dress, see }
    }
    return { composed, own, uses, lay, leads: () => leads }
  }

  /**
   * Lays the sheet out at each frame, brings in the fonts it asks for there, and does the work. The first one can name `more` frames,
   * which are only seen. The frames are shared out between several pages, which are looked at beside each other. A page for each
   * frame would take longer: the first look at a page is the slowest. A specimen has one page for all, since each frame can move
   * its lines further apart for the next.
   */
  const drawn = async <T, R>(job: Job, at: (drawing: Drawing, seen: Seen, dress: Laid['dress'], composed: Composed) => Promise<T>, end: (came: Came<T>) => Promise<R>, more?: (first: Seen) => readonly Frame[]): Promise<R> => {
    const { composed, own, uses, lay, leads } = putUp(job), settled = settledAt(job)
    const beside = crew(job.specimen ? 1 : PAGES, lay, ({ drawing }) => drawing.close()), further: Promise<Seen>[] = []
    let others: readonly Frame[] = []
    const asked = job.frames.map((frame, i) => beside.put(async ({ drawing, dress, see }) => {
      if (!i) for (const one of settled) await see(one)
      const seen = await see(frame)
      if (!i && more) {
        others = more(seen)
        further.push(...others.map(other => beside.put(laid => laid.see(other))))
      }
      return at(drawing, seen, dress, composed)
    }))
    const pages = await beside.done()
    // As if one page had gone through all of them: the frame that was asked for first, those that it named, and the others.
    const inOrder = [...settled, ...job.frames.slice(0, 1), ...others, ...job.frames.slice(1)]
    return end({
      composed, all: await Promise.all(asked), further: await Promise.all(further), leads: leads(),
      dressed: together(new Map(inOrder.flatMap(frame => [...uses.get(frame) ?? []])).values(), own),
      refused: [...new Set(pages.flatMap(({ drawing }) => drawing.refused))],
    })
  }

  /** Asks it something as it lies at a frame in its fonts. Nobody looks at it for that, so no picture is taken. */
  const unseen = async <T>(job: Job, frame: Frame, ask: (drawing: Drawing) => Promise<T>): Promise<T> => {
    const { drawing, dress } = await putUp(job).lay()
    try { await dress(frame); return await ask(drawing) } finally { await drawing.close() }
  }

  /** Lays it out at one frame, and hands it to whoever does something to it there. */
  const once = <T>(job: Job, frame: Frame, work: (stage: Stage) => Promise<T>): Promise<T> => drawn({ ...job, frames: [frame] },
    (drawing, seen, dress, { parts: { built } }) => work({ browser, drawing, seen, dress, built, values: job.foundation?.values ?? new Map(), promises: heldIn(job), lang: job.lang }), async ({ all: [came] }) => came!)

  return {
    make: job => {
      const { specimen = false } = job
      let left: readonly Frame[] = [], last: { readonly fonts: readonly Drawn[]; readonly styles: readonly Written[] } = { fonts: [], styles: [] }
      return drawn(job,
        async (drawing, seen): Promise<Shown> => {
          const fine = fineness(seen), picture = await drawing.picture(undefined, fine), { width, height } = seen.whole, { columns, scale } = folded(width, height)
          // Only a page that is cut into columns has to be put together again.
          const glance = columns > 1 ? (await fold(browser, { picture, width, height })).picture : scale === fine ? picture : await drawing.picture(undefined, scale), prints = await drawing.prints()
          if (seen.frame === job.frames.at(-1)) last = { fonts: await drawing.fonts(), styles: specimen ? [] : await drawing.styles() }
          return { seen, prints, picture, glance }
        },
        async ({ composed: { drawn: page, leaving, parts, misplaced, vain, stilled, outside, missing }, all: shown, further, dressed: { cuts, unfetched, lacking, unheld, custom }, leads, refused }): Promise<Made> => {
          const all = [...shown.map(s => s.seen), ...further].sort((a, b) => a.frame.width - b.frame.width), values: Values = job.foundation?.values ?? new Map(), carried = new Set(cuts.map(c => c.family.toLowerCase())), names = written(job).toLowerCase()
          const isMeant = job.foundation?.read.definitions.some(d => d.name === SCREEN && d.because !== undefined)
          const customByFamily = new Map(custom.map(r => [r.family.toLowerCase(), r]))
          const seenCustom = new Set<string>()
          const resolvedFonts: Font[] = last.fonts.map(({ asked, drew }): Font => {
            const report = customByFamily.get(asked.toLowerCase())
            const named = SYSTEM.test(asked) || names.includes(asked.toLowerCase())
            if (report) {
              seenCustom.add(asked.toLowerCase())
              const classified = classifyCustomFontUsage(asked, drew, report)
              return {
                asked, drew: classified.drew, used: classified.used,
                carried: carried.has(asked.toLowerCase()) && classified.status !== 'corrupt',
                named, status: classified.status,
                ...(classified.detail === undefined ? {} : { detail: classified.detail }),
              }
            }
            const own = drew.find(d => same(asked, d))
            return { asked, drew: own ?? drew[0] ?? '', used: drew, carried: carried.has(asked.toLowerCase()) && own !== undefined, named }
          })
          // Surface custom font load results even when the family sat later in a fallback stack.
          for (const report of custom) {
            if (seenCustom.has(report.family.toLowerCase())) continue
            resolvedFonts.push({
              asked: report.family,
              drew: report.status === 'corrupt' ? '' : report.family,
              used: report.status === 'corrupt' ? [] : [report.family],
              carried: carried.has(report.family.toLowerCase()) && report.status !== 'corrupt',
              named: true,
              status: report.status,
              ...(report.detail === undefined ? {} : { detail: report.detail }),
            })
          }
          const apcaSeen = new Map<string, A11yCheck>()
          for (const one of all) {
            for (const m of one.measured) {
              if (!m.apca || m.meant !== undefined) continue
              const key = `${m.apca.id}|${m.apca.at ?? ''}|${m.apca.status}|${m.apca.measured ?? ''}`
              if (!apcaSeen.has(key)) apcaSeen.set(key, m.apca)
            }
          }
          const semanticSeen = new Map<string, A11yCheck>()
          const failedSemanticIds = new Set<string>()
          if (!specimen) {
            for (const one of all) {
              for (const check of evaluateSemanticA11y(one.facts.a11y)) {
                if (check.status !== 'pass') failedSemanticIds.add(check.id)
                const key = `${check.id}|${check.at ?? ''}|${check.status}|${check.measured ?? ''}|${check.say}`
                if (!semanticSeen.has(key)) semanticSeen.set(key, check)
              }
            }
          }
          const semantic = [...semanticSeen.values()].filter(c => c.status !== 'pass' || !failedSemanticIds.has(c.id))
          const a11y: A11yCheck[] = [...apcaSeen.values(), ...semantic]
          const briefFindings = !specimen && job.brief?.trim() ? checkBriefFidelity(page, job.brief) : []
          // The pages that were counted were not read in the dark.
          const [widest] = shown.map(s => s.seen).toSorted((a, b) => Number(a.frame.dark) - Number(b.frame.dark) || b.frame.width - a.frame.width)
          return {
            specimen, crowded: job.foundation ? sayCrowded(job.foundation, leads) : [],
            // A family draws the letters that it has, which can be the fewer ones on a page.
            fonts: resolvedFonts,
            stray: strays(last.styles, values),
            page: leaving(rules(cuts, leads, true)),
            shown, parts, misplaced, vain, stilled, missing, unfetched, lacking, unheld, carried: [...carried],
            between: { measured: further.map(g => g.frame), left, below: specimen || isMeant ? undefined : below(all.map(s => s.frame), all[0]?.worn.rules.map(r => r.when) ?? []) },
            bounds: [...(job.foundation?.read.promises ?? []).flatMap(promise => hold([promise], values, specimen && !isJudged(promise) ? [] : all)), ...house(all)],
            unmeasurable: job.foundation?.read.unmeasurable ?? [],
            unnamed: unnamed([job.html, ...job.parts.map(p => p.html)].join('\n'), job.foundation?.read),
            // What a part is given is only in the page, and a part that stands nowhere is not in it.
            unused: job.foundation && !specimen ? unused([page, ...job.parts.map(p => p.html)].join('\n'), job.foundation.read) : [],
            refused: [...new Set([...outside.map(asWritten), ...refused])],
            a11y,
            briefFindings,
            usual: widest && usualIn(widest, job.foundation?.read, specimen),
          }
        },
        // Where its widths turn is tested with the engine, and no author could mend it.
        specimen ? undefined : ({ worn, whole }) => {
          const all = between(job.frames, worn.rules.map(r => r.when), job.foundation?.values ?? new Map()), frames = whole.height > LONGEST ? [] : all.slice(0, MOST_BETWEEN)
          left = all.slice(frames.length)
          return frames
        })
    },
    see: (job, frame) => once(job, frame, async stage => ({ facts: restOf(stage), picture: await stage.drawing.picture(undefined, fineness(stage.seen)) })),
    look: (job, frame, where, asked) => drawn({ ...job, frames: [frame] },
      async (drawing, seen): Promise<Scaled | undefined> => {
        const region = where === undefined ? allOf(seen) : await drawing.find(where)
        if (!region?.width || !region.height) return undefined
        const scale = Math.min(asked, TALLEST / Math.max(region.width, region.height))
        return { picture: await drawing.picture(region, scale), width: Math.round(region.width * scale), height: Math.round(region.height * scale), scale, region }
      },
      async ({ all: [seen] }) => seen),
    layout: (job, frame) => unseen(job, frame, drawing => drawing.run(readLayout, MARK, OURS, PLAIN, FREE)),
    find: (job, frame, selector) => unseen(job, frame, drawing => drawing.run(find, selector, MARK)),
    during: (job, frame, asked) => once(job, frame, stage => inState(stage, asked)),
    under: (job, frame, asked) => once(job, frame, stage => under(stage, asked)),
    after: (job, frame, asked) => once(job, frame, stage => atMoments(stage, asked)),
    cases: (job, frame, asked) => inCases(work => once(job, frame, work), asked),
  }
}

/** Whether a family was drawn by another one, which its author should know. */
export const swapped = ({ asked, drew }: Font): boolean => !SYSTEM.test(asked) && !same(asked, drew)
/** Whether a font is only on this machine. */
export const local = ({ asked, carried }: Font): boolean => !carried && !SYSTEM.test(asked) && !families.has(asked.toLowerCase())
