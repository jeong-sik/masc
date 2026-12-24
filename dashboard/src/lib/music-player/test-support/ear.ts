// An arithmetic for tests. It makes no sound, and remembers what it was told and when.
import type { Arithmetic } from '../arithmetic'

const [LEARN, MOVE, BEGIN, LET_GO, CUT_OFF, END] = [1, 2, 3, 4, 5, 6]
/** Numbers of an order before the controllers of a line. */
const LINE_SETTINGS = 7

export interface Struck {
  readonly at: number
  readonly line: number
  readonly key: number
  readonly velocity: number
}

export class Ear implements Arithmetic {
  frame = 0
  recordings = 0
  readonly struck: Struck[] = []
  /** The notes whose key is down, by their number. */
  readonly held = new Map<number, Struck>()
  /** How each line is set. */
  readonly lines = new Map<number, string>()
  readonly samples: number[] = []
  readonly blocks: number[] = []

  room(count: number) {
    let filled = 0
    return {
      fill: (part: Uint8Array) => {
        filled += part.byteLength / 2
      },
      finish: () => {
        if (filled !== count) throw new Error('samples are missing')
        return this.samples.push(count) - 1
      },
    }
  }

  follow(orders: readonly number[]): void {
    for (let at = 0; at < orders.length; at += 2 + orders[at + 1]!) {
      const own = orders.slice(at + 2, at + 2 + orders[at + 1]!)
      const kind = orders[at]!
      if (kind === LEARN) this.recordings += 1
      else if (kind === MOVE) this.lines.set(own[0]!, JSON.stringify(settingsOf(own)))
      else if (kind === BEGIN) {
        const [number, line, key, , velocity] = own as [number, number, number, number, number]
        const note = { at: this.frame, line, key, velocity }
        this.struck.push(note)
        this.held.set(number, note)
      } else if (kind === LET_GO || kind === CUT_OFF || kind === END) this.held.delete(own[0]!)
      else throw new Error(`not an order: ${kind}`)
    }
  }

  render(_left: Float32Array, _right: Float32Array, _at: number, frames: number): void {
    this.blocks.push(frames)
    this.frame += frames
  }

  /** The keys that are down, in order. */
  keys(): string[] {
    return [...this.held.values()].map(({ line, key, velocity }) => `${line}/${key}/${velocity}`).sort()
  }
}

/** Controllers come in any order. */
function settingsOf(own: readonly number[]) {
  const controls: string[] = []
  for (let at = LINE_SETTINGS; at < own.length; at += 2) controls.push(`${own[at]}=${own[at + 1]}`)
  return [own.slice(1, LINE_SETTINGS), controls.sort()]
}
