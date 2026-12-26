import type { Smf } from './smf'
import { FULL_SPEED, TempoMap } from './song'

/** Only a page and its audio worklet hold these samples. */
export interface Recording {
  readonly sampleRate: number
  readonly channels: readonly Float32Array[]
}

export interface Backing {
  readonly id: number
  readonly clip: Recording
  readonly points: readonly { readonly tick: number; readonly seconds: number }[]
}

export interface BackingAudio {
  readonly id: number
  readonly clip: Recording
  readonly gain: number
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
}

export function checkBacking({ clip, points }: Backing): void {
  const { channels, sampleRate } = clip
  const length = channels[0]?.length
  if (!length || channels.length > 2 || channels.some(ch => ch.length !== length)
    || !Number.isFinite(sampleRate) || sampleRate <= 0) {
    throw new Error('모노 또는 스테레오 반주 파일을 고르세요.')
  }
  const first = points[0]
  if (!first || first.tick !== 0 || first.seconds >= length / sampleRate) {
    throw new Error('반주 시작 시각을 확인하세요.')
  }
  for (const [index, { tick, seconds }] of points.entries()) {
    const previous = points[index - 1]
    if (!Number.isSafeInteger(tick) || !Number.isFinite(seconds * sampleRate) || seconds > length / sampleRate
      || (previous && (seconds < 0 || previous.tick >= tick || previous.seconds >= seconds))) {
      throw new Error('반주 동기화점은 마디와 파일 시각이 함께 증가해야 합니다.')
    }
  }
}

/** Follow elapsed score time between anchors. After the last anchor the file
 * resumes its natural rate at the score's original tempo. A fixed BPM can
 * remove tempo changes from the performance, so keep them as mapping breaks. */
export function backingPath(track: Backing, smf: Smf, playback: TempoMap, rate: number): BackingPath {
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
  return { id: track.id, spans }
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

export function backingTime(path: BackingPath, clip: Recording, frame: number): number {
  const span = path.spans[spanAt(path.spans, frame)]!
  return (span.position + (frame - span.frame) * span.step) / clip.sampleRate
}

/** The caller splits at count-in and loop boundaries. This block advances
 * along a single pass, including any number of sync points and tempo changes. */
export function mixBacking(audio: BackingAudio, path: BackingPath, left: Float32Array, right: Float32Array,
  start: number, length: number, from: number, speed: number): void {
  const { spans } = path
  const l = audio.clip.channels[0]!, r = audio.clip.channels[1] ?? l
  let index = spanAt(spans, from)
  for (let i = 0; i < length; i++) {
    const frame = from + i * speed / FULL_SPEED
    while (index + 1 < spans.length && spans[index + 1]!.frame <= frame) index++
    const span = spans[index]!
    const position = span.position + (frame - span.frame) * span.step
    if (position < 0 || position >= l.length) continue
    const a = Math.floor(position), b = Math.min(a + 1, l.length - 1), fraction = position - a
    left[start + i] = left[start + i]! + audio.gain * (l[a]! + (l[b]! - l[a]!) * fraction)
    right[start + i] = right[start + i]! + audio.gain * (r[a]! + (r[b]! - r[a]!) * fraction)
  }
}
