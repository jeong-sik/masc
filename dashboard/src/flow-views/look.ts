/**
 * What a host supplies and what a drawing can report.
 *
 * A look draws the scene inside its own shadow root, lights what is lit, and says what a hand points at, opens or
 * pulls. It starts no clock, reads no server, keeps no fact and saves nothing. The screen does the rest once for
 * all looks: the cards and the answers, the questions before a save, undo and refusals, the way in for a keyboard
 * and a screen reader, the choice of the look.
 */

import type { ReadonlySignal } from '@preact/signals-react'
import type { Candle } from './candle'
import type { FlowScene } from './scene'

/** What a person can point at and open. */
export type Thing =
  | { readonly kind: 'keeper'; readonly id: string }
  | { readonly kind: 'flow'; readonly id: string }
  | { readonly kind: 'ask'; readonly id: string }

/** In CSS pixels from the upper left corner of the stage. */
export interface Box {
  readonly x: number
  readonly y: number
  readonly width: number
  readonly height: number
}

export interface StageSize {
  readonly width: number
  readonly height: number
  readonly dpr: number
}

/** Where a new line starts: at any event of a flow, or at a module that sends. */
export type LineStart =
  | { readonly kind: 'flow'; readonly id: string }
  | { readonly kind: 'sender'; readonly key: string }

/** An existing endpoint has its own move rules, distinct from adding a line. */
export type LineGrip = LineStart | { readonly kind: 'end'; readonly flow: string; readonly end: string }

/** What a hand did. Every call returns at once. What came of it shows in the next scene or in the screen's own words. */
export interface LookHand {
  /** The pointer is on this thing, or on nothing. `lit` follows. */
  readonly point: (thing: Thing | null) => void
  /** Opens the card of this thing beside the hand, and beside its box when no hand pressed. */
  readonly open: (thing: Thing) => void
  /** A viewer supplies just point and open. */
  readonly edits?: LookEdits
}

export interface LookEdits {
  /** Preview only. The drop goes through the same planner with current facts, including refusals. */
  readonly refusal: (from: LineGrip, keeper: string) => string | null
  /** Leads a line to a Keeper. The screen asks what it has to know, saves, and offers to undo it. */
  readonly connect: (from: LineStart, keeper: string) => void
  /** Leads the lines of a flow that end at one module (`SceneEnd.key`) to a Keeper instead. */
  readonly move: (flow: string, end: string, keeper: string) => void
  /** Turns a flow on or off, for a look that has a switch to press. */
  readonly switchFlow: (flow: string, on: boolean) => void
}

export interface LookStage {
  /** The look draws in here, and in here only. */
  readonly root: ShadowRoot
  readonly scene: ReadonlySignal<FlowScene>
  readonly size: ReadonlySignal<StageSize>
  /** The person asked for less motion. Each change gets one drawing, so it draws the end of a movement at once. */
  readonly still: ReadonlySignal<boolean>
  /** What is lit now: under the pointer, reached by keyboard, or held by an open card. */
  readonly lit: ReadonlySignal<Thing | null>
  readonly hand: LookHand
  /** The Keeper's face, 160 px square. Null until it is there: the look then draws the Keeper without it. */
  readonly portrait: (keeper: string) => HTMLImageElement | null
  /** What its candle looks like, for a look that draws the Keepers itself. Null until it is known. */
  readonly candle: (keeper: string) => Candle | null
  /** Asks for a frame, after a hand moved something that is in no signal. */
  readonly wake: () => void
  /** Ends every listener, worker and request the look started. */
  readonly signal: AbortSignal
}

export interface Frame {
  /** Milliseconds of the look's own clock. It stands still while nothing is drawn. */
  readonly now: number
  /** The time, in Unix seconds. It stops when the facts stop following the server. */
  readonly unix: number
}

export interface Drawing {
  /** Draws one frame. Answers whether something still moves: false until the next change, true for one more frame. */
  readonly draw: (frame: Frame) => boolean
  /** Where this thing stands now. Null when the look has no place for it. */
  readonly box: (thing: Thing) => Box | null
  /** Brings a thing into view. Only a look that scrolls, zooms or folds has it. */
  readonly reveal?: (thing: Thing) => void
}

export interface LookFont {
  /** `look-<look>-<face>`, so that no other look or page takes it by accident. */
  readonly family: string
  readonly url: string
  /** As in `@font-face`: `700`, or `100 900` for a variable font. */
  readonly weight: string
}

export interface LookModule {
  /** Only `:host` and what is inside it. */
  readonly css: string
  /**
   * How the look dresses what the screen hangs over it: `.lk-card` (`data-kind` is `keeper`, `flow`, `ask` or
   * `question`, `data-tint` the flow's colour) and `.lk-words`. It holds only inside the frame, and ends with the look.
   */
  readonly cards?: string
  readonly fonts: readonly LookFont[]
  readonly mount: (stage: LookStage) => Drawing
}

/** A look that cannot draw here: the browser gives it no WebGL2 context, or took the context away. */
export class NoGpu extends Error {}

/** The one way to a WebGL2 context. The browser keeps few of them, so the context is given back when the look ends. */
export function openGl(canvas: HTMLCanvasElement, signal: AbortSignal, options: WebGLContextAttributes = {}): WebGL2RenderingContext {
  const gl = canvas.getContext('webgl2', options)
  if (gl === null) throw new NoGpu('webgl2')
  signal.addEventListener('abort', () => gl.getExtension('WEBGL_lose_context')?.loseContext(), { once: true })
  return gl
}
