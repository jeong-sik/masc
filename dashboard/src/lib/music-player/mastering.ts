import { Equalizer } from './mastering-eq'
import { StereoRoom } from './mastering-room'

export interface Mastering {
  readonly enabled: boolean
  /** Percent, with zero bypassing the individual effect. */
  readonly drive: number
  readonly compression: number
  readonly reverb: number
  /** Signed dB. */
  readonly bass: number
  readonly mid: number
  readonly treble: number
  readonly gain: number
}

const PERCENT = 100
const RANGE_DB = 12
// Same exclusive rate bound as proofs/music_stages/MusicStagesLaws.v.
const RATE_LIMIT = 2 ** 18
const DRIVE = 4
const THRESHOLD_DB = -18
const MAX_RATIO = 8
const ATTACK_SECONDS = 0.005
const RELEASE_SECONDS = 0.1
const LIMIT_RELEASE_SECONDS = 0.05
const ROOM_RETURN = 0.5
const amplitude = (db: number) => 10 ** (db / 20)
const fraction = (rate: number, seconds: number) => -Math.expm1(-1 / (rate * seconds))
const percent = (n: unknown) => typeof n === 'number' && n >= 0 && n <= PERCENT
const decibels = (n: unknown) => typeof n === 'number' && Math.abs(n) <= RANGE_DB

function controls(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function requireSettings(value: unknown): asserts value is Mastering {
  if (!controls(value) || typeof value.enabled !== 'boolean'
    || !percent(value.drive) || !percent(value.compression) || !percent(value.reverb)
    || !decibels(value.bass) || !decibels(value.mid) || !decibels(value.treble) || !decibels(value.gain))
    throw new Error('마스터 효과는 0~100%, 음역과 출력은 -12~+12 dB로 지정하세요.')
}

/** Copy only the sound controls before a player or export worker waits for its resources. */
export function checkedMastering(value: unknown): Mastering {
  if (!controls(value)) throw new Error('마스터 효과 설정을 확인하세요.')
  const { enabled, drive, compression, reverb, bass, mid, treble, gain } = value
  const settings = { enabled, drive, compression, reverb, bass, mid, treble, gain }
  requireSettings(settings)
  return Object.freeze(settings)
}

// If e.g. 0.2 would round up when stored in the output buffer, use the
// preceding positive float. The usual ceilings (1 and 1/4) are exact.
function outputCeiling(value: number): number {
  if (!Number.isFinite(value) || value <= 0 || value > 1)
    throw new Error('출력 한도는 0보다 크고 1 이하여야 합니다.')
  const rounded = Math.fround(value)
  if (rounded > 0 && rounded <= value) return rounded
  const sample = Float32Array.of(value)
  const bits = new Uint32Array(sample.buffer)
  if (rounded > value) bits[0] = bits[0]! - 1
  if (sample[0] === 0) throw new Error('출력 한도가 표본으로 나타낼 수 있는 값보다 작습니다.')
  return sample[0]!
}

/** One bus per stream, shared implementation for the audio thread and WAV passes.
 * The ceiling is full scale before the gain applied by the output device. */
export class MasterBus {
  private readonly ceiling: number
  private readonly room: StereoRoom
  private readonly leftEq: Equalizer
  private readonly rightEq: Equalizer
  private readonly attack: number
  private readonly release: number
  private readonly recover: number
  private readonly threshold: number
  private active = false
  private drive = 0
  private slope = 0
  private wet = 0
  private gain = 1
  private envelope = 0
  private limit = 1

  constructor(rate: number, ceiling = 1) {
    if (!Number.isInteger(rate) || rate <= 0 || rate >= RATE_LIMIT) throw new Error('출력 표본율을 확인하세요.')
    this.ceiling = outputCeiling(ceiling)
    this.room = new StereoRoom(rate)
    this.leftEq = new Equalizer(rate)
    this.rightEq = new Equalizer(rate)
    this.attack = fraction(rate, ATTACK_SECONDS)
    this.release = fraction(rate, RELEASE_SECONDS)
    this.recover = fraction(rate, LIMIT_RELEASE_SECONDS)
    this.threshold = this.ceiling * amplitude(THRESHOLD_DB)
  }

  // A compressor or limiter can still be recovering but cannot emit sound by itself.
  get ringing(): boolean {
    return this.room.ringing || this.leftEq.ringing || this.rightEq.ringing
  }

  /** Seeking clears memories, leaving the chosen sound in place. */
  reset(): void {
    this.room.reset()
    this.leftEq.reset()
    this.rightEq.reset()
    this.envelope = 0
    this.limit = 1
  }

  configure(value: Mastering | null): void {
    if (value !== null) requireSettings(value)
    if (value === null || !value.enabled || (value.drive === 0 && value.compression === 0 && value.reverb === 0
      && value.bass === 0 && value.mid === 0 && value.treble === 0 && value.gain === 0)) {
      if (this.active) this.reset()
      this.active = false
      return
    }
    if (value.compression === 0) this.envelope = 0
    if (value.reverb === 0 && this.wet > 0) this.room.reset()
    this.drive = value.drive / PERCENT
    this.slope = 1 - 1 / (1 + (MAX_RATIO - 1) * value.compression / PERCENT)
    this.wet = ROOM_RETURN * value.reverb / PERCENT
    this.leftEq.configure(value.bass, value.mid, value.treble)
    this.rightEq.configure(value.bass, value.mid, value.treble)
    this.gain = amplitude(value.gain)
    this.active = true
  }

  private saturate(x: number): number {
    return (1 - this.drive) * x + this.drive * this.ceiling * Math.tanh(DRIVE * x / this.ceiling)
  }

  process(left: Float32Array, right: Float32Array): void {
    if (left.length !== right.length) throw new Error('좌우 채널의 표본 수가 다릅니다.')
    if (!this.active || left.length === 0) return
    if (left.buffer === right.buffer && Math.abs(left.byteOffset - right.byteOffset) < left.byteLength)
      throw new Error('좌우 출력 버퍼가 겹칩니다.')
    for (let i = 0; i < left.length; i++) {
      let l = left[i]!, r = right[i]!
      if (this.drive > 0) {
        l = this.saturate(l)
        r = this.saturate(r)
      }
      if (this.slope > 0) {
        const peak = Math.max(Math.abs(l), Math.abs(r))
        this.envelope += (peak - this.envelope) * (peak > this.envelope ? this.attack : this.release)
        if (this.envelope > this.threshold) {
          const reduction = (this.threshold / this.envelope) ** this.slope
          l *= reduction
          r *= reduction
        }
      }
      if (this.wet > 0) {
        this.room.send(l, r)
        l += this.wet * this.room.left
        r += this.wet * this.room.right
      }
      l = this.leftEq.sample(l) * this.gain
      r = this.rightEq.sample(r) * this.gain
      const peak = Math.max(Math.abs(l), Math.abs(r))
      if (!Number.isFinite(peak)) {
        this.reset()
        throw new Error('마스터 출력에 유효하지 않은 표본이 있습니다.')
      }
      // No look-ahead or added latency. Link the two channels for both dynamics stages.
      this.limit += (1 - this.limit) * this.recover
      if (peak * this.limit > this.ceiling) this.limit = this.ceiling / peak
      left[i] = l * this.limit
      right[i] = r * this.limit
    }
  }
}
