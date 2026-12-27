// Draws a sheet and tells its author what came of it.
import type { Browser } from './eyes/browser.ts'
import { allOf, asWritten, draw, type Drawing, type Frame, type Region, type Seen, TALLEST } from './eyes/look.ts'
import { between } from './between.ts'
import { type Cased, type Cases, inCases } from './cases.ts'
import { type Asset, compose, type Composed, type Cut, face } from './compose.ts'
import { toCss } from './css.ts'
import { toWoff2 } from './cut.ts'
import { find, type Found } from './eyes/found.ts'
import { MARK, type Part } from './expand.ts'
import { families } from './faces.ts'
import type { FontStore, Lacking, Unfetched, Unheld } from './fonts.ts'
import type { Foundation, Keep } from './foundation.ts'
import { nameOf, readFrame } from './frames.ts'
import { fold, folded, type Sized } from './board.ts'
import { ground } from './ground.ts'
import { type Habit, habitsOf, type Shared, usualOf } from './habits.ts'
import { house } from './house.ts'
import { lettersOf } from './letters.ts'
import { atMoments, type Still, type Strip, type Timed } from './moments.ts'
import { unnamed, unused } from './names.ts'
import { hold } from './promises.ts'
import type { Bound } from './protocol.ts'
import { crowdedIn, leadRules, type Leads, sayCrowded } from './specimen/crowded.ts'
import { isDecided, isJudged, type Page } from './specimen.ts'
import { type Asked, inState, type Nothing, type Stage, type States } from './states.ts'
import { type Stray, strays } from './stray.ts'
import { type Other, type Stressed, type Unchanged, under } from './stress.ts'
import { madeFor, type Values } from './values.ts'

export interface Job extends Page {
  readonly lang: string
  readonly foundation: { readonly read: Foundation; readonly values: Values } | undefined
  readonly parts: readonly Part[]
  readonly assets: ReadonlyMap<string, Asset>
  readonly frames: readonly Frame[]
}

export interface Font {
  readonly asked: string
  readonly drew: string
  /** Its letters are inside the page, so it looks the same everywhere. */
  readonly carried: boolean
  /** Somebody wrote its name. Any other is what a browser takes for words that no style gives a font. */
  readonly named: boolean
}

export interface Shown { readonly seen: Seen; readonly picture: Buffer; readonly glance: Buffer }

export interface Made extends Omit<Composed, 'drawn' | 'leaving' | 'outside'> {
  /** Nobody has written a page yet. Then nothing is held to a promise about one, and nothing is told of the styles of the specimen, which no author can mend. */
  readonly specimen: boolean
  /** The decided leads at which its lines lay on each other, before they were moved apart. */
  readonly crowded: readonly string[]
  /** The page as it stands alone, with parts, fonts and pictures inside it. */
  readonly page: string
  readonly shown: readonly Shown[]
  /** Widths that nobody asked for, some of them measured without a picture. */
  readonly between: { readonly measured: readonly Frame[]; readonly left: readonly Frame[] }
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
  /** What it looks like in a few words that can be counted, read where it is widest. */
  readonly habits: readonly Habit[]
  /** Those of them that models draw unasked. */
  readonly usual: Shared | undefined
}

const SYSTEM = /^(-apple-system|blinkmacsystemfont|system-ui|ui-\w+(-\w+)?|serif|sans-serif|monospace|cursive|fantasy|math|emoji)$/i

const same = (asked: string, drew: string) => {
  const plain = (name: string) => name.toLowerCase().replace(/[\s_-]/g, '')
  return plain(drew).startsWith(plain(asked)) || plain(asked).startsWith(plain(drew))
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

// A page for a phone is looked at larger than it is, so its picture has more pixels than the page.
const NARROW = 480, FINE = 2
export const fineness = ({ frame, whole }: Pick<Seen, 'frame' | 'whole'>): number => (frame.width > NARROW ? 1 : Math.max(1, Math.min(FINE, TALLEST / whole.height)))

/** At so many more widths a page is measured, and at none when it is longer than this, in px. */
const MOST_BETWEEN = 4, LONGEST = 8000

const rules = (cuts: readonly Cut[], leads: Leads, packed: boolean) => [...cuts.map(c => face(c, packed ? toWoff2(c.data) : undefined)), ...leadRules(leads)].join('\n')
/** What a drawing of this job can keep. A specimen keeps no promise about a page. */
const heldIn = ({ foundation, specimen }: Job): readonly Keep[] => (foundation?.read.promises ?? []).filter(promise => !specimen || isJudged(promise))
/** Where it is found what the lines of a specimen need. At the ends of its screens they need the same whichever frame is drawn, so one that is looked at alone shows them as all others do. */
const settledAt = ({ foundation, frames, specimen }: Job): readonly Frame[] => {
  if (!specimen || !foundation) return []
  const { narrow, wide } = madeFor(foundation.values)
  return [...new Map([...[narrow, wide].flatMap(width => readFrame(`${Math.round(width)}`) ?? []), ...frames].map(frame => [nameOf(frame), frame])).values()]
}
/** The axes that a sheet moves by their own names. */
const axesIn = (text: string) => [...new Set([...text.matchAll(/["']([A-Za-z]{4})["']\s+-?[\d.]/g)].map(m => m[1]!))]

interface Dressed { readonly cuts: readonly Cut[]; readonly unfetched: readonly Unfetched[]; readonly lacking: readonly Lacking[]; readonly unheld: readonly Unheld[]; readonly leads: Leads }

export function openHand(browser: Browser, fonts: FontStore): Hand {
  const css = ({ foundation }: Job) => (foundation ? toCss(foundation.read, foundation.values) + ground(foundation.values) : '')
  const written = (job: Job) => [css(job), job.html, ...job.parts.map(p => p.html)].join('\n')

  /** Lays the sheet out at each frame, brings in the fonts it asks for there, and does the work. The first one can name `more` frames, which are only seen. */
  const drawn = async <T, R>(job: Job, at: (drawing: Drawing, seen: Seen, dress: (frame: Frame) => Promise<void>, composed: Composed) => Promise<T>, end: (drawing: Drawing, composed: Composed, all: readonly T[], dressed: Dressed) => Promise<R>, more?: (first: Seen) => { readonly frames: readonly Frame[]; readonly glimpsed: (seen: Seen) => void }): Promise<R> => {
    const composed = compose({ html: job.html, lang: job.lang, css: css(job), parts: job.parts, assets: job.assets }), drawing = await draw(browser, composed.drawn)
    try {
      const all: T[] = [], source = written(job), letters = lettersOf([job.html, ...job.parts.map(p => p.html)]), axes = axesIn(source)
      const cuts = new Map<string, Cut>(), unfetched = new Map<string, Unfetched>(), lacking = new Map<string, Lacking>(), unheld = new Map<string, Unheld>(), asked = new Set<string>()
      let leads: Leads = new Map()
      const dress = async (frame: Frame): Promise<void> => {
        // Lines that are set in another font can end elsewhere and ask for more.
        for (;;) {
          const wanted = (await drawing.wants(frame)).filter(u => !asked.has(JSON.stringify(u)))
          if (!wanted.length) return
          const before = cuts.size
          for (const used of wanted) {
            asked.add(JSON.stringify(used))
            const worn = await fonts.wear(used, letters, axes)
            for (const c of worn.cuts) cuts.set(`${c.family}|${c.weight}|${c.italic}`, c)
            for (const u of worn.unfetched) unfetched.set(u.family, u)
            for (const l of worn.lacking) lacking.set(l.family, l)
            for (const u of worn.unheld) {
              // The same list is asked once for each weight.
              const list = `${u.first}|${u.last}`
              unheld.set(list, { ...u, letters: [...new Set(`${unheld.get(list)?.letters ?? ''}${u.letters}`)].join('') })
            }
          }
          if (cuts.size === before) return
          await drawing.carry(rules([...cuts.values()], leads, false))
        }
      }
      const see = async (frame: Frame): Promise<Seen> => {
        await dress(frame)
        const seen = await drawing.see(frame), apart = job.specimen && job.foundation ? crowdedIn(seen, leads, job.foundation) : undefined
        if (!apart) return seen
        leads = apart
        await drawing.carry(rules([...cuts.values()], leads, false))
        return drawing.see(frame)
      }
      for (const frame of settledAt(job)) await see(frame)
      for (const [i, frame] of job.frames.entries()) {
        const seen = await see(frame), also = i ? undefined : more?.(seen)
        all.push(await at(drawing, seen, dress, composed))
        // The frame that was asked for last stays the last one, since the fonts are read from it.
        for (const other of also?.frames ?? []) also!.glimpsed(await see(other))
      }
      return await end(drawing, composed, all, { cuts: [...cuts.values()], unfetched: [...unfetched.values()], lacking: [...lacking.values()], unheld: [...unheld.values()], leads })
    } finally { await drawing.close() }
  }

  /** Lays it out at one frame, and hands it to whoever does something to it there. */
  const once = <T>(job: Job, frame: Frame, work: (stage: Stage) => Promise<T>): Promise<T> => drawn({ ...job, frames: [frame] },
    (drawing, seen, dress, { parts: { built } }) => work({ browser, drawing, seen, dress, built, values: job.foundation?.values ?? new Map(), promises: heldIn(job), lang: job.lang }), async (_drawing, _composed, [came]) => came!)

  return {
    make: job => {
      const glimpsed: Seen[] = [], { specimen = false } = job
      let left: readonly Frame[] = []
      return drawn(job,
        async (drawing, seen): Promise<Shown> => {
          const fine = fineness(seen), picture = await drawing.picture(undefined, fine), { width, height } = seen.whole, { columns, scale } = folded(width, height)
          // Only a page that is cut into columns has to be put together again.
          return { seen, picture, glance: columns > 1 ? (await fold(browser, { picture, width, height })).picture : scale === fine ? picture : await drawing.picture(undefined, scale) }
        },
        async (drawing, { drawn: page, leaving, parts, misplaced, vain, stilled, outside, missing }, shown, { cuts, unfetched, lacking, unheld, leads }): Promise<Made> => {
          const all = [...shown.map(s => s.seen), ...glimpsed].sort((a, b) => a.frame.width - b.frame.width), values: Values = job.foundation?.values ?? new Map(), carried = new Set(cuts.map(c => c.family.toLowerCase())), names = written(job).toLowerCase()
          const widest = shown.map(s => s.seen).toSorted((a, b) => b.frame.width - a.frame.width)[0], habits = (widest ? habitsOf(widest) : []).filter(habit => !specimen || isDecided(habit, values))
          const chosen = new Set(job.foundation?.read.definitions.filter(d => d.because !== undefined).map(d => d.name))
          return {
            specimen, crowded: job.foundation ? sayCrowded(job.foundation, leads) : [],
            // A family draws the letters that it has, which can be the fewer ones on a page.
            fonts: (await drawing.fonts()).map(({ asked, drew }) => { const own = drew.find(d => same(asked, d)); return { asked, drew: own ?? drew[0] ?? '', carried: carried.has(asked.toLowerCase()) && own !== undefined, named: SYSTEM.test(asked) || names.includes(asked.toLowerCase()) } }),
            stray: specimen ? [] : strays(await drawing.styles(), values),
            page: leaving(rules(cuts, leads, true)),
            shown, parts, misplaced, vain, stilled, missing, unfetched, lacking, unheld, carried: [...carried],
            between: { measured: glimpsed.map(g => g.frame), left },
            bounds: [...(job.foundation?.read.promises ?? []).flatMap(promise => hold([promise], values, specimen && !isJudged(promise) ? [] : all)), ...house(all)],
            unnamed: unnamed([job.html, ...job.parts.map(p => p.html)].join('\n'), job.foundation?.read),
            // What a part is given is only in the page, and a part that stands nowhere is not in it.
            unused: job.foundation && !specimen ? unused([page, ...job.parts.map(p => p.html)].join('\n'), job.foundation.read) : [],
            refused: [...new Set([...outside.map(asWritten), ...drawing.refused])],
            habits, usual: widest && usualOf(habits, widest.frame, name => chosen.has(name)),
          }
        },
        // Where its widths turn is tested with the engine, and no author could mend it.
        specimen ? undefined : ({ worn, whole }) => {
          const all = between(job.frames, worn.rules.map(r => r.when), job.foundation?.values ?? new Map()), frames = whole.height > LONGEST ? [] : all.slice(0, MOST_BETWEEN)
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
