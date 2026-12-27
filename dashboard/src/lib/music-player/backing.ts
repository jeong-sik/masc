import { CENTS_PER_OCTAVE, Elastic, interpolate, pitchPlan, type PitchPlan } from './backing-elastic'
import { OUTPUT_GAIN } from './protocol'
import type { Smf } from './smf'
import { FULL_SPEED, TempoMap } from './song'

/** Local to the editor, its audio worklet and an explicitly requested mix. */
export interface Recording {
  readonly sampleRate: number
  readonly channels: readonly Float32Array[]
}

export interface BackingSettings {
  readonly mode: 'tape' | 'elastic'
  readonly cents: number
  readonly pan: number
  readonly inSeconds: number
  readonly outSeconds: number
}

export interface Backing {
  readonly id: number
  readonly clip: Recording
  readonly points: readonly { readonly tick: number; readonly seconds: number }[]
  readonly settings?: BackingSettings
  readonly solo?: boolean
}

export interface BackingAudio {
  readonly id: number
  readonly clip: Recording
  readonly gain: number
}

/** The output gain compensates for the synthesizer's headroom. A recording
 * is already at its own level, both in the worklet and in an exported mix. */
export function recordingGain(volume: number): number {
  if (!Number.isFinite(volume) || volume < 0 || volume > 1) throw new Error('반주 음량을 확인하세요.')
  return volume / OUTPUT_GAIN
}

/** Solo keeps the score clock, count-in and click, without loading note instruments. */
export function backingParts(smf: Smf, track: Omit<Backing, 'id'> | null): Smf {
  return track?.solo ? { ...smf, messages: [] } : smf
}

interface Span {
  readonly frame: number
  readonly position: number
  /** Recording samples per frame on the playback map. */
  readonly step: number
}

/** A replacement file never plays against the previous file's anchors. */
export interface BackingPath {
  readonly id: number
  readonly spans: readonly Span[]
  readonly mix?: Mix
}

interface Mix {
  readonly begin: number
  readonly end: number
  readonly left: number
  readonly right: number
  readonly pitch: PitchPlan | null
}

// A file-frame boundary can lose a few bits on a round trip through seconds.
function boundary(position: number): number {
  const nearest = Math.round(position)
  const tolerance = 4 * Number.EPSILON * Math.max(1, Math.abs(position))
  return Math.abs(position - nearest) <= tolerance ? nearest : position
}

// A browser can supply channel data from a different realm.
function sampleChannel(value: unknown): value is Float32Array {
  return ArrayBuffer.isView(value) && Object.prototype.toString.call(value) === '[object Float32Array]'
}

export function checkBacking({ clip, points, settings, solo }: Backing): void {
  if (!clip || !Array.isArray(clip.channels) || !Array.isArray(points))
    throw new Error('반주 파일과 동기화점을 확인하세요.')
  const { channels, sampleRate } = clip
  const length = channels[0]?.length
  if (!length || channels.length > 2 || [...channels].some(ch => !sampleChannel(ch) || ch.length !== length)
    || !Number.isFinite(sampleRate) || sampleRate <= 0) {
    throw new Error('모노 또는 스테레오 반주 파일을 고르세요.')
  }
  const first = points[0]
  if (!first || first.tick !== 0 || first.seconds >= length / sampleRate) {
    throw new Error('반주 시작 시각을 확인하세요.')
  }
  for (const [index, point] of points.entries()) {
    if (!point) throw new Error('반주 동기화점을 확인하세요.')
    const { tick, seconds } = point
    const previous = points[index - 1]
    if (!Number.isSafeInteger(tick) || !Number.isFinite(seconds)
      || !Number.isFinite(seconds * sampleRate) || seconds > length / sampleRate
      || (previous && (seconds < 0 || previous.tick >= tick || previous.seconds >= seconds))) {
      throw new Error('반주 동기화점은 마디와 파일 시각이 함께 증가해야 합니다.')
    }
  }
  if (solo !== undefined && typeof solo !== 'boolean') throw new Error('반주만 듣기 설정을 확인하세요.')
  if (settings === undefined) return
  if (!settings || (settings.mode !== 'tape' && settings.mode !== 'elastic')) {
    throw new Error('반주 재생 방식을 확인하세요.')
  }
  const { cents, pan, inSeconds, outSeconds } = settings
  if (!Number.isFinite(cents) || Math.abs(cents) > CENTS_PER_OCTAVE || (settings.mode === 'tape' && cents !== 0)) {
    throw new Error('반주 조율은 음높이 유지 모드에서 −1200~1200센트로 정하세요.')
  }
  if (!Number.isFinite(pan) || Math.abs(pan) > 1) throw new Error('반주 좌우 값은 −1~1로 정하세요.')
  if (!Number.isFinite(inSeconds) || !Number.isFinite(outSeconds) || inSeconds < 0
    || outSeconds > length / sampleRate || inSeconds >= outSeconds
    || Math.ceil(boundary(inSeconds * sampleRate)) >= Math.ceil(boundary(outSeconds * sampleRate))) {
    throw new Error('반주 파일 안에서 소리를 낼 구간을 고르세요.')
  }
}

/** Follow elapsed score time between anchors. After the last anchor the file
 * resumes its natural rate at the score's original tempo. A fixed BPM can
 * remove tempo changes from the performance, so keep them as mapping breaks. */
export function backingPath(track: Backing, smf: Smf, playback: TempoMap, rate: number): BackingPath {
  checkBacking(track)
  if (track.points.at(-1)!.tick > smf.end) throw new Error('악보의 끝을 넘는 반주 동기화점이 있습니다.')
  if (!Number.isFinite(rate) || rate <= 0) throw new Error('출력 장치의 표본 주파수를 확인하세요.')
  const score = new TempoMap(smf.clock, smf.tempos, rate)
  const sampleRate = track.clip.sampleRate
  const anchors = track.points.map(({ tick, seconds }) =>
    ({ tick, frame: score.frameAt(tick), position: seconds * sampleRate }))
  const ticks = new Set([...anchors.map(point => point.tick), ...smf.tempos.map(change => change.tick)])
  let index = 0
  const positions: Array<{ tick: number; frame: number; position: number; anchor: boolean }> = []
  for (const tick of [...ticks].sort((a, b) => a - b)) {
    while (index + 1 < anchors.length && anchors[index + 1]!.tick <= tick) index++
    const point = anchors[index]!, next = anchors[index + 1]
    if (next && next.frame === point.frame) throw new Error('두 동기화점의 간격이 한 프레임보다 짧습니다.')
    const slope = next ? (next.position - point.position) / (next.frame - point.frame) : sampleRate / rate
    const frame = playback.frameAt(tick)
    const previous = positions.at(-1)
    const anchor = point.tick === tick
    // Several MIDI tempo events can quantize to the same playback frame.
    // Keep an explicit anchor there, otherwise the final tempo applies.
    if (previous?.frame === frame) {
      if (previous.anchor && anchor) throw new Error('반주 시각을 구분하려면 재생 빠르기를 낮추세요.')
      if (previous.anchor) continue
      positions.pop()
    }
    positions.push({ tick, frame, anchor, position: point.position + (score.frameAt(tick) - point.frame) * slope })
  }
  const spans = positions.map(({ frame, position, tick }, i) => {
    const next = positions[i + 1]
    const step = next ? (next.position - position) / (next.frame - frame)
      : score.lengthOfTick(tick) * sampleRate / (rate * playback.lengthOfTick(tick))
    return { frame, position, step }
  })
  if (!track.settings) return { id: track.id, spans }
  const { mode, cents, pan, inSeconds, outSeconds } = track.settings
  return { id: track.id, spans, mix: {
    begin: boundary(inSeconds * sampleRate),
    end: boundary(outSeconds * sampleRate),
    left: 1 - Math.max(0, pan),
    right: 1 + Math.min(0, pan),
    pitch: mode === 'elastic' ? pitchPlan(sampleRate, rate, cents, spans) : null,
  } }
}

function spanAt(spans: readonly Span[], frame: number): number {
  let low = 0, high = spans.length
  while (high - low > 1) {
    const middle = (low + high) >> 1
    if (spans[middle]!.frame <= frame) low = middle
    else high = middle
  }
  return low
}

function positionAt(path: BackingPath, frame: number): number {
  const span = path.spans[spanAt(path.spans, frame)]!
  return span.position + (frame - span.frame) * span.step
}

export function backingTime(path: BackingPath, clip: Recording, frame: number): number {
  return positionAt(path, frame) / clip.sampleRate
}

/** An excerpt outside the recording or its trim can still contain only a
 * note release. Such a tail must not be raised to the normalization target. */
export function includesBacking(path: BackingPath, clip: Recording, from: number, until: number): boolean {
  const { mix } = path
  return boundary(positionAt(path, from)) < (mix?.end ?? clip.channels[0]!.length)
    && boundary(positionAt(path, until - 1)) >= (mix?.begin ?? 0)
}

// Playback state belongs to a single path. No PCM samples or
// previous play positions travel with a change of settings.
class Pass {
  expected = -1
  speed = 0
  until = 0
  first = 0
  last = 0
  readonly elastic: Elastic | null

  constructor(pitch: PitchPlan | null) {
    this.elastic = pitch ? new Elastic(pitch) : null
  }
}
const passes = new WeakMap<BackingPath, Pass>()

function beginBlock(path: BackingPath, mix: Mix, from: number, speed: number, length: number, until: number): Pass {
  let pass = passes.get(path)
  if (!pass) {
    pass = new Pass(mix.pitch)
    passes.set(path, pass)
  }
  // The timeline reports hundredths of a frame. Keep the start of the
  // current pass across blocks and discard both grains on a jump or wrap.
  const clock = Math.round(from * FULL_SPEED)
  if (pass.expected !== clock || speed !== pass.speed || until !== pass.until) {
    const begin = boundary(positionAt(path, from))
    const end = Number.isFinite(until) ? boundary(positionAt(path, until)) : mix.end
    pass.first = Math.ceil(Math.max(mix.begin, begin))
    pass.last = Math.ceil(Math.min(mix.end, end)) - 1
    pass.speed = speed
    pass.until = until
    pass.elastic?.reset(pass.first, pass.last, speed === FULL_SPEED)
  }
  pass.expected = clock + speed * length
  return pass
}

/** The caller splits at count-in and loop boundaries. This block advances
 * along a single pass, including any number of sync points and tempo changes. */
export function mixBacking(audio: BackingAudio, path: BackingPath, left: Float32Array, right: Float32Array,
  start: number, length: number, from: number, speed: number, until = Infinity): void {
  if (length <= 0 || audio.id !== path.id || from >= until) return
  const { spans, mix } = path
  const l = audio.clip.channels[0]!, r = audio.clip.channels[1] ?? l
  const pass = mix ? beginBlock(path, mix, from, speed, length, until) : null
  const first = pass?.first ?? 0, last = pass?.last ?? l.length - 1
  if (first > last) return
  const begin = mix?.begin ?? 0, end = mix?.end ?? l.length
  const gainL = audio.gain * (mix?.left ?? 1), gainR = audio.gain * (mix?.right ?? 1)
  const stretch = pass?.elastic?.active ? pass.elastic : null
  const clock = Math.round(from * FULL_SPEED)
  let index = spanAt(spans, from)
  for (let i = 0; i < length; i++) {
    const frame = mix ? (clock + i * speed) / FULL_SPEED : from + i * speed / FULL_SPEED
    if (frame >= until) break
    while (index + 1 < spans.length && spans[index + 1]!.frame <= frame) index++
    const span = spans[index]!
    const mapped = span.position + (frame - span.frame) * span.step
    const position = mix ? boundary(mapped) : mapped
    if (position < begin || position >= end) continue
    if (stretch) {
      const ahead = stretch.lookahead
      const anchor = ahead ? positionAt(path, Math.min(until, frame + ahead * speed / FULL_SPEED)) : position
      stretch.advance(l, r, anchor)
    }
    const a = stretch ? stretch.read(l) : interpolate(l, position, first, last)
    const b = l === r ? a : stretch ? stretch.read(r) : interpolate(r, position, first, last)
    left[start + i] = left[start + i]! + gainL * a
    right[start + i] = right[start + i]! + gainR * b
  }
}
