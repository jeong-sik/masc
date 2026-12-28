import type { Arithmetic } from './arithmetic'

// tools/music-rules/sounder.ml emits kind, length and payload. The first
// word of each note order identifies a single sounding recording, even
// when the same key is struck twice or layered across several samples.
const LEARN = 1, MOVE = 2, BEGIN = 3, LET_GO = 4, CUT_OFF = 5, END = 6
const HEADER_WORDS = 2

/** Observe the measuring pass only. A pedal release, key lift and forced
 * cut can all arrive at A. Wait for the first actual rendered frame after
 * those orders before deciding to normalize the sound in the excerpt. */
export class WavePerformance implements Arithmetic {
  private readonly held = new Set<number>()
  private inside = false
  private heard = false

  constructor(private readonly audio: Arithmetic) {}

  start() { this.inside = true }
  get performed() { return this.heard }

  room(count: number) { return this.audio.room(count) }

  follow(orders: readonly number[]) {
    this.audio.follow(orders)
    if (this.heard) return
    for (let at = 0; at < orders.length; at += HEADER_WORDS + orders[at + 1]!) {
      const id = orders[at + HEADER_WORDS]!
      switch (orders[at]) {
        case LEARN:
        case MOVE:
          break
        case BEGIN:
          this.held.add(id)
          break
        case LET_GO:
        case CUT_OFF:
        case END:
          this.held.delete(id)
          break
        default:
          throw new Error('알 수 없는 연주 명령이 있어 구간 음량을 계산하지 못했습니다.')
      }
    }
  }

  render(left: Float32Array, right: Float32Array, at: number, frames: number) {
    this.audio.render(left, right, at, frames)
    if (this.inside && frames > 0 && this.held.size) {
      this.heard = true
      this.held.clear()
    }
  }
}
