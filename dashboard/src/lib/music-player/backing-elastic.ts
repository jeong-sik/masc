// A grain lasts two hops. Search a short neighbourhood of the score time
// once per hop, independent of recording length and render block size.
const HOP_SECONDS = 0.012
const SEARCH_SECONDS = 0.013
const COARSE_STEPS = 64
const PROBES = 32
export const CENTS_PER_OCTAVE = 1200
const DISTANCE_WEIGHT = 0.002

export interface PitchPlan {
  readonly step: number
  readonly hop: number
  readonly radius: number
  readonly natural: boolean
}

export function pitchPlan(source: number, rate: number, cents: number,
  spans: readonly { readonly step: number }[]): PitchPlan {
  // Within a grain pitch determines the read increment. Its centre tracks
  // the anchor and tempo map.
  const step = source / rate * 2 ** (cents / CENTS_PER_OCTAVE)
  if (!Number.isFinite(step) || step <= 0) throw new Error('반주와 출력 장치의 표본 주파수를 확인하세요.')
  return {
    step,
    hop: Math.round(rate * HOP_SECONDS),
    radius: Math.max(1, Math.round(source * SEARCH_SECONDS)),
    natural: spans.every(span => Math.abs(span.step - step) <= 4 * Number.EPSILON * step),
  }
}

/** Both interpolation taps must be inside the file, trim and current pass. */
export function interpolate(data: Float32Array, position: number, first: number, last: number): number {
  if (position <= first) return data[first]!
  if (position >= last) return data[last]!
  const a = Math.floor(position)
  return data[a]! + (data[a + 1]! - data[a]!) * (position - a)
}

/** Waveform similarity overlap-add on a random-access local recording.
 * The two channels share a single phase and a single splice decision. */
export class Elastic {
  private readonly probes = new Uint32Array(PROBES)
  private count = 0
  private first = 0
  private last = 0
  private lastStart = 0
  private hop = 0
  private phase = -1
  private older = 0
  private newer = 0
  private weight = 0
  private offset = 0

  constructor(private readonly plan: PitchPlan) {}

  get active(): boolean { return this.hop > 0 }

  // Anchor the first attack at the requested position. Later grains reach
  // full volume one hop after they start, including across tempo changes.
  get lookahead(): number { return this.phase === this.hop ? this.hop : 0 }

  reset(first: number, last: number, fullSpeed: boolean): void {
    const { natural, step, hop } = this.plan
    this.phase = -1
    this.first = first
    this.last = last
    // Fit a complete outgoing and incoming half. If even a two-frame
    // overlap cannot fit, only bounded interpolation is possible.
    const room = Math.floor(((last - first) / step + 1) / 2)
    this.hop = (fullSpeed && natural) || room < 2 ? 0 : Math.min(hop, room)
    if (!this.active) return
    this.lastStart = last - (2 * this.hop - 1) * step
    const extent = Math.floor((this.hop - 1) * step) + 1
    this.count = Math.min(PROBES, extent)
    // Stagger the probes inside their cells so that a periodic waveform
    // whose period divides the stride is not judged at only one phase.
    for (let i = 0; i < this.count; i++) {
      this.probes[i] = Math.floor((i + (i % 3) / 3) * extent / this.count)
    }
  }

  advance(l: Float32Array, r: Float32Array, anchor: number): void {
    if (this.phase < 0) {
      this.older = this.newer = Math.min(this.lastStart, Math.max(this.first, anchor))
      this.phase = 0
    } else if (this.phase === this.hop) {
      this.older = this.newer + this.hop * this.plan.step
      const position = anchor - this.hop * this.plan.step
      this.newer = this.match(l, r, Math.min(this.lastStart, Math.max(this.first, position)))
      this.phase = 0
    }
    const t = this.phase / this.hop
    this.weight = t * t * (3 - 2 * t)
    this.offset = this.phase * this.plan.step
    this.phase++
  }

  read(data: Float32Array): number {
    const a = interpolate(data, this.older + this.offset, this.first, this.last)
    if (this.older === this.newer) return a
    const b = interpolate(data, this.newer + this.offset, this.first, this.last)
    return a + (b - a) * this.weight
  }

  // Compare both channels before summing so opposite-polarity stereo does
  // not masquerade as silence. Prefer the point nearest the clock on ties.
  private error(l: Float32Array, r: Float32Array, delta: number, target: number): number {
    const reference = Math.floor(this.older)
    let energy = 0, difference = 0
    for (let i = 0; i < this.count; i++) {
      const at = reference + this.probes[i]!
      const a = l[at]!, b = l[at + delta]!
      difference += (a - b) * (a - b)
      energy += a * a + b * b
      if (l !== r) {
        const c = r[at]!, d = r[at + delta]!
        difference += (c - d) * (c - d)
        energy += c * c + d * d
      }
    }
    const distance = (delta - target) / this.plan.radius
    return (energy > 0 ? difference / energy : 0) + DISTANCE_WEIGHT * distance * distance
  }

  private match(l: Float32Array, r: Float32Array, position: number): number {
    const target = position - this.older
    if (target === 0) return position
    const radius = Math.min(this.plan.radius, this.last - this.first)
    const from = Math.max(Math.ceil(this.first - this.older), Math.round(target) - radius)
    const to = Math.min(Math.floor(this.lastStart - this.older), Math.round(target) + radius)
    if (from >= to) return position

    let best = Math.min(to, Math.max(from, Math.round(target)))
    let cost = this.error(l, r, best, target)
    const stride = Math.max(1, Math.ceil(radius / COARSE_STEPS))
    for (let delta = from; delta <= to; delta += stride) {
      const score = this.error(l, r, delta, target)
      if (score < cost) {
        best = delta
        cost = score
      }
    }
    // Refine the best neighbourhood to one sample, then estimate the
    // minimum between its neighbours for sub-sample tuning.
    for (let step = stride; step > 1;) {
      step = Math.ceil(step / 2)
      const center = best
      for (let delta = center - step; delta <= center + step; delta += 2 * step) {
        if (delta < from || delta > to) continue
        const score = this.error(l, r, delta, target)
        if (score < cost) {
          best = delta
          cost = score
        }
      }
    }
    if (best === from || best === to) return this.older + best
    const before = this.error(l, r, best - 1, target), after = this.error(l, r, best + 1, target)
    const curvature = before + after - 2 * cost
    const fraction = curvature > 0 ? (before - after) / (2 * curvature) : 0
    return this.older + best + Math.max(-0.5, Math.min(0.5, fraction))
  }
}
