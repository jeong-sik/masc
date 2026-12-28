import { FULL_SPEED, type Line, type Pulse, type PulseMark } from './song'

export type ReportPulse = (song: number, offset: number, pulse: Pulse) => void

// An in-place edit can replace the objects while the same beat is sounding.
function sameBeat(a: PulseMark | undefined, b: PulseMark): boolean {
  if (a === b) return true
  if (!a || a.at !== b.at || a.value.beat !== b.value.beat || a.value.beats !== b.value.beats) return false
  return a.value.counting
    ? b.value.counting && a.value.bar === b.value.bar && a.value.bars === b.value.bars
    : !b.value.counting
}

/** One cursor follows the actual timeline through a count-in and repeated passes. */
export class PulseCursor {
  private previous: PulseMark | undefined

  constructor(private readonly report: ReportPulse) {}

  reset(): void {
    this.previous = undefined
  }

  /** The first sample after a seek can already be partway through a beat.
   * Report that beat too. The player splits the block at every loop boundary. */
  read(song: number, { pulses }: Line, whole: number, part: number, speed: number, start: number, length: number): void {
    if (!pulses?.length) return
    let low = 0, high = pulses.length
    while (high - low > 1) {
      const middle = (low + high) >> 1
      if (pulses[middle]!.at <= whole) low = middle
      else high = middle
    }
    for (let index = low; index < pulses.length; index++) {
      const mark = pulses[index]!
      const offset = Math.ceil(((mark.at - whole) * FULL_SPEED - part) / speed)
      if (offset >= length) break
      if (sameBeat(this.previous, mark)) continue
      this.previous = mark
      this.report(song, start + Math.max(0, offset), mark.value)
    }
  }
}
