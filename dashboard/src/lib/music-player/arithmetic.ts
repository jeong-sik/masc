// The arithmetic of tools/sound. It follows orders of the rules and knows nothing of music.

/** What the program exports (tools/sound/src/lib.rs). A player and a list are addresses. */
interface Exports {
  readonly memory: WebAssembly.Memory
  sound_new(rate: number): number
  samples_new(player: number, count: number): void
  samples_next(player: number, count: number): number
  sound_add(player: number): number
  sound_words(player: number, count: number): number
  sound_follow(player: number): number
  sound_render(player: number, frames: number): number
}

/** What `sound_follow` answers (`Trouble` in tools/sound/src/orders.rs). */
const TROUBLE = [
  null,
  'the numbers end inside an order',
  'not an order',
  'a recording has the wrong number',
  'a recording lies outside its samples',
  'a note names no recording',
  'a note is on no line',
  'a note begins that sounds already',
  'no such note sounds',
]

const SAMPLE = 2
const STEREO = 2

/** Room for the samples of a font, which come part by part. */
export interface Room {
  /** Takes in the next samples. */
  fill(samples: Uint8Array): void
  /** The number of the samples in the orders. */
  finish(): number
}

export interface Arithmetic {
  room(count: number): Room
  follow(orders: readonly number[]): void
  /** Writes the next `frames` frames from `at` on. */
  render(left: Float32Array, right: Float32Array, at: number, frames: number): void
}

export function arithmeticOf(program: BufferSource, rate: number): Arithmetic {
  const instance = new WebAssembly.Instance(new WebAssembly.Module(program))
  const wasm = instance.exports as unknown as Exports
  const player = wasm.sound_new(rate)
  return {
    room(count) {
      wasm.samples_new(player, count)
      return {
        fill(part) {
          const next = wasm.samples_next(player, part.byteLength / SAMPLE)
          new Uint8Array(wasm.memory.buffer, next, part.byteLength).set(part)
        },
        finish: () => wasm.sound_add(player),
      }
    },
    follow(orders) {
      if (orders.length === 0) return
      const words = wasm.sound_words(player, orders.length)
      new Int32Array(wasm.memory.buffer, words, orders.length).set(orders)
      const answer = wasm.sound_follow(player)
      if (answer !== 0) throw new Error(`the sound cannot follow: ${TROUBLE[answer] ?? answer}`)
    },
    render(left, right, at, frames) {
      const sound = new Float32Array(wasm.memory.buffer, wasm.sound_render(player, frames), STEREO * frames)
      for (let i = 0; i < frames; i++) {
        left[at + i] = sound[STEREO * i]!
        right[at + i] = sound[STEREO * i + 1]!
      }
    },
  }
}
