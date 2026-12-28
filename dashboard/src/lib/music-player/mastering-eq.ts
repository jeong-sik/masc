const BASS_HZ = 180
const MID_HZ = 1000
const TREBLE_HZ = 4500
// At lower sample rates move all three bands together to keep the high
// shelf below Nyquist. The file and normal playback rates use the same Hz.
const FULL_BAND_RATE = 12_000
const MEMORY_FLOOR = 1e-10

/** One channel, transposed direct form II. Both memories belong to one
 * filter. Clearing just one at a zero crossing would change the response. */
class Band {
  private readonly sin: number
  private readonly cos: number
  private db = 0
  private b0 = 1
  private b1 = 0
  private b2 = 0
  private a1 = 0
  private a2 = 0
  private first = 0
  private second = 0

  constructor(omega: number, private readonly kind: 'low' | 'peak' | 'high') {
    this.sin = Math.sin(omega)
    this.cos = Math.cos(omega)
  }

  get ringing(): boolean { return this.first !== 0 || this.second !== 0 }

  reset(): void {
    this.first = this.second = 0
  }

  // W3C Audio EQ Cookbook §2. Normalize the denominator once per gain
  // change. The two shelves are mirror images, with unit shelf slope.
  configure(db: number): void {
    if (this.db === db) return
    this.db = db
    if (db === 0) {
      this.reset()
      return
    }
    const a = 10 ** (db / 40)
    if (this.kind === 'peak') {
      const alpha = this.sin / 2 // Q = 1
      const divisor = 1 + alpha / a
      this.b0 = (1 + alpha * a) / divisor
      this.b1 = this.a1 = -2 * this.cos / divisor
      this.b2 = (1 - alpha * a) / divisor
      this.a2 = (1 - alpha / a) / divisor
      return
    }
    const sign = this.kind === 'low' ? 1 : -1
    const c = sign * this.cos, width = Math.sqrt(2 * a) * this.sin
    const plus = a + 1, minus = a - 1
    const divisor = plus + minus * c + width
    this.b0 = a * (plus - minus * c + width) / divisor
    this.b1 = 2 * sign * a * (minus - plus * c) / divisor
    this.b2 = a * (plus - minus * c - width) / divisor
    this.a1 = -2 * sign * (minus + plus * c) / divisor
    this.a2 = (plus + minus * c - width) / divisor
  }

  sample(input: number): number {
    if (this.db === 0) return input
    const output = this.b0 * input + this.first
    this.first = this.b1 * input - this.a1 * output + this.second
    this.second = this.b2 * input - this.a2 * output
    if (input === 0 && Math.abs(this.first) + Math.abs(this.second) < MEMORY_FLOOR) this.reset()
    return output
  }
}

export class Equalizer {
  private readonly bass: Band
  private readonly mid: Band
  private readonly treble: Band

  constructor(rate: number) {
    const step = 2 * Math.PI / Math.max(rate, FULL_BAND_RATE)
    this.bass = new Band(step * BASS_HZ, 'low')
    this.mid = new Band(step * MID_HZ, 'peak')
    this.treble = new Band(step * TREBLE_HZ, 'high')
  }

  get ringing(): boolean { return this.bass.ringing || this.mid.ringing || this.treble.ringing }

  configure(bass: number, mid: number, treble: number): void {
    this.bass.configure(bass)
    this.mid.configure(mid)
    this.treble.configure(treble)
  }

  reset(): void {
    this.bass.reset()
    this.mid.reset()
    this.treble.reset()
  }

  sample(input: number): number {
    return this.treble.sample(this.mid.sample(this.bass.sample(input)))
  }
}
