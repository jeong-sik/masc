/**
 * Where a look stands: its shadow root, its clock and its end.
 *
 * The clock is here and not in the looks, so that no look can go on drawing behind a hidden tab, in front of a
 * person who asked for less motion, or after another look took its place.
 */

import { computed, effect, signal, type ReadonlySignal } from '@preact/signals-react'
import { NoGpu, type Drawing, type LookHand, type LookModule, type StageSize, type Thing } from './look'
import type { Candle } from './candle'
import type { FlowScene } from './scene'

const STAGE_CSS = `
:host{all:initial;display:block;position:absolute;inset:0;contain:strict;container-type:size;isolation:isolate}
*,*::before,*::after{box-sizing:border-box}
/* The host is a size container. In translate(), percentages are the caption's own border box. */
:host .flow-caption {
  --inset: 8px;
  position:absolute; left:0; top:0; width:max-content;
  max-width:min(var(--caption-limit, 100%), 100cqw - 2 * var(--inset));
  white-space:normal; overflow-wrap:anywhere;
  translate:
    clamp(var(--inset), var(--caption-x), 100cqw - 100% - var(--inset))
    clamp(var(--inset), var(--caption-y), 100cqh - 100% - var(--inset));
}
:host([data-still]) *,:host([data-still]) *::before,:host([data-still]) *::after{animation:none!important;transition:none!important}
`
/** A frame that comes later than this (a hidden tab, a busy machine) moves the look's clock no further. */
const LONGEST_STEP_MS = 100
/** What moves by itself is drawn this often. A hand on the stage gets every frame the screen has. */
const CALM_FRAME_MS = 1000 / 30
const HAND_LASTS_MS = 1500

/** The Keepers' faces, read when a look first asks for one. */
export interface Faces {
  readonly loaded: ReadonlySignal<ReadonlyMap<string, HTMLImageElement>>
  readonly want: (keeper: string) => void
}

export interface StageProps {
  readonly scene: ReadonlySignal<FlowScene>
  readonly lit: ReadonlySignal<Thing | null>
  readonly hand: LookHand
  readonly faces: Faces
  readonly candles: ReadonlySignal<ReadonlyMap<string, Candle>>
  readonly still: ReadonlySignal<boolean>
  /** Unix seconds. It ticks each second, and stops when the facts stop following the server. */
  readonly clock: ReadonlySignal<number>
  /** The look's files are here and it draws next: the moment to end the look before it, so that two never draw at once. */
  readonly onReady?: () => void
  /** The look threw, or lost its context. It is closed by then. */
  readonly onFail: (error: unknown) => void
  /** Ends the look: another one was chosen, or the screen was left. */
  readonly signal: AbortSignal
}

/** A host can offer replies, connection edits, both or neither. Never widen the source's permissions. */
export function sceneForHand(scene: FlowScene, hand: Pick<LookHand, 'edits' | 'opensAnswerForm'>): FlowScene {
  const flows = !hand.edits && scene.flows?.some(flow => flow.canChange)
    ? scene.flows.map(flow => flow.canChange ? { ...flow, canChange: false } : flow)
    : scene.flows
  const asks = !hand.opensAnswerForm && scene.asks?.some(ask => ask.canAnswer)
    ? scene.asks.map(ask => ask.canAnswer ? { ...ask, canAnswer: false } : ask)
    : scene.asks
  return flows === scene.flows && asks === scene.asks ? scene : { ...scene, flows, asks }
}

function isField(target: EventTarget | null): boolean {
  return target instanceof HTMLInputElement || target instanceof HTMLTextAreaElement
    || target instanceof HTMLSelectElement || (target instanceof HTMLElement && target.isContentEditable)
}

function sheetOf(text: string): CSSStyleSheet {
  const sheet = new CSSStyleSheet()
  sheet.replaceSync(text)
  return sheet
}

/** Fonts first: a look measures its words before it draws them. Null when the look was ended meanwhile. */
export async function openStage(box: HTMLElement, look: LookModule, props: StageProps): Promise<Drawing | null> {
  if (props.signal.aborted) return null
  const fonts = look.fonts.map(({ family, url, weight }) => new FontFace(family, `url(${JSON.stringify(url)})`, { weight }))
  await Promise.all(fonts.map((font) => font.load()))
  if (props.signal.aborted) return null
  props.onReady?.()
  // The owner can close this view while replacing the previous one.
  if (props.signal.aborted) return null

  const end = new AbortController()
  const host = document.createElement('div')
  const root = host.attachShadow({ mode: 'open' })
  root.adoptedStyleSheets = [sheetOf(STAGE_CSS), sheetOf(look.css)]
  for (const font of fonts) document.fonts.add(font)
  box.append(host)

  const measure = (): StageSize => ({ width: host.clientWidth, height: host.clientHeight, dpr: window.devicePixelRatio })
  const size = signal(measure())
  const resized = new ResizeObserver(() => { size.value = measure() })
  resized.observe(host)
  // A window that moves to a sharper screen keeps its size, so nothing else says that the picture is now too coarse.
  const followRatio = () => {
    const ratio = window.matchMedia?.(`(resolution: ${window.devicePixelRatio}dppx)`)
    ratio?.addEventListener('change', () => { size.value = measure(); followRatio() }, { once: true, signal: end.signal })
  }
  followRatio()

  let drawing: Drawing | null = null
  let asked = 0
  let clock = 0
  let last = 0
  let handUntil = 0
  const wake = () => { if (asked === 0 && !end.signal.aborted) asked = requestAnimationFrame(step) }
  const step = (at: number) => {
    asked = 0
    if (drawing === null) return
    if (last !== 0 && at > handUntil && at - last < CALM_FRAME_MS - 2) { wake(); return }
    if (last !== 0) clock += Math.min(at - last, LONGEST_STEP_MS)
    last = at
    try {
      if (drawing.draw({ now: clock, unix: props.clock.peek() }) && !props.still.peek()) wake()
      else last = 0
    } catch (error) { fail(error) }
  }
  const close = () => {
    if (end.signal.aborted) return
    cancelAnimationFrame(asked)
    end.abort()
    follow()
    resized.disconnect()
    host.remove()
    for (const font of fonts) document.fonts.delete(font)
  }
  const fail = (error: unknown) => { close(); props.onFail(error) }
  props.signal.addEventListener('abort', close, { once: true, signal: end.signal })

  const withHand = () => { handUntil = performance.now() + HAND_LASTS_MS; wake() }
  for (const type of ['pointermove', 'pointerdown', 'wheel'] as const) {
    root.addEventListener(type, withHand, { passive: true, signal: end.signal })
  }
  // The page hears the box and not the field inside it, so its single-key shortcuts would run while a person types here.
  root.addEventListener('keydown', (event) => {
    if (event instanceof KeyboardEvent && isField(event.target) && !event.metaKey && !event.ctrlKey && !event.altKey) event.stopPropagation()
  }, { signal: end.signal })
  root.addEventListener('webglcontextlost', () => fail(new NoGpu('context lost')), { capture: true, signal: end.signal })

  const scene = computed(() => sceneForHand(props.scene.value, props.hand))
  const follow = effect(() => {
    void scene.value
    void props.faces.loaded.value
    void props.candles.value
    if (look.followsClock !== false) void props.clock.value
    void props.lit.value
    void size.value
    host.toggleAttribute('data-still', props.still.value)
    wake()
  })
  try {
    drawing = look.mount({
      root, size, wake,
      scene, lit: props.lit, still: props.still, hand: props.hand, signal: end.signal,
      portrait: (keeper) => {
        const face = props.faces.loaded.peek().get(keeper)
        if (face === undefined) props.faces.want(keeper)
        return face ?? null
      },
      candle: (keeper) => props.candles.peek().get(keeper) ?? null,
    })
  } catch (error) { fail(error) }
  return end.signal.aborted ? null : drawing
}
