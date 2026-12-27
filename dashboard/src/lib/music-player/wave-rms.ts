/** The encoder and meter must apply exactly the same final envelope. */
export function fadeAt(frame: number, frames: number, fade: number): number {
  return fade === 0 || frames === 1 ? 1 : Math.min(1, (frames - frame - 1) / fade)
}

/** The release length is known only after the first pass. Accumulate the
 * body immediately and keep only enough recent frames to remove trailing
 * silence and measure the final fade without running the synthesizer again. */
export class WaveRms {
  private readonly recent: Float32Array
  private seen = 0
  private energy = 0
  private peak = 0

  constructor(private readonly target: number, private readonly capacity: number) {
    this.recent = new Float32Array(capacity * 2)
  }

  private include(at: number, weight: number): void {
    const left = this.recent[at]! * weight, right = this.recent[at + 1]! * weight
    this.energy += left * left + right * right
    this.peak = Math.max(this.peak, Math.abs(left), Math.abs(right))
  }

  push(left: number, right: number): void {
    const at = (this.seen % this.capacity) * 2
    if (this.seen >= this.capacity) this.include(at, 1)
    this.recent[at] = left
    this.recent[at + 1] = right
    this.seen++
  }

  finish(frames: number, fade: number): number {
    for (let i = Math.max(0, this.seen - this.capacity); i < frames; i++)
      this.include((i % this.capacity) * 2, fadeAt(i, frames, fade))
    if (this.peak === 0) throw new Error('마지막 페이드 뒤에 음량을 맞출 소리가 없습니다.')
    const rms = Math.sqrt(this.energy / (2 * frames))
    return Math.min(this.target / rms, 1 / this.peak)
  }
}
