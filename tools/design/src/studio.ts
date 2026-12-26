// Draws a sheet and tells its author what came of it.
import type { Browser } from './eyes/browser.ts'
import { draw, type Drawing, type Frame, type Region, type Seen } from './eyes/look.ts'
import { assetsIn, compose, type Cut, expand, type Asset, type Expanded, face, type Part } from './compose.ts'
import { toCss } from './css.ts'
import { toWoff2 } from './cut.ts'
import { families } from './faces.ts'
import type { FontStore, Lacking, Unfetched } from './fonts.ts'
import type { Foundation } from './foundation.ts'
import { fold, folded, type Sized } from './board.ts'
import { ground } from './ground.ts'
import { house } from './house.ts'
import { lettersOf } from './letters.ts'
import { unnamed } from './names.ts'
import { hold } from './promises.ts'
import type { Bound } from './protocol.ts'
import { type Shape, shapeOf } from './shape.ts'
import { type Stray, strays } from './stray.ts'
import type { Values } from './values.ts'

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
  /** What the foundation promises and what every drawing does, with all that was measured. */
  readonly bounds: readonly Bound[]
  readonly fonts: readonly Font[]
  readonly unfetched: readonly Unfetched[]
  readonly lacking: readonly Lacking[]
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

const whole = (fonts: string) => {
  // They serve whoever looks at this drawing, and nobody elsewhere.
  for (const mark of ['data-eyes', 'data-n']) for (const e of document.querySelectorAll(`[${mark}]`)) e.removeAttribute(mark)
  document.querySelector('style[data-from="fonts"]')!.textContent = fonts
  return `<!doctype html>\n${document.documentElement.outerHTML}\n`
}

export interface Hand {
  make(job: Job): Promise<Made>
  /** An element of a sheet at its own size or larger, by a selector, or the whole of it. None when it is not drawn there. */
  look(job: Job, frame: Frame, where: string | undefined, scale: number): Promise<Sized | undefined>
}

const rules = (cuts: readonly Cut[], packed: boolean) => cuts.map(c => face(c, packed ? toWoff2(c.data) : undefined)).join('\n')
/** The axes that a sheet moves by their own names. */
const axesIn = (text: string) => [...new Set([...text.matchAll(/["']([A-Za-z]{4})["']\s+-?[\d.]/g)].map(m => m[1]!))]

interface Dressed { readonly cuts: readonly Cut[]; readonly unfetched: readonly Unfetched[]; readonly lacking: readonly Lacking[] }

export function openHand(browser: Browser, fonts: FontStore): Hand {
  const css = ({ foundation }: Job) => (foundation ? toCss(foundation.read, foundation.values) + ground(foundation.values) : '')
  const written = (job: Job) => [css(job), job.html, ...job.parts.map(p => p.html)].join('\n')

  /** Lays the sheet out at each frame, brings in the fonts it asks for there, and does the work. */
  const drawn = async <T, R>(job: Job, at: (drawing: Drawing, seen: Seen) => Promise<T>, end: (drawing: Drawing, parts: Expanded, all: readonly T[], dressed: Dressed) => Promise<R>): Promise<R> => {
    const drawing = await draw(browser, compose({ html: job.html, lang: job.lang, css: css(job), parts: job.parts, assets: job.assets }))
    try {
      const parts = await drawing.run(expand), all: T[] = [], source = written(job), letters = lettersOf([job.html, ...job.parts.map(p => p.html)]), axes = axesIn(source)
      const cuts = new Map<string, Cut>(), unfetched = new Map<string, Unfetched>(), lacking = new Map<string, Lacking>(), asked = new Set<string>()
      for (const frame of job.frames) {
        // Lines that are set in another font can end elsewhere and ask for more.
        for (;;) {
          const wanted = (await drawing.wants(frame)).filter(u => !asked.has(JSON.stringify(u)))
          if (!wanted.length) break
          const before = cuts.size
          for (const used of wanted) {
            asked.add(JSON.stringify(used))
            const worn = await fonts.wear(used, letters, axes)
            for (const c of worn.cuts) cuts.set(`${c.family}|${c.weight}|${c.italic}`, c)
            for (const u of worn.unfetched) unfetched.set(u.family, u)
            for (const l of worn.lacking) lacking.set(l.family, l)
          }
          if (cuts.size === before) break
          await drawing.carry(rules([...cuts.values()], false))
        }
        all.push(await at(drawing, await drawing.see(frame)))
      }
      return await end(drawing, parts, all, { cuts: [...cuts.values()], unfetched: [...unfetched.values()], lacking: [...lacking.values()] })
    } finally { await drawing.close() }
  }

  return {
    make: job => drawn(job,
      async (drawing, seen): Promise<Shown> => {
        const picture = await drawing.picture(), { width, height } = seen.whole, { columns, scale } = folded(width, height)
        // Only a page that is cut into columns has to be put together again.
        return { seen, picture, glance: columns > 1 ? (await fold(browser, { picture, width, height })).picture : scale < 1 ? await drawing.picture(undefined, scale) : picture }
      },
      async (drawing, parts, shown, { cuts, unfetched, lacking }): Promise<Made> => {
        const values: Values = job.foundation?.values ?? new Map(), last = shown.at(-1)!.seen, carried = new Set(cuts.map(c => c.family.toLowerCase()))
        return {
          fonts: (await drawing.fonts()).map(({ asked, drew }) => ({ asked, drew: drew[0] ?? '', carried: carried.has(asked.toLowerCase()) && drew.some(d => same(asked, d)) })),
          stray: strays(await drawing.styles(), values),
          page: await drawing.run(whole, rules(cuts, true)),
          shown, parts, unfetched, lacking,
          bounds: [...hold(job.foundation?.read.promises ?? [], values, shown.map(s => s.seen)), ...house(shown.map(s => s.seen))],
          missing: assetsIn(written(job)).filter(name => !job.assets.has(name)),
          unnamed: unnamed([job.html, ...job.parts.map(p => p.html)].join('\n'), job.foundation?.read),
          refused: drawing.refused.filter(a => !FONT_SERVICE.test(a)),
          shape: shapeOf(last.facts, last.counts, last.palette, last.frame.height),
        }
      }),
    look: (job, frame, where, scale) => drawn({ ...job, frames: [frame] },
      async (drawing, { whole }): Promise<Sized | undefined> => {
        const region: Region | undefined = where === undefined ? whole : await drawing.find(where)
        return region?.width && region.height ? { picture: await drawing.picture(region, scale), width: Math.round(region.width * scale), height: Math.round(region.height * scale) } : undefined
      },
      async (_drawing, _parts, [seen]) => seen),
  }
}

/** Whether a family was drawn by another one, which its author should know. */
export const swapped = ({ asked, drew }: Font): boolean => !SYSTEM.test(asked) && !same(asked, drew)
/** Whether a font is only on this machine. */
export const local = ({ asked, carried }: Font): boolean => !carried && !SYSTEM.test(asked) && !families.has(asked.toLowerCase())
