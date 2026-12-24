import { err, ok, type Result } from '../../lib/result'
import { isJsonRecord } from '../../lib/wire-decode'

/** One row of a worker's recent-action feed: who did what, and when (unix seconds). */
export type MachineAction = { readonly at: number; readonly who: string; readonly action: string }

/**
 * A frame's `activity` field. DOS publishes its feed with every frame; MSX
 * publishes none, which is not the same as a feed this page cannot read.
 */
export type ActionFeed =
  | { readonly kind: 'none' }
  | { readonly kind: 'entries'; readonly entries: readonly MachineAction[] }
  | { readonly kind: 'unreadable' }

export function decodeActionFeed(value: unknown): ActionFeed {
  if (value === undefined) return { kind: 'none' }
  if (!Array.isArray(value)) return { kind: 'unreadable' }
  const entries: MachineAction[] = []
  for (const entry of value) {
    if (!isJsonRecord(entry)) return { kind: 'unreadable' }
    const { at, who, action } = entry
    // A time a Date cannot hold would throw when the row is drawn.
    if (typeof at !== 'number' || Number.isNaN(new Date(at * 1000).getTime())
      || typeof who !== 'string' || typeof action !== 'string') {
      return { kind: 'unreadable' }
    }
    entries.push({ at, who, action })
  }
  return { kind: 'entries', entries }
}

/** The newest rows the viewer lists; the feed is newest first. */
export const SHOWN_ACTIONS = 5

/** Whose turn the server says it is. `departed`: the holder has gone, and the next to move takes over. */
const TURNS = ['nobody', 'you', 'departed', 'another'] as const
export type Turn = (typeof TURNS)[number]

/**
 * `GET /api/v1/play/seat` as the dashboard reads it: who this session is,
 * who holds the DOS controller, and whose turn that makes it.
 */
export type Seat =
  | { readonly kind: 'unread' }
  | { readonly kind: 'unreadable' }
  | {
      readonly kind: 'read'
      readonly me: string
      readonly controller: string | null
      /** Null while no DOS machine runs. */
      readonly turn: Turn | null
      /** False once this name left the game room; its presses are refused until it joins again. */
      readonly connected: boolean
    }

export function decodeSeat(value: unknown): Seat {
  if (!isJsonRecord(value)) return { kind: 'unreadable' }
  const { name, controller, connected } = value
  const turn = value.turn === null ? null : TURNS.find(known => known === value.turn)
  if (typeof name !== 'string' || turn === undefined || typeof connected !== 'boolean'
    || (controller !== null && typeof controller !== 'string')) {
    return { kind: 'unreadable' }
  }
  return { kind: 'read', me: name, controller, turn, connected }
}

/** The holder line under the screen, or nothing when there is nothing to say yet. */
export function seatLine(seat: Seat): string | null {
  switch (seat.kind) {
    case 'unread':
      return null
    case 'unreadable':
      return '조종권을 확인하지 못했습니다.'
    case 'read':
      if (seat.turn === null) return null
      if (!seat.connected) return '이 계정은 게임룸에서 조종 연결을 끊어 누를 수 없습니다.'
      switch (seat.turn) {
        case 'nobody':
          return '조종권이 비어 있습니다. 먼저 누르는 사람이 가져갑니다.'
        case 'you':
          return '내 차례입니다 (' + seat.me + ')'
        case 'departed':
          return seat.controller + ' 님이 떠났습니다. 먼저 누르는 사람이 이어받습니다.'
        case 'another':
          return seat.controller + ' 님 차례입니다'
      }
  }
}

// Room a scrollbar takes when a taller frame makes the panel scroll.
const SCROLLBAR_ROOM_PX = 20

/**
 * How wide to draw a frame in [available] CSS pixels. Pixels stay square
 * only at a whole multiple of the machine's own width, so a wider panel gets
 * the largest one that fits. A narrower panel shrinks the frame smoothly:
 * shrinking it pixel for pixel would drop whole rows of the picture.
 * Growing past [shown], the width drawn now, needs room for a scrollbar too:
 * otherwise the taller frame brings a scrollbar, the narrower panel takes the
 * frame back down, the scrollbar leaves, and the two take turns.
 */
export function screenFit(available: number, frameWidth: number, shown = 0): { readonly width: number; readonly crisp: boolean } {
  if (available < frameWidth) return { width: available, crisp: false }
  const whole = Math.floor(available / frameWidth)
  const grows = frameWidth * whole > shown
  const multiple = grows && whole > 1 && available - frameWidth * whole < SCROLLBAR_ROOM_PX ? whole - 1 : whole
  return { width: frameWidth * multiple, crisp: true }
}

/**
 * An observer frame after which DOS's controller may have changed hands. A
 * pass or a departure moves no pixel, so no screen frame follows it; the
 * worker's activity row changes `machine_live` and the server says so.
 */
export function isSeatChange(data: unknown): boolean {
  if (!isJsonRecord(data) || data.type !== 'workspace_dataset_changed') return false
  return (data.dataset === 'machine_live' && data.machine === 'dos')
    || data.dataset === 'play_seats' || data.dataset === 'clients'
}

/**
 * Where a clip sits in its machine's recording (RFC "The DOS and MSX viewers
 * play the sound each move made", 5.2): the next clip starts at
 * `firstSample + samples`, and a later start means samples were dropped.
 */
export type SoundRange = {
  readonly origin: number
  readonly firstSample: number
  readonly samples: number
  readonly rate: number
}

/**
 * A frame's `sound`: what the moves since the last observation sounded like.
 * Only the three shapes a worker writes are read. Any other shape, and a
 * frame with no `sound` at all, is `unreadable`, which the viewer shows.
 */
export type MachineSound =
  | { readonly kind: 'off' }
  | { readonly kind: 'silent'; readonly range: SoundRange }
  | { readonly kind: 'clip'; readonly range: SoundRange; readonly sha256: string }
  | { readonly kind: 'unreadable' }

const UNREADABLE_SOUND: MachineSound = { kind: 'unreadable' }
const RANGE_KEYS = ['first_sample', 'kind', 'origin', 'rate', 'samples'] as const
const CLIP_KEYS = ['first_sample', 'kind', 'origin', 'rate', 'samples', 'wav'] as const
const WAV_KEYS = ['sha256', 'uri'] as const
const SHA256_HEX = /^[0-9a-f]{64}$/

function hasExactly(record: Record<string, unknown>, keys: readonly string[]): boolean {
  const names = Object.keys(record).sort()
  return names.length === keys.length && names.every((name, index) => name === keys[index])
}

const isCount = (value: unknown): value is number =>
  typeof value === 'number' && Number.isSafeInteger(value) && value >= 0

function decodeRange(record: Record<string, unknown>): SoundRange | null {
  const { origin, first_sample: firstSample, samples, rate } = record
  if (!isCount(origin) || !isCount(firstSample) || !isCount(samples) || !isCount(rate) || rate === 0) return null
  return { origin, firstSample, samples, rate }
}

export function decodeMachineSound(value: unknown): MachineSound {
  if (!isJsonRecord(value)) return UNREADABLE_SOUND
  switch (value.kind) {
    case 'off':
      return hasExactly(value, ['kind']) ? { kind: 'off' } : UNREADABLE_SOUND
    case 'silent': {
      const range = hasExactly(value, RANGE_KEYS) ? decodeRange(value) : null
      return range === null ? UNREADABLE_SOUND : { kind: 'silent', range }
    }
    case 'clip': {
      const range = hasExactly(value, CLIP_KEYS) ? decodeRange(value) : null
      const { wav } = value
      if (range === null || range.samples === 0 || !isJsonRecord(wav) || !hasExactly(wav, WAV_KEYS)) {
        return UNREADABLE_SOUND
      }
      const { uri, sha256 } = wav
      if (typeof sha256 !== 'string' || !SHA256_HEX.test(sha256) || uri !== 'lane-wav:' + sha256) {
        return UNREADABLE_SOUND
      }
      return { kind: 'clip', range, sha256 }
    }
    default:
      return UNREADABLE_SOUND
  }
}

// The one WAV layout the machines write (Dos_audio.wav_header) and the host
// keeps (Machine_observation_packet.Wav.read): RIFF, WAVE, a 16-byte PCM fmt
// chunk, then the data chunk to the end of the file.
const WAV_HEADER_BYTES = 44
const WAV_FMT_CHUNK_BYTES = 16
const WAV_FORMAT_PCM = 1
const WAV_MONO = 1
const WAV_BITS_PER_SAMPLE = 16
const WAV_BYTES_PER_SAMPLE = WAV_BITS_PER_SAMPLE / 8
// A signed 16-bit sample over this lands in [-1, 1), Web Audio's range.
const INT16_FULL_SCALE = 32768

/** A mono 16-bit PCM clip: its own rate, its sample count, and the samples. */
export type WavClip = { readonly rate: number; readonly samples: number; readonly pcm: DataView }

/**
 * Reads the 44-byte header itself rather than letting the browser decode the
 * file: `decodeAudioData` resamples to the context's rate, and the clip has
 * to keep its own rate and sample count. Anything but mono 16-bit PCM whose
 * sizes match the file is refused.
 */
export function readWav(bytes: ArrayBuffer): Result<WavClip, string> {
  if (bytes.byteLength < WAV_HEADER_BYTES) return err('a WAV file starts with a 44-byte header')
  const view = new DataView(bytes)
  const tag = (at: number) => String.fromCharCode(
    view.getUint8(at), view.getUint8(at + 1), view.getUint8(at + 2), view.getUint8(at + 3))
  const u16 = (at: number) => view.getUint16(at, true)
  const u32 = (at: number) => view.getUint32(at, true)
  if (tag(0) !== 'RIFF' || tag(8) !== 'WAVE' || tag(12) !== 'fmt ' || tag(36) !== 'data') {
    return err('not RIFF WAVE with one fmt chunk and then its data chunk')
  }
  const data = bytes.byteLength - WAV_HEADER_BYTES
  if (u32(4) !== bytes.byteLength - 8 || u32(40) !== data) return err('the header sizes do not match the file')
  if (u32(16) !== WAV_FMT_CHUNK_BYTES || u16(20) !== WAV_FORMAT_PCM || u16(22) !== WAV_MONO
    || u16(34) !== WAV_BITS_PER_SAMPLE || u16(32) !== WAV_MONO * WAV_BYTES_PER_SAMPLE) {
    return err('not mono 16-bit PCM')
  }
  const rate = u32(24)
  if (rate === 0 || u32(28) !== rate * WAV_MONO * WAV_BYTES_PER_SAMPLE) return err('the rate and byte rate disagree')
  if (data % WAV_BYTES_PER_SAMPLE !== 0) return err('the data is not whole 16-bit samples')
  return ok({ rate, samples: data / WAV_BYTES_PER_SAMPLE, pcm: new DataView(bytes, WAV_HEADER_BYTES, data) })
}

/** The clip's samples as Web Audio wants them, little-endian whatever the host. */
export function wavChannel(clip: WavClip): Float32Array {
  const channel = new Float32Array(clip.samples)
  for (let index = 0; index < clip.samples; index += 1) {
    channel[index] = clip.pcm.getInt16(index * WAV_BYTES_PER_SAMPLE, true) / INT16_FULL_SCALE
  }
  return channel
}
