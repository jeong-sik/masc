// What the page and the audio thread tell each other.
import type { Order, Where } from './core'
import type { Pulse } from './song'

export const PLAYER = 'masc-music-player'

// A band usually peaks at 0.05 to 0.15 in the synthesizer. The worklet
// leaves room for this gain and a WAV can preserve this playback level.
export const OUTPUT_GAIN = 4

/** What a new player is made with. */
export interface Setup {
  /** The arithmetic (tools/sound) as WebAssembly. */
  readonly program: ArrayBuffer
}

export type ToAudio = Order | { readonly kind: 'close' }

/** `at` is the frame of the audio context where it is true. */
export type ToPage =
  | { readonly kind: 'place'; readonly at: number; readonly where: Where }
  | { readonly kind: 'pulse'; readonly at: number; readonly song: number; readonly pulse: Pulse }
  | { readonly kind: 'ended'; readonly song: number }
  /** Nothing plays, nothing is prepared, and nothing can be heard any more. */
  | { readonly kind: 'silent' }
  | { readonly kind: 'failed'; readonly why: string }
