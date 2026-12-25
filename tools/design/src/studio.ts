// Draws a sheet and tells its author what came of it.
import type { Browser } from './eyes/browser.ts'
import { draw, type Drawing, type Frame, type Region, type Seen } from './eyes/look.ts'
import { assetsIn, compose, expand, type Asset, type Expanded, type Part } from './compose.ts'
import { toCss } from './css.ts'
import { type Brought, families, type FontStore } from './fonts.ts'
import type { Foundation, Values } from './foundation.ts'
import { fold } from './board.ts'
import { ground } from './ground.ts'
import { unnamed } from './names.ts'
import { type Held, hold } from './promises.ts'
import { type Shape, shapeOf } from './shape.ts'
import { type Stray, strays } from './stray.ts'

export interface Job {
  readonly html: string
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
}

export interface Shown { readonly seen: Seen; readonly picture: Buffer; readonly glance: Buffer }

export interface Made {
  /** The page as it stands alone, with parts, fonts and pictures inside it. */
  readonly page: string
  readonly shown: readonly Shown[]
  readonly held: readonly Held[]
  readonly fonts: readonly Font[]
  readonly unfetched: Brought['failed']
  readonly stray: readonly Stray[]
  readonly parts: Expanded
  readonly missing: readonly string[]
  /** Custom properties that nothing gives a value. */
  readonly unnamed: readonly string[]
  readonly refused: readonly string[]
  readonly shape: Shape
}

const FONT_SERVICE = /^https:\/\/fonts\.(googleapis|gstatic)\.com\//
const SYSTEM = /^(-apple-system|blinkmacsystemfont|system-ui|ui-\w+(-\w+)?|serif|sans-serif|monospace|cursive|fantasy|math|emoji)$/i

const same = (asked: string, drew: string) => {
  const plain = (name: string) => name.toLowerCase().replace(/[\s_-]/g, '')
  return plain(drew).startsWith(plain(asked)) || plain(asked).startsWith(plain(drew))
}

const whole = () => {
  for (const e of document.querySelectorAll('[data-eyes]')) e.removeAttribute('data-eyes')
  return `<!doctype html>\n${document.documentElement.outerHTML}\n`
}

export interface Hand {
  make(job: Job): Promise<Made>
  /** A part of a sheet at its own size, or larger. */
  look(job: Job, frame: Frame, where: string | Region, scale: number): Promise<Buffer | undefined>
}

export function openHand(browser: Browser, fonts: FontStore): Hand {
  const css = ({ foundation }: Job) => (foundation ? toCss(foundation.read, foundation.values) + ground(foundation.values) : '')
  const written = (job: Job) => [css(job), job.html, ...job.parts.map(p => p.html)].join('\n')
  const lay = async (job: Job) => {
    const cuts = await fonts.known(written(job))
    const drawing = await draw(browser, compose({ html: job.html, lang: job.lang, css: css(job), parts: job.parts, cuts, assets: job.assets }))
    try { return { drawing, carried: new Set(cuts.map(c => c.family.toLowerCase())), parts: await drawing.run(expand) } }
    catch (problem) { await drawing.close(); throw problem }
  }

  /**
   * Lays the sheet out and does the work at each frame. When letters are
   * missing they are brought in, and the sheet is laid out again with them.
   */
  const drawn = async <T, R>(job: Job, at: (drawing: Drawing, seen: Seen) => Promise<T>, end: (laid: Awaited<ReturnType<typeof lay>>, all: readonly T[], unfetched: Brought['failed']) => Promise<R>): Promise<R> => {
    const unfetched = new Map<string, string>()
    for (;;) {
      const laid = await lay(job), all: T[] = []
      try {
        let added = 0
        for (const frame of job.frames) {
          const seen = await laid.drawing.see(frame)
          const brought = await fonts.bring(seen.facts.letters.filter(l => !unfetched.has(l.family)))
          for (const { family, why } of brought.failed) unfetched.set(family, why)
          added = brought.added
          if (added) break
          all.push(await at(laid.drawing, seen))
        }
        if (!added) return await end(laid, all, [...unfetched].map(([family, why]) => ({ family, why })))
      } finally { await laid.drawing.close() }
    }
  }

  return {
    make: job => drawn(job,
      async (drawing, seen): Promise<Shown> => {
        const picture = await drawing.picture()
        return { seen, picture, glance: await fold(browser, { picture, width: seen.whole.width, height: seen.whole.height }) }
      },
      async ({ drawing, carried, parts }, shown, unfetched): Promise<Made> => {
        const values: Values = job.foundation?.values ?? new Map(), last = shown.at(-1)!.seen
        return {
          fonts: (await drawing.fonts()).map(({ asked, drew }) => ({ asked, drew: drew[0] ?? '', carried: carried.has(asked.toLowerCase()) && drew.some(d => same(asked, d)) })),
          stray: strays(await drawing.styles(), values),
          page: await drawing.run(whole),
          shown, parts, unfetched,
          held: hold(job.foundation?.read.promises ?? [], values, shown.map(s => s.seen)),
          missing: assetsIn(written(job)).filter(name => !job.assets.has(name)),
          unnamed: unnamed([job.html, ...job.parts.map(p => p.html)].join('\n'), job.foundation?.read),
          refused: drawing.refused.filter(a => !FONT_SERVICE.test(a)),
          shape: shapeOf(last.facts, last.counts, last.palette, last.frame.height),
        }
      }),
    look: (job, frame, where, scale) => drawn({ ...job, frames: [frame] },
      async drawing => { const region = typeof where === 'string' ? await drawing.find(where) : where; return region && await drawing.picture(region, scale) },
      async (_, [picture]) => picture),
  }
}

/** Whether a family was drawn by another one, which its author should know. */
export const swapped = ({ asked, drew }: Font): boolean => !SYSTEM.test(asked) && !same(asked, drew)
/** Whether a font is only on this machine. */
export const local = ({ asked, carried }: Font): boolean => !carried && !SYSTEM.test(asked) && !families.has(asked.toLowerCase())
