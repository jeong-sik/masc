// The mouse on its way to where a script puts it. The SDK sets it down there at
// once. A person's hand passes what lies between, and a page can count on that.
import { setTimeout as delay } from 'node:timers/promises'
import type { Fields, Json } from './errors.ts'

export interface Point { x: number; y: number }

/** One step for each frame that a screen shows. */
const STEP_MS = 16
const MS_PER_PIXEL = 0.25
/** A script waits for all of it at each press. It is as much as leaves a few points on the way. */
const LONGEST_MS = 100
/** How long a page may take to say what lies at a point, or to take a step of the mouse. */
const POINTED_MS = 500
/** How long a menu may take to close after the mouse has left it. */
const CLOSED_MS = 1_000
/** How long a page may take to say, before the mouse is set down, that it is still the same. */
const SAME_MS = 2_000
/** Where no element of a page is. */
const OUTSIDE: Point = { x: -1, y: -1 }

/** Where the mouse comes from in a page that it has not been in: not far off, and inside the page however small that is. */
const entry = ({ x, y }: Point): Point => ({ x: x * 0.75, y: y * 0.75 })

/** The points on the way, without both ends. They lie close together at the ends, where a hand is slow. */
function between(from: Point, to: Point): Point[] {
  const steps = Math.floor(Math.min(LONGEST_MS, Math.hypot(to.x - from.x, to.y - from.y) * MS_PER_PIXEL) / STEP_MS)
  return Array.from({ length: Math.max(0, steps - 1) }, (_, step) => {
    const time = (step + 1) / steps, gone = time * time * (3 - 2 * time)
    return { x: from.x + (to.x - from.x) * gone, y: from.y + (to.y - from.y) * gone }
  })
}

/** Why the mouse is not set down at a point that a script chose. */
const REFUSALS = {
  dialog: 'A dialog opened as the mouse moved. It was not set down.',
  gone: 'The page changed as the mouse moved. It was not set down.',
  covered: 'Something else is at the target since the mouse moved. It was not set down.',
  silent: 'The page stopped answering as the mouse moved. It was not set down.',
} as const

/** What became of the target: another document is there, something lies over it, or neither. */
type Target = 'gone' | 'covered' | 'same'

interface Frames { frame: { id: string; loaderId: string }; childFrames?: Frames[] }
/** Which document a frame shows. Every load has a number of its own. */
const documentIn = ({ frame, childFrames = [] }: Frames, id: string): string | undefined =>
  frame.id === id ? frame.loaderId : childFrames.map(child => documentIn(child, id)).find(found => found !== undefined)

export interface Pointed {
  /** Asks the page, or the frame of another site, that the mouse is in. */
  ask: (method: string, params?: Fields) => Promise<Fields>
  /** Where the mouse was last, if it has been there. */
  from: Point | undefined
  /** Hears of each point that the page has taken, and of none when the mouse has left it. */
  reached: (point: Point | undefined) => void
  /** Aborted when a dialog opens in the page, which answers nothing from then on. */
  dialog: AbortSignal
}

/**
 * Moves the mouse near to where a `mouseMoved` of a script puts it. Says why it
 * must not be set down there, if what the script chose is not there any more.
 */
export async function approach(params: Fields, to: Point, { ask, from, reached, dialog }: Pointed): Promise<string | undefined> {
  const way = between(from ?? entry(to), to)
  if (way.length === 0) return undefined
  const opened = new Promise<undefined>(resolve => { dialog.addEventListener('abort', () => { resolve(undefined) }, { once: true }) })
  const soon = <T>(work: Promise<T>, limit = POINTED_MS) => Promise.race([work, delay(limit, undefined, { ref: false }), opened])
  const move = (point: Point) => soon(ask('Input.dispatchMouseEvent', { ...params, ...point }).then(() => { reached(point === OUTSIDE ? undefined : point) }, () => undefined))
  const there = async () => {
    // It takes a point of the document, and the mouse is at one of the window.
    const { pageX, pageY } = (await ask('Page.getLayoutMetrics'))['cssLayoutViewport'] as { pageX: number; pageY: number }
    const { backendNodeId, frameId } = await ask('DOM.getNodeForLocation', { x: Math.round(to.x + pageX), y: Math.round(to.y + pageY) })
    return { node: backendNodeId, frame: String(frameId) }
  }
  const shown = async (frame: string) => documentIn((await ask('Page.getFrameTree'))['frameTree'] as unknown as Frames, frame)

  const before = await soon(there().then(async found => ({ ...found, document: await shown(found.frame) })).catch(() => undefined))
  // A page that is slow to say what is there gets the mouse at once, as from the SDK.
  if (before === undefined) return dialog.aborted ? REFUSALS.dialog : undefined
  const target = async (): Promise<Target> => {
    const [found, document] = await Promise.all([there().catch(() => undefined), shown(before.frame)])
    if (document !== before.document) return 'gone'
    if (found?.node === before.node) return 'same'
    // A page can draw what is under the mouse anew, such as the icon of a button. It is not covered then:
    // the element that was there has no place in the page any more.
    const quads = await ask('DOM.getContentQuads', { backendNodeId: before.node }).then(({ quads }) => quads as Json[], () => [])
    return quads.length > 0 ? 'covered' : 'same'
  }
  const look = () => soon(target().catch((): Target => 'gone'), SAME_MS)
  let moved: Promise<unknown> = Promise.resolve()
  for (const point of way) {
    if (dialog.aborted) break
    moved = move(point)
    await delay(STEP_MS)
  }
  await moved
  let now = await look()
  if (now === 'covered') {
    // A menu that opened on the way stays open while the mouse is in it, and can lie over the target.
    // It closes when the mouse has left the page, some a while after. Then the mouse can be set down.
    await move(OUTSIDE)
    for (const until = Date.now() + CLOSED_MS; (now = await look()) === 'covered' && Date.now() < until;) await delay(STEP_MS)
  }
  if (dialog.aborted) return REFUSALS.dialog
  return now === 'same' ? undefined : REFUSALS[now ?? 'silent']
}
