// What the page and the audio thread tell each other.
import type { Order, Where } from './core'

export const PLAYER = 'masc-music-player'

/** What a new player is made with. */
export interface Setup {
  /** The arithmetic (tools/sound) as WebAssembly. */
  readonly program: ArrayBuffer
}

export type ToAudio = Order | { readonly kind: 'close' }

/** `at` is the frame of the audio context where it is true. */
export type ToPage =
  | { readonly kind: 'place'; readonly at: number; readonly where: Where }
  | { readonly kind: 'ended'; readonly song: number }
  /** Nothing plays, nothing is prepared, and nothing can be heard any more. */
  | { readonly kind: 'silent' }
  | { readonly kind: 'failed'; readonly why: string }
