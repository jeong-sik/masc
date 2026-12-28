// Four different paths through a small room, expressed in frames at 48 kHz.
const DESIGN_RATE = 48_000
const PATHS = [1223, 1447, 1789, 2039] as const
const DECAY_SECONDS = 1.2 // -60 dB at low frequencies
const DAMPING_HZ = 5500
const MEMORY_FLOOR = 1e-10
const audible = (value: number) => Math.abs(value) < MEMORY_FLOOR ? 0 : value

class Reflection {
  private readonly samples: Float64Array
  private readonly feedback: number
  private readonly damping: number
  private damped = 0
  private head = 0
  private remaining = 0

  constructor(rate: number, frames: number) {
    const size = Math.max(1, Math.round(rate * frames / DESIGN_RATE))
    this.samples = new Float64Array(size)
    this.feedback = 10 ** (-3 * size / (rate * DECAY_SECONDS))
    this.damping = 1 - Math.exp(-2 * Math.PI * DAMPING_HZ / rate)
  }

  // Each write travels the entire line. A block containing only zeros
  // before the first reflection must not put the audio context to sleep.
  get ringing(): boolean { return this.remaining > 0 || this.damped !== 0 }

  reset(): void {
    this.samples.fill(0)
    this.damped = this.head = this.remaining = 0
  }

  read(): number {
    this.damped = audible(this.damped + this.damping * (this.samples[this.head]! - this.damped))
    return this.damped
  }

  write(input: number, reflected: number): void {
    const value = audible(input + reflected * this.feedback)
    this.samples[this.head] = value
    this.head++
    if (this.head === this.samples.length) this.head = 0
    if (value !== 0) this.remaining = this.samples.length
    else if (this.remaining > 0) this.remaining--
  }
}

/** A stereo send. Read all four paths before feeding any back into the
 * room. The normalized Hadamard mix conserves energy before attenuation. */
export class StereoRoom {
  private readonly a: Reflection
  private readonly b: Reflection
  private readonly c: Reflection
  private readonly d: Reflection
  left = 0
  right = 0

  constructor(rate: number) {
    this.a = new Reflection(rate, PATHS[0])
    this.b = new Reflection(rate, PATHS[1])
    this.c = new Reflection(rate, PATHS[2])
    this.d = new Reflection(rate, PATHS[3])
  }

  get ringing(): boolean {
    return this.a.ringing || this.b.ringing || this.c.ringing || this.d.ringing
  }

  reset(): void {
    this.a.reset()
    this.b.reset()
    this.c.reset()
    this.d.reset()
    this.left = this.right = 0
  }

  send(left: number, right: number): void {
    const a = this.a.read(), b = this.b.read(), c = this.c.read(), d = this.d.read()
    const sumAB = a + b, sumCD = c + d, diffAB = a - b, diffCD = c - d
    const l = left * Math.SQRT1_2, r = right * Math.SQRT1_2
    this.a.write(l, (sumAB + sumCD) / 2)
    this.b.write(r, (diffAB + diffCD) / 2)
    this.c.write(-l, (sumAB - sumCD) / 2)
    this.d.write(-r, (diffAB - diffCD) / 2)
    this.left = (sumAB - diffCD) / 2
    this.right = (sumAB + diffCD) / 2
  }
}
