// How a page comes to stand still after it has opened. All that moves is stopped
// at instants, and told is what it does and what in it can harm: light that
// flashes, and movement that goes on for whoever asked for less of it. The draft
// stays as it is.
import { type Cell, sets, type Sheet } from './board.ts'
import { type Drawing, type Region, type Seen, TALLEST } from './eyes/look.ts'
import { type Move, type Opening, readOpening, stopAt } from './eyes/opening.ts'
import type { Pixels } from './eyes/png.ts'
import { MARK } from './expand.ts'
import { type Burst, busiest, type Flash, flashing } from './flashes.ts'
import { clipped, spanned, type Stage } from './states.ts'
import type { Values } from './values.ts'

export interface Timed {
  /** In ms after the page has opened. */
  readonly moments: readonly number[]
  /** The mark of an element, or all of the first screen. */
  readonly at: string | undefined
  readonly scale: number
}

export interface Strip extends Opening {
  /** What still changes its place, size or shape for whoever asked for less movement. */
  readonly restless: readonly Move[]
  /** The second that was looked at for flashes, and what they are where there are too many. None where nothing changes often enough. */
  readonly burst: (Burst & { readonly flash: Flash | undefined }) | undefined
  /** Whose picture it is: the mark of the element, or of what holds it where hardly anything is to be seen of that. */
  readonly shown: string | undefined
  /** What of the page is in the pictures. */
  readonly region: Region
  readonly picture: Sheet
  /** The page at rest, and the names of its values. */
  readonly seen: Seen
  readonly values: Values
}
/** There is no such element, or nothing there moves by itself. */
export interface Still { readonly missing: boolean }

/** What makes a thing change its place, size or shape. Colour and opacity do not: https://www.w3.org/TR/WCAG22/#dfn-motion-animation */
const MOVES = /^(transform|translate|rotate|scale|offset|perspective|zoom|top|right|bottom|left|inset|margin|padding|gap|width|height|(block|inline)-size|(min|max)-|font-size|letter-spacing|word-spacing|line-height|text-indent|flex|grid|background-position|object-position|clip-path|place|[xy][12]?|[cr][xy]|r|d|points)($|[- ])/
/** Many a page takes movement away by making it shorter than a screen can show. */
const A_PICTURE = 1000 / 60
const isMovement = ({ changes, when, duration, rounds }: Move): boolean => changes.some(c => MOVES.test(c.property)) && (when === 'scroll' || duration * (rounds ?? Infinity) >= A_PICTURE)

/** So many pictures of a second as a usual screen shows, each at so much of its size. */
const PICTURES = 60, SHARE = 1 / 8

/** Looks at the second in which something changes most often, on the screen that has it in its middle. */
async function flashesIn(drawing: Drawing, { frame, whole }: Seen, burst: Burst): Promise<Flash | undefined> {
  await drawing.run(stopAt, burst.from, true)
  const place = await drawing.find(`[${MARK}="${burst.what.at}"]`), height = Math.min(frame.height, whole.height)
  const screen = { x: 0, y: Math.max(0, Math.min(place ? place.y + (place.height - height) / 2 : 0, whole.height - height)), width: frame.width, height }
  const pictures: Pixels[] = []
  for (let i = 0; i <= PICTURES; i++) {
    await drawing.run(stopAt, burst.from + (i * 1000) / PICTURES, true)
    pictures.push(await drawing.pixels(screen, SHARE))
  }
  return flashing(pictures, 1 / SHARE)
}

export async function atMoments({ browser, drawing, seen, values }: Stage, { moments: asked, at, scale: wanted }: Timed): Promise<Strip | Still> {
  const { frame, whole } = seen, moments = [...new Set(asked)].sort((a, b) => a - b)
  // Without a word a browser takes what the machine is set to.
  const prefer = (motion: 'no-preference' | 'reduce') =>
    drawing.call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: frame.dark ? 'dark' : 'light' }, { name: 'prefers-reduced-motion', value: motion }] })
  await prefer('no-preference')
  const opening = await drawing.run(readOpening, MARK, at ?? null, moments)
  if (!opening?.moves.length) return { missing: !opening }

  // Something that comes from far away is seen on all of its way, and lies at one place in all pictures.
  const places = [opening.rest, ...opening.stands].flatMap(s => s.around ?? [])
  const region = places.length ? clipped(spanned(places), whole) : { x: 0, y: 0, width: frame.width, height: Math.min(frame.height, whole.height) }
  const scale = Math.min(wanted, TALLEST / Math.max(region.width, region.height)), size = { width: region.width * scale, height: region.height * scale }, cells: Cell[] = []
  for (const ms of moments) {
    await drawing.run(stopAt, ms, at !== undefined)
    cells.push({ ...size, picture: await drawing.picture(region, scale), label: `${ms.toLocaleString('en')}ms` })
  }
  const burst = busiest(opening.moves), flash = burst && await flashesIn(drawing, seen, burst)

  await prefer('reduce')
  const calm = await drawing.run(readOpening, MARK, at ?? null, [])
  const { shown: [least, most], ...sheet } = await sets(browser, cells.map(cell => [cell]))
  return {
    ...opening, restless: calm?.moves.filter(isMovement) ?? [], burst: burst && { ...burst, flash }, shown: opening.rest.around?.at, region,
    picture: { ...sheet, shown: [least * scale, most * scale] }, seen, values,
  }
}
