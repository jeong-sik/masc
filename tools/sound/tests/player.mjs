// The rules and the arithmetic together, as the page will run them: MIDI
// messages go in, sound comes out.
import { readFileSync } from 'node:fs'
import { musicRules } from '../../music-rules/music-rules.mjs'

export const BLOCK = 64
const TROUBLE = [
  'nothing',
  'the numbers end inside an order',
  'not an order',
  'a recording has the wrong number',
  'a recording lies outside the samples',
  'a note names no recording',
  'a note is on no line',
  'a note begins that sounds already',
  'no such note sounds',
]

/** The arithmetic, compiled to WebAssembly. */
export function arithmetic(path) {
  return new WebAssembly.Module(readFileSync(path))
}

export class Player {
  constructor(module, rate) {
    this.rules = musicRules.player(rate)
    if (this.rules.refused) throw new Error(this.rules.refused)
    this.wasm = new WebAssembly.Instance(module).exports
    this.sound = this.wasm.sound_new(rate)
  }

  /** Takes all instruments that the messages ask for from one font. */
  prepare(bytes, messages) {
    const font = this.rules.read(bytes)
    if (font.refused) throw new Error(font.refused)
    this.wasm.samples_new(this.sound, font.soundSize)
    const samples = this.wasm.samples_next(this.sound, font.soundSize)
    new Uint8Array(this.wasm.memory.buffer, samples, 2 * font.soundSize).set(
      bytes.subarray(font.soundAt, font.soundAt + 2 * font.soundSize),
    )
    const sound = this.wasm.sound_add(this.sound)
    const uses = musicRules.uses()
    for (const message of messages) uses.hear(...message)
    for (const [bank, program] of uses.list()) {
      for (const step of font.prepare(sound, bank, program)) this.follow(step())
    }
  }

  follow(orders) {
    if (orders.length === 0) return
    const words = this.wasm.sound_words(this.sound, orders.length)
    new Int32Array(this.wasm.memory.buffer, words, orders.length).set(orders)
    const trouble = this.wasm.sound_follow(this.sound)
    if (trouble !== 0) throw new Error(`the sound cannot follow: ${TROUBLE[trouble]}`)
  }

  hear(port, status, first, second) {
    this.follow(this.rules.hear(port, status, first, second))
  }

  /** Writes left and right in turn into `out`, whole blocks at a time. */
  play(out) {
    for (let at = 0; at < out.length; at += 2 * BLOCK) {
      const frames = this.wasm.sound_render(this.sound, BLOCK)
      out.set(new Float32Array(this.wasm.memory.buffer, frames, 2 * BLOCK), at)
      this.follow(this.rules.pass(BLOCK))
    }
  }
}
