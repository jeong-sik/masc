// Draws a sheet and tells its author what came of it.
import { type A11yCheck, evaluateSemanticA11y } from './a11y.ts'
import type { Built } from './built.ts'
import type { Browser } from './eyes/browser.ts'
import { allOf, asWritten, draw, type Drawing, type Frame, type Region, type Seen, TALLEST } from './eyes/look.ts'
import { below, type Below, between } from './between.ts'
import { type BriefFinding, checkBriefFidelity } from './brief.ts'
import { type Cased, type Cases, inCases } from './cases.ts'
import { type Asset, compose, type Composed, type Cut, face } from './compose.ts'
import { toCss } from './css.ts'
import { toWoff2 } from './cut.ts'
import { find, type Found } from './eyes/found.ts'
import { MARK, type Part } from './expand.ts'
import { families } from './faces.ts'
import {
  type CustomFontAsset, type CustomFontReport, type FontLoadStatus, type FontStore, type Lacking,
  mergeCustomReport, type Unfetched, type Unheld, withCustomFonts,
} from './fonts.ts'
import { type Foundation, type Keep, SCREEN } from './foundation.ts'
import { DESK, nameOf, readFrame } from './frames.ts'
import { fold, folded, type Sized } from './board.ts'
import { ground } from './ground.ts'
import { house } from './house.ts'
import { lettersOf } from './letters.ts'
import { atMoments, type Still, type Strip, type Timed } from './moments.ts'
import { unnamed, unused } from './names.ts'
import { borrowedIn } from './parts/borrowed.ts'
import { type Came, setOut } from './parts/set-out.ts'
import { type Kit, sheetOf } from './parts/sheet.ts'
import { hold } from './promises.ts'
import type { Bound } from './protocol.ts'
import { crowdedIn, leadRules, type Leads, sayCrowded } from './specimen/crowded.ts'
import { isJudged, type Page } from './specimen.ts'
import { type Asked, inState, type Nothing, type Stage, type States } from './states.ts'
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

/** The parts of a draft beside each other, and what came of them. */
export interface Parts { readonly kit: Kit; readonly came: Came }
export interface Shown {
  readonly seen: Seen
  readonly picture: Buffer
  readonly glance: Buffer
  /** The parts that stand on it. */
  readonly built: Built
  /** None for a drawing of the page. */
  readonly parts?: Parts
}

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
  readonly fonts: readonly Font[]
  /** The families that it has the fonts of, in lower case. */
  readonly carried: readonly string[]
  readonly unfetched: readonly Unfetched[]
  readonly lacking: readonly Lacking[]
  readonly unheld: readonly Unheld[]
  readonly stray: readonly Stray[]
  /** What its parts have only by the page's own styles, said where they are shown without these. */
  readonly borrowed: readonly string[]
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
  /** What a selector finds on a sheet as it is drawn at a frame. Null for a text that is no selector. */
  find(job: Job, frame: Frame, selector: string): Promise<Found | null>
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

// A page for a phone is looked at larger than it is, so its picture has more pixels than the page. Parts are looked at from close by.
const NARROW = 480, FINE = 2
export const fineness = ({ frame, whole }: Pick<Seen, 'frame' | 'whole'>): number => (frame.width > NARROW && !frame.parts ? 1 : Math.max(1, Math.min(FINE, TALLEST / whole.height)))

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
  return [...new Map([...[narrow, wide].flatMap(width => readFrame(`${Math.round(width)}`) ?? []), ...frames.filter(f => !f.parts)].map(frame => [nameOf(frame), frame])).values()]
}
/** The axes that a sheet moves by their own names. */
const axesIn = (text: string) => [...new Set([...text.matchAll(/["']([A-Za-z]{4})["']\s+-?[\d.]/g)].map(m => m[1]!))]

interface Dressed {
  readonly cuts: readonly Cut[]
  readonly unfetched: readonly Unfetched[]
  readonly lacking: readonly Lacking[]
  readonly unheld: readonly Unheld[]
  readonly custom: readonly CustomFontReport[]
  readonly leads: Leads
}

export function openHand(browser: Browser, fonts: FontStore): Hand {
  const css = ({ foundation }: Job) => (foundation ? toCss(foundation.read, foundation.values) + ground(foundation.values) : '')
  const written = (job: Job) => [css(job), job.html, ...job.parts.map(p => p.html)].join('\n')

  /** Lays the sheet out at each frame, brings in the fonts it asks for there, and does the work. The first one can name `more` frames, which are only seen. */
  const drawn = async <T, R>(job: Job, at: (drawing: Drawing, seen: Seen, dress: (frame: Frame) => Promise<void>, built: Built, parts?: Parts) => Promise<T>, end: (drawing: Drawing, composed: Composed, all: readonly T[], dressed: Dressed) => Promise<R>, more?: (first: Seen) => { readonly frames: readonly Frame[]; readonly glimpsed: (seen: Seen) => void }): Promise<R> => {
    const activeFonts = job.fonts?.length ? withCustomFonts(fonts, job.fonts) : fonts
    const sheet = { html: job.html, lang: job.lang, css: css(job), parts: job.parts, assets: job.assets }, composed = compose(sheet), drawing = await draw(browser, composed.drawn)
    try {
      const all: T[] = [], source = written(job), letters = lettersOf([job.html, ...job.parts.map(p => p.html)]), axes = axesIn(source)
      const cuts = new Map<string, Cut>(), unfetched = new Map<string, Unfetched>(), lacking = new Map<string, Lacking>(), unheld = new Map<string, Unheld>(), custom = new Map<string, CustomFontReport>(), asked = new Set<string>()
      let leads: Leads = new Map()
      const dressing = (drawing: Drawing) => {
        let has = 0
        return async (frame: Frame): Promise<void> => {
          // Lines that are set in another font can end elsewhere and ask for more.
          for (;;) {
            const wanted = (await drawing.wants(frame)).filter(u => !asked.has(JSON.stringify(u)))
            for (const used of wanted) {
              asked.add(JSON.stringify(used))
              const worn = await activeFonts.wear(used, letters, axes)
              for (const c of worn.cuts) cuts.set(`${c.family}|${c.weight}|${c.italic}`, c)
              for (const u of worn.unfetched) unfetched.set(u.family, u)
              for (const l of worn.lacking) lacking.set(l.family, l)
              for (const u of worn.unheld) {
                // The same list is asked once for each weight.
                const list = `${u.first}|${u.last}`
                unheld.set(list, { ...u, letters: [...new Set(`${unheld.get(list)?.letters ?? ''}${u.letters}`)].join('') })
              }
              for (const r of worn.custom ?? []) custom.set(r.family.toLowerCase(), mergeCustomReport(custom.get(r.family.toLowerCase()), r))
            }
            // The page and the sheet of its parts bring in fonts for each other.
            if (cuts.size === has) return
            has = cuts.size
            await drawing.carry(rules([...cuts.values()], leads, false))
          }
        }
      }
      const dress = dressing(drawing)
      /** The parts stand on a page of their own. A specimen uses none of them. */
      const onSheet = async (frame: Frame): Promise<T> => {
        const kit = sheetOf({ ...sheet, html: job.specimen ? '' : job.html }), own = await draw(browser, kit.drawn, { brings: kit.brings })
        try {
          const wear = dressing(own), { seen, came } = await setOut(own, wear, frame, kit, job.lang)
          return await at(own, seen, wear, kit.parts.built, { kit, came })
        } finally { await own.close() }
      }
      const see = async (frame: Frame): Promise<Seen> => {
        await dress(frame)
        const seen = await drawing.see(frame), apart = job.specimen && job.foundation ? crowdedIn(seen, leads, job.foundation) : undefined
        if (!apart) return seen
        leads = apart
        await drawing.carry(rules([...cuts.values()], leads, false))
        return drawing.see(frame)
      }
      const pages = job.frames.filter(f => !f.parts)
      // A page that is not shown itself leaves all the same, with the fonts that it asks for.
      for (const frame of more && !pages.length ? [DESK] : settledAt(job)) await see(frame)
      for (const frame of job.frames) {
        if (frame.parts) { all.push(await onSheet(frame)); continue }
        const seen = await see(frame), also = frame === pages[0] ? more?.(seen) : undefined
        all.push(await at(drawing, seen, dress, composed.parts.built))
        // The frame that was asked for last stays the last one, since the fonts are read from it.
        for (const other of also?.frames ?? []) also!.glimpsed(await see(other))
      }
      return await end(drawing, composed, all, { cuts: [...cuts.values()], unfetched: [...unfetched.values()], lacking: [...lacking.values()], unheld: [...unheld.values()], custom: [...custom.values()], leads })
    } finally { await drawing.close() }
  }

  /** Lays it out at one frame, and hands it to whoever does something to it there. */
  const once = <T>(job: Job, frame: Frame, work: (stage: Stage) => Promise<T>): Promise<T> => drawn({ ...job, frames: [frame] },
    (drawing, seen, dress, built) => work({ browser, drawing, seen, dress, built, values: job.foundation?.values ?? new Map(), promises: heldIn(job), lang: job.lang }), async (_drawing, _composed, [came]) => came!)

  return {
    make: job => {
      const glimpsed: Seen[] = [], { specimen = false } = job
      let left: readonly Frame[] = []
      return drawn(job,
        async (drawing, seen, _dress, built, parts): Promise<Shown> => {
          const fine = fineness(seen), picture = await drawing.picture(seen.whole, fine), { width, height } = seen.whole, { columns, scale } = folded(width, height)
          // Only a page that is cut into columns has to be put together again.
          const glance = columns > 1 ? (await fold(browser, { picture, width, height })).picture : scale === fine ? picture : await drawing.picture(seen.whole, scale)
          return { seen, picture, glance, built, ...(parts ? { parts } : {}) }
        },
        async (drawing, { drawn: page, leaving, parts, misplaced, vain, stilled, outside, missing }, shown, { cuts, unfetched, lacking, unheld, custom, leads }): Promise<Made> => {
          const all = [...shown.map(s => s.seen), ...glimpsed].sort((a, b) => a.frame.width - b.frame.width), values: Values = job.foundation?.values ?? new Map(), carried = new Set(cuts.map(c => c.family.toLowerCase())), names = written(job).toLowerCase()
          const isMeant = job.foundation?.read.definitions.some(d => d.name === SCREEN && d.because !== undefined)
          const pages = all.filter(({ frame }) => !frame.parts), kit = shown.find(s => s.parts)?.parts?.kit
          const customByFamily = new Map(custom.map(r => [r.family.toLowerCase(), r]))
          const seenCustom = new Set<string>()
          const resolvedFonts: Font[] = (await drawing.fonts()).map(({ asked, drew }): Font => {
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
          for (const one of pages) {
            for (const m of one.measured) {
              if (!m.apca || m.meant !== undefined) continue
              const key = `${m.apca.id}|${m.apca.at ?? ''}|${m.apca.status}|${m.apca.measured ?? ''}`
              if (!apcaSeen.has(key)) apcaSeen.set(key, m.apca)
            }
          }
          const semanticSeen = new Map<string, A11yCheck>()
          const failedSemanticIds = new Set<string>()
          if (!specimen) {
            for (const one of pages) {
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
          // The pages that were counted were not read in the dark. A sheet of parts is none of them.
          const [widest] = shown.flatMap(s => (s.parts ? [] : [s.seen])).toSorted((a, b) => Number(a.frame.dark) - Number(b.frame.dark) || b.frame.width - a.frame.width)
          return {
            specimen, crowded: job.foundation ? sayCrowded(job.foundation, leads) : [],
            // A family draws the letters that it has, which can be the fewer ones on a page.
            fonts: resolvedFonts,
            stray: specimen ? [] : strays(await drawing.styles(), values),
            borrowed: kit && !specimen ? await borrowedIn(drawing, parts.built) : [],
            page: leaving(rules(cuts, leads, true)),
            shown, parts, misplaced, vain, stilled, missing, unfetched, lacking, unheld, carried: [...carried],
            // The specimen has no parts in it.
            ...(kit && specimen ? { parts: kit.parts, misplaced: kit.misplaced, vain: kit.vain, stilled: kit.stilled, missing: kit.missing } : {}),
            between: { measured: glimpsed.map(g => g.frame), left, below: specimen || isMeant ? undefined : below(pages.map(s => s.frame), pages[0]?.worn.rules.map(r => r.when) ?? []) },
            // How much there is of something, and how it goes together, is promised of a page. Beside each other parts can only keep a contrast.
            bounds: [...(job.foundation?.read.promises ?? []).flatMap(one => hold([one], values, all.filter(({ frame }) => (frame.parts ? one.measure === 'contrast' : !specimen || isJudged(one))))), ...house(all)],
            unnamed: unnamed([job.html, ...job.parts.map(p => p.html)].join('\n'), job.foundation?.read),
            // What a part is given is only in the page, and a part that stands nowhere is not in it.
            unused: job.foundation && !specimen ? unused([page, ...job.parts.map(p => p.html)].join('\n'), job.foundation.read) : [],
            refused: [...new Set([...outside.map(asWritten), ...drawing.refused])],
            a11y,
            briefFindings,
            usual: widest && usualIn(widest, job.foundation?.read, specimen),
          }
        },
        // Where its widths turn is tested with the engine, and no author could mend it.
        specimen ? undefined : ({ worn, whole }) => {
          const all = between(job.frames.filter(f => !f.parts), worn.rules.map(r => r.when), job.foundation?.values ?? new Map()), frames = whole.height > LONGEST ? [] : all.slice(0, MOST_BETWEEN)
          left = all.slice(frames.length)
          return { frames, glimpsed: seen => { glimpsed.push(seen) } }
        })
    },
    look: (job, frame, where, asked) => drawn({ ...job, frames: [frame] },
      async (drawing, seen): Promise<Scaled | undefined> => {
        const region = where === undefined ? allOf(seen) : await drawing.find(where)
        if (!region?.width || !region.height) return undefined
        const scale = Math.min(asked, TALLEST / Math.max(region.width, region.height))
        return { picture: await drawing.picture(region, scale), width: Math.round(region.width * scale), height: Math.round(region.height * scale), scale, region }
      },
      async (_drawing, _composed, [seen]) => seen),
    find: (job, frame, selector) => once(job, frame, ({ drawing }) => drawing.run(find, selector, MARK)),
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
