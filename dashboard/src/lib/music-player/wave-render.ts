import { arithmeticOf } from './arithmetic'
import { PlayerCore } from './core'
import { checkedMastering, type Mastering } from './mastering'
import { OUTPUT_GAIN } from './protocol'
import { readSmf } from './smf'
import { instrumentsOf, songOf, TempoMap, type Instrument, type Song, type TickRange } from './song'

// The same file and level conventions as tools/alphatex/fluid-wave.mjs.
const RATE = 44_100
const CHANNELS = 2
const FRAME_BYTES = CHANNELS * Int16Array.BYTES_PER_ELEMENT
const HEADER_BYTES = 44
const RIFF_BYTES = 0xffff_ffff + 8 // the size field excludes the first eight bytes
const BLOCK = 4096
const PCM_GROUP_BYTES = 1024 * 1024
const FULL_SCALE = 32767
const SILENCE = 0.5 / FULL_SCALE
const decibels = (db: number) => 10 ** (db / 20)
const TARGET = decibels(-1)
const TAIL = decibels(-60)
const FADE = RATE / 20
// Wait beyond a full trip through the delay lines of tools/sound/src/reverb.rs.
const QUIET_FRAMES = RATE

interface Source {
  readonly kind: 'score'
  readonly bytes: Uint8Array
  readonly range?: TickRange | null
  readonly maxBytes?: number
  readonly mastering?: Mastering | null
  readonly normalize?: boolean
}

interface Sound {
  readonly kind: 'render'
  readonly program: ArrayBuffer
  readonly ids: readonly string[]
  readonly fonts: ReadonlyMap<string, Uint8Array>
}

export type WaveRequest = Source | Sound
export type WaveReply =
  | { readonly kind: 'instruments'; readonly instruments: readonly Instrument[] }
  | { readonly kind: 'progress'; readonly ratio: number }
  | { readonly kind: 'complete'; readonly blob: Blob }
  | { readonly kind: 'failed'; readonly message: string }

interface Plan {
  readonly mastering: Mastering | null
  readonly normalize: boolean
  readonly song: Song
  readonly instruments: readonly Instrument[]
  readonly from: number
  readonly written: number
  readonly room: number
}

function planFor({ bytes, range, maxBytes = RIFF_BYTES, mastering, normalize = true }: Source): Plan {
  if (typeof normalize !== 'boolean') throw new Error('WAV 음량 설정을 확인하세요.')
  const settings = mastering == null ? null : checkedMastering(mastering)
  if (!Number.isSafeInteger(maxBytes) || maxBytes < HEADER_BYTES) throw new Error('WAV 파일 크기 한도를 확인하세요.')
  const room = Math.floor((Math.min(maxBytes, RIFF_BYTES) - HEADER_BYTES) / FRAME_BYTES)
  const smf = readSmf(bytes)
  if (!(smf.clock.ticks > 0) || !Number.isSafeInteger(smf.end) || smf.end < 1)
    throw new Error('MIDI 파일에 유효한 재생 시간이 없습니다.')
  const { startTick, endTick } = range ?? { startTick: 0, endTick: smf.end }
  if (!Number.isSafeInteger(startTick) || !Number.isSafeInteger(endTick)
    || startTick < 0 || endTick > smf.end || startTick >= endTick)
    throw new Error('곡 안에서 WAV로 저장할 구간을 다시 선택하세요.')
  const map = new TempoMap(smf.clock, smf.tempos, RATE)
  const from = map.frameAt(startTick), until = map.frameAt(endTick), written = until - from
  if (!Number.isSafeInteger(until) || written <= 0) throw new Error('선택한 구간을 오디오 프레임으로 나타낼 수 없습니다.')
  if (written > room) throw new Error('WAV 파일 크기 한도를 넘습니다. 더 짧은 구간을 고르세요.')
  // The proved player accepts timelines up to this frame (tools/music-rules/music_rules.ml).
  if (until > 2 ** 30) throw new Error('선택한 구간의 끝이 재생기가 지원하는 시간을 넘습니다.')
  // Do not start another attack at B. The core releases notes still playing
  // there. Render the lead-in to preserve the exact sound of a note across A.
  const messages = smf.messages.filter(m => m.tick < endTick && map.frameAt(m.tick) < until)
  const song = songOf(1, { ...smf, messages, end: endTick }, map,
    { repeat: null, speed: 100, countIn: false, metronome: false }, 0)
  const instruments = instrumentsOf(song)
  if (!instruments.length) throw new Error('WAV로 만들 연주가 없습니다. 음표와 음소거 설정을 확인하세요.')
  return { song, instruments, from, written, room, mastering: settings, normalize }
}

function header(frames: number) {
  const bytes = new Uint8Array(HEADER_BYTES)
  const fields = new DataView(bytes.buffer)
  const text = new TextEncoder()
  bytes.set(text.encode('RIFF'))
  fields.setUint32(4, HEADER_BYTES - 8 + frames * FRAME_BYTES, true)
  bytes.set(text.encode('WAVEfmt '), 8)
  fields.setUint32(16, 16, true)
  fields.setUint16(20, 1, true) // linear PCM
  fields.setUint16(22, CHANNELS, true)
  fields.setUint32(24, RATE, true)
  fields.setUint32(28, RATE * FRAME_BYTES, true)
  fields.setUint16(32, FRAME_BYTES, true)
  fields.setUint16(34, 16, true)
  bytes.set(text.encode('data'), 36)
  fields.setUint32(40, frames * FRAME_BYTES, true)
  return bytes
}

function ready(plan: Plan, sound: Sound) {
  const core = new PlayerCore(arithmeticOf(sound.program, RATE), RATE)
  if (plan.mastering) core.tell({ kind: 'mastering', settings: plan.mastering })
  for (const [id, bytes] of sound.fonts) core.tell({ kind: 'font', id, bytes })
  for (const [index, instrument] of plan.instruments.entries()) {
    const font = sound.ids[index]
    if (!font || !sound.fonts.has(font)) throw new Error('WAV에 필요한 악기 음원이 없습니다.')
    core.tell({ kind: 'instrument', font, ...instrument })
  }
  core.tell({ kind: 'play', song: plan.song, from: 0 })
  // Preparing a long score may span many audio callbacks. None of that
  // waiting time belongs at the beginning of the exported recording.
  const empty = new Float32Array(0)
  while (core.busy) core.render(empty, empty, true)
  if (!core.playing) throw new Error('WAV 연주를 시작하지 못했습니다.')
  return core
}

type Progress = (ratio: number) => void
type Consume = (offset: number, left: Float32Array, right: Float32Array) => boolean

function pass(plan: Plan, sound: Sound, limit: number, progress: Progress, consume: Consume) {
  const core = ready(plan, sound)
  const left = new Float32Array(BLOCK), right = new Float32Array(BLOCK)
  let frame = 0
  // Release at the exact end of the range even when it falls inside a block.
  for (const end of [plan.from, plan.from + plan.written, plan.from + limit]) {
    while (frame < end) {
      const size = Math.min(BLOCK, end - frame)
      const l = left.subarray(0, size), r = right.subarray(0, size)
      core.render(l, r, true)
      if (frame >= plan.from && !consume(frame - plan.from, l, r)) return
      frame += size
      progress(frame)
    }
  }
}

function measure(plan: Plan, sound: Sound, progress: Progress) {
  let peak = 0, keep = plan.written
  pass(plan, sound, plan.room, frame => progress(Math.min(1, frame / plan.song.line.end) / 2),
    (offset, left, right) => {
      for (let i = 0; i < left.length; i++) {
        const level = Math.max(Math.abs(left[i]!), Math.abs(right[i]!))
        if (!Number.isFinite(level)) throw new Error('합성한 소리에 유효하지 않은 값이 있습니다.')
        peak = Math.max(peak, level)
        if (offset >= plan.written && level > peak * TAIL) keep = offset + i + 1
      }
      return offset + left.length - keep < QUIET_FRAMES
    })
  if (peak < SILENCE) throw new Error('선택 구간에서 소리가 나지 않습니다. 악기와 음량을 확인하세요.')
  // When printing a mix at playback level, do not amplify quiet passages.
  // Apply the same attenuation to both channels only if PCM would clip.
  return { frames: keep, gain: plan.normalize ? TARGET / peak : Math.min(OUTPUT_GAIN, 1 / peak) }
}

// Measure once, then replay from the same immutable inputs. This avoids
// keeping a second, full-length floating-point recording beside the PCM.
function render(plan: Plan, sound: Sound, progress: Progress): Blob {
  const { frames, gain } = measure(plan, sound, progress)
  const fade = Math.min(FADE, Math.max(1, Math.floor(frames / 2)))
  const parts: BlobPart[] = [header(frames)]
  let group: ArrayBuffer[] = [], size = 0
  const flush = () => {
    parts.push(new Blob(group))
    group = []
    size = 0
  }
  pass(plan, sound, frames, frame => progress((1 + frame / (plan.from + frames)) / 2),
    (offset, left, right) => {
      const bytes = new ArrayBuffer(left.length * FRAME_BYTES)
      const pcm = new DataView(bytes)
      for (let i = 0; i < left.length; i++) {
        const scale = FULL_SCALE * gain * (frames === 1 ? 1 : Math.min(1, (frames - offset - i - 1) / fade))
        const l = Math.round(left[i]! * scale), r = Math.round(right[i]! * scale)
        if (!Number.isFinite(l + r) || Math.max(Math.abs(l), Math.abs(r)) > FULL_SCALE)
          throw new Error('소리가 PCM 범위를 벗어나 WAV 저장을 중단했습니다.')
        pcm.setInt16(i * FRAME_BYTES, l, true)
        pcm.setInt16(i * FRAME_BYTES + Int16Array.BYTES_PER_ELEMENT, r, true)
      }
      group.push(bytes)
      size += bytes.byteLength
      if (size >= PCM_GROUP_BYTES) flush()
      return true
    })
  if (size) flush()
  const file = new Blob(parts, { type: 'audio/wav' })
  if (file.size !== HEADER_BYTES + frames * FRAME_BYTES) throw new Error('브라우저가 WAV 전체를 저장하지 못했습니다.')
  return file
}

/** One dedicated worker owns the two passes and never sees a project name or URL. */
export function waveRenderer(send: (reply: WaveReply) => void) {
  let plan: Plan | undefined
  return (request: WaveRequest) => {
    try {
      if (request.kind === 'score') {
        plan = planFor(request)
        send({ kind: 'instruments', instruments: plan.instruments })
        return
      }
      if (!plan) throw new Error('WAV로 만들 악보가 없습니다.')
      let percent = 0
      const blob = render(plan, request, ratio => {
        const next = Math.floor(ratio * 100)
        if (next > percent && next < 100) {
          percent = next
          send({ kind: 'progress', ratio: percent / 100 })
        }
      })
      send({ kind: 'complete', blob })
    } catch (error) {
      send({ kind: 'failed', message: error instanceof Error ? error.message : String(error) })
    }
  }
}
