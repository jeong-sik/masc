import { arithmeticOf, type Arithmetic } from './arithmetic'
import { backingParts, backingPath, includesBacking, recordingGain, type Backing, type BackingAudio } from './backing'
import { PlayerCore } from './core'
import { checkedMastering, MasterBus, type Mastering } from './mastering'
import { OUTPUT_GAIN } from './protocol'
import { RATE, FRAME_BYTES, HEADER_BYTES, header } from './audio-pcm'
import { readSmf } from './smf'
import { excerptClocks, instrumentsOf, songForRange, TempoMap, type Instrument, type Song, type TickRange } from './song'
import { WavePerformance } from './wave-performance'
import { fadeAt, WaveRms } from './wave-rms'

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
// The proved player accepts each line up to this frame (tools/music-rules/music_rules.ml).
const MAX_FRAME = 2 ** 30

export interface WaveSettings {
  /** Once, in original MIDI ticks. The last tick is excluded. */
  readonly range?: TickRange | null
  /** Includes the header, one optional count-in bar and any release tail. */
  readonly maxBytes?: number
  readonly mastering?: Mastering | null
  readonly normalize?: boolean
  /** Stereo RMS in dBFS, from -60 to 0. Requires normalize: false. */
  readonly rmsDb?: number
  readonly metronome?: boolean
  readonly countIn?: boolean
  /** Keep silence and stop exactly at the end of the range. */
  readonly stems?: boolean
  /** Explicitly include a local recording in this mix. Volume is in (0, 1]. */
  readonly backing?: { readonly source: Omit<Backing, 'id'>; readonly volume: number }
}

interface Source extends WaveSettings {
  readonly kind: 'score'
  readonly bytes: Uint8Array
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
  readonly checkNotes: boolean
  readonly rmsDb?: number
  readonly stems: boolean
  readonly song: Song
  readonly audio?: BackingAudio
  readonly instruments: readonly Instrument[]
  readonly from: number
  readonly written: number
  readonly room: number
}

function planFor({ bytes, range, maxBytes = RIFF_BYTES, mastering, normalize = true, rmsDb,
  metronome = false, countIn = false, stems = false, backing }: Source): Plan {
  if (typeof normalize !== 'boolean') throw new Error('WAV 음량 설정을 확인하세요.')
  if (rmsDb !== undefined && (normalize || !Number.isFinite(rmsDb) || rmsDb < -60 || rmsDb > 0))
    throw new Error('피크 맞추기를 끄고 RMS를 −60~0 dBFS로 정하세요.')
  if (typeof metronome !== 'boolean' || typeof countIn !== 'boolean' || typeof stems !== 'boolean')
    throw new Error('메트로놈, 준비 박과 트랙별 출력 설정을 확인하세요.')
  if (backing !== undefined) {
    if (stems) throw new Error('반주는 전체 믹스에만 넣을 수 있습니다.')
    if (!backing?.source || backing.volume === 0) throw new Error('반주 파일을 선택하고 음량을 올리세요.')
  }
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
  const from = map.frameAt(startTick), until = map.frameAt(endTick)
  if (!Number.isSafeInteger(until) || until <= from) throw new Error('선택한 구간을 오디오 프레임으로 나타낼 수 없습니다.')
  if (until - from > room) throw new Error('WAV 파일 크기 한도를 넘습니다. 더 짧은 구간을 고르세요.')
  if (until > MAX_FRAME) throw new Error('선택한 구간의 끝이 재생기가 지원하는 시간을 넘습니다.')
  const parts = backingParts(smf, backing?.source ?? null)
  const score = songForRange(parts, map, { startTick, endTick }, { metronome, countIn })
  const audio = backing && { id: score.id, clip: backing.source.clip, gain: recordingGain(backing.volume) }
  // Anchors after B can determine the slope inside A–B, so use the full score.
  const path = backing && backingPath({ ...backing.source, id: score.id }, smf, map, RATE)
  const song = path ? { ...score, backing: path } : score
  if (song.countIn.end > MAX_FRAME) throw new Error('준비 박이 재생기가 지원하는 시간을 넘습니다.')
  const written = song.countIn.end + until - from
  if (written > room) throw new Error('준비 박을 포함한 WAV 파일이 크기 한도를 넘습니다.')
  const instruments = instrumentsOf(song)
  if (!stems && !audio && !instruments.length) throw new Error('WAV로 만들 연주가 없습니다. 음표와 음소거 설정을 확인하세요.')
  const checkNotes = from > 0 && (normalize || rmsDb !== undefined) && !song.countIn.time.length
    && !(audio && path && includesBacking(path, audio.clip, from, until))
  return { song, audio, instruments, from, written, room: stems ? written : room, mastering: settings, stems,
    normalize, rmsDb, checkNotes }
}

function ready(plan: Plan, sound: Sound, song: Song, arithmetic: Arithmetic = arithmeticOf(sound.program, RATE)) {
  const core = new PlayerCore(arithmetic, RATE)
  const instruments = song === plan.song ? plan.instruments : instrumentsOf(song)
  const loaded = new Set<string>()
  for (const [slot, instrument] of instruments.entries()) {
    const index = song === plan.song ? slot
      : plan.instruments.findIndex(i => i.program === instrument.program && i.bank === instrument.bank)
    const font = sound.ids[index]
    const bytes = font && sound.fonts.get(font)
    if (!font || !bytes) throw new Error('WAV에 필요한 악기 음원이 없습니다.')
    if (!loaded.has(font)) {
      core.tell({ kind: 'font', id: font, bytes })
      loaded.add(font)
    }
    core.tell({ kind: 'instrument', font, ...instrument })
  }
  core.tell({ kind: 'play', song, from: 0 })
  // Preparing a long score may span many audio callbacks. None of that
  // waiting time belongs at the beginning of the exported recording.
  const empty = new Float32Array(0)
  while (core.busy) core.render(empty, empty, true)
  if (!core.playing) throw new Error('WAV 연주를 시작하지 못했습니다.')
  return core
}

type Progress = (ratio: number) => void
type Consume = (offset: number, left: Float32Array, right: Float32Array) => boolean

function pass(plan: Plan, sound: Sound, limit: number, progress: Progress, consume: Consume, notes?: WavePerformance) {
  const count = plan.song.countIn.end
  const clocks = count && plan.from ? excerptClocks(plan.song) : null
  const core = ready(plan, sound, clocks?.music ?? plan.song, notes)
  const lead = clocks && ready(plan, sound, clocks.clicks)
  const master = plan.mastering?.enabled ? new MasterBus(RATE, 1 / OUTPUT_GAIN) : null
  master?.configure(plan.mastering)
  const left = new Float32Array(BLOCK), right = new Float32Array(BLOCK)
  const tailL = new Float32Array(BLOCK), tailR = new Float32Array(BLOCK)
  let frame = 0
  // Advance the song alone from zero to A. The click clock stays at
  // the last count-in frame so its release meets the first printed note.
  for (const end of [count, count + plan.from, plan.from + plan.written, plan.from + limit]) {
    while (frame < end) {
      const size = Math.min(BLOCK, end - frame)
      const l = left.subarray(0, size), r = right.subarray(0, size)
      const prefix = frame < count
      const warm = !prefix && frame < count + plan.from
      const player = prefix && lead ? lead : core
      // Start the recording at A on the score clock. No grains, reverb or
      // compressor history from the skipped audio enter the mix. The player
      // stops the recording at B while the instruments and bus can ring out.
      if (frame === count + plan.from) {
        notes?.start()
        if (plan.audio) core.tell({ kind: 'backing', audio: plan.audio })
      }
      player.render(l, r, true)
      if (lead && !prefix && !warm) {
        lead.render(tailL.subarray(0, size), tailR.subarray(0, size), true)
        for (let i = 0; i < size; i++) {
          l[i] = l[i]! + tailL[i]!
          r[i] = r[i]! + tailR[i]!
        }
      }
      // With two clocks the bus follows the recording, without the skipped
      // pre-roll. With one clock keep the original pre-roll for the room.
      if (!warm || !lead) master?.process(l, r)
      if (!warm && !consume(prefix ? frame : frame - plan.from, l, r)) return
      frame += size
      progress(frame)
    }
  }
}

function measure(plan: Plan, sound: Sound, progress: Progress) {
  const notes = plan.checkNotes ? new WavePerformance(arithmeticOf(sound.program, RATE)) : undefined
  let peak = 0, keep = plan.written
  // Quiet detection ends on a block boundary, up to BLOCK frames late.
  const rms = plan.rmsDb === undefined ? null
    : new WaveRms(decibels(plan.rmsDb), Math.min(plan.room, FADE + QUIET_FRAMES + BLOCK))
  pass(plan, sound, plan.room, frame => progress(Math.min(1, frame / (plan.from + plan.written)) / 2),
    (offset, left, right) => {
      for (let i = 0; i < left.length; i++) {
        const level = Math.max(Math.abs(left[i]!), Math.abs(right[i]!))
        if (!Number.isFinite(level)) throw new Error('합성한 소리에 유효하지 않은 값이 있습니다.')
        rms?.push(left[i]!, right[i]!)
        peak = Math.max(peak, level)
        if (offset >= plan.written && level > peak * TAIL) keep = offset + i + 1
      }
      return offset + left.length - keep < QUIET_FRAMES
    }, notes)
  if (peak < SILENCE) {
    if (!plan.stems) throw new Error('선택 구간에서 소리가 나지 않습니다. 악기와 음량을 확인하세요.')
    return { frames: keep, fade: 0, gain: 0 }
  }
  const fade = plan.stems ? 0 : Math.min(FADE, Math.max(1, Math.floor(keep / 2)))
  const performed = !notes || notes.performed
  if (rms && performed) return { frames: keep, fade, gain: rms.finish(keep, fade) }
  // When printing a mix at playback level, do not amplify quiet passages.
  // Apply the same attenuation to both channels only if PCM would clip.
  return { frames: keep, fade, gain: plan.normalize && performed ? TARGET / peak : Math.min(OUTPUT_GAIN, 1 / peak) }
}

// Measure once, then replay from the same immutable inputs. This avoids
// keeping a second, full-length floating-point recording beside the PCM.
function render(plan: Plan, sound: Sound, progress: Progress): Blob {
  const { frames, gain, fade } = measure(plan, sound, progress)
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
        const scale = FULL_SCALE * gain * fadeAt(offset + i, frames, fade)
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
