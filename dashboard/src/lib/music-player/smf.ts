// What a Standard MIDI File says.

/** How long a tick is: a part of a quarter note, or a part of a second. */
export type Clock =
  | { readonly kind: 'quarter'; readonly ticks: number }
  | { readonly kind: 'second'; readonly ticks: number }

export interface Tempo {
  readonly tick: number
  /** Microseconds in a quarter note. */
  readonly quarter: number
}

export interface Meter {
  readonly tick: number
  readonly numerator: number
  readonly denominator: number
}

/** A channel message. `status` holds its kind and its channel. */
export interface Message {
  readonly tick: number
  readonly port: number
  readonly status: number
  readonly first: number
  readonly second: number
}

export interface Smf {
  readonly clock: Clock
  readonly tempos: readonly Tempo[]
  readonly meters: readonly Meter[]
  /** All tracks in one line. At the same tick an earlier track comes first. */
  readonly messages: readonly Message[]
  readonly end: number
}

const META = 0xff
const SYSTEM = 0xf0
const PORT = 0x21
const END_OF_TRACK = 0x2f
const TEMPO = 0x51
const METER = 0x58
const PROGRAM = 0xc
const PRESSURE = 0xd
/** Notes as short as a 128th are written. */
const SHORTEST = 7

/** Reads bytes in turn, up to `end`. */
class Bytes {
  private readonly view: DataView
  constructor(private readonly bytes: Uint8Array, private at: number, private readonly end: number) {
    this.view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  }
  get left(): number {
    return this.end - this.at
  }
  private take(count: number): number {
    if (count > this.left) throw new Error('MIDI 파일이 중간에 끊겼습니다.')
    this.at += count
    return this.at - count
  }
  u8(): number {
    return this.view.getUint8(this.take(1))
  }
  u16(): number {
    return this.view.getUint16(this.take(2))
  }
  u32(): number {
    return this.view.getUint32(this.take(4))
  }
  name(): string {
    return String.fromCharCode(this.u8(), this.u8(), this.u8(), this.u8())
  }
  /** Seven bits in each byte, and the highest says that another one follows. */
  long(): number {
    let value = 0
    for (let count = 0; count < 4; count++) {
      const byte = this.u8()
      value = value * 128 + (byte & 127)
      if (byte < 128) return value
    }
    throw new Error('MIDI 파일의 길이 값이 잘못됐습니다.')
  }
  part(size: number): Bytes {
    const from = this.take(size)
    return new Bytes(this.bytes, from, from + size)
  }
  data(): number {
    const value = this.u8()
    if (value > 127) throw new Error('MIDI 메시지의 값이 잘못됐습니다.')
    return value
  }
}

function clockOf(division: number): Clock {
  if (division === 0) throw new Error('MIDI 파일의 시간 단위가 0입니다.')
  if (division < 0x8000) return { kind: 'quarter', ticks: division }
  const frames = 256 - (division >> 8)
  // 29 stands for the 30 frames of NTSC, which last 1.001 seconds.
  return { kind: 'second', ticks: (frames === 29 ? 30 / 1.001 : frames) * (division & 255) }
}

interface Heard {
  readonly tempos: Tempo[]
  readonly meters: Meter[]
  readonly messages: Message[]
}

/** Adds what one track says, and gives the tick where it ends. */
function readTrack(track: Bytes, heard: Heard): number {
  let tick = 0
  let port = 0
  let running = 0
  while (track.left > 0) {
    tick += track.long()
    const byte = track.u8()
    if (byte === META) {
      const kind = track.u8()
      const body = track.part(track.long())
      if (kind === END_OF_TRACK) return tick
      if (kind === PORT && body.left > 0) port = body.u8()
      else if (kind === TEMPO) heard.tempos.push(tempoOf(tick, body))
      else if (kind === METER) heard.meters.push(meterOf(tick, body))
      continue
    }
    if (byte >= SYSTEM) {
      track.part(track.long())
      running = 0
      continue
    }
    // A message without a status has that of the one before.
    if (byte >= 0x80) running = byte
    else if (running === 0) throw new Error('MIDI 메시지의 종류가 없습니다.')
    const first = byte >= 0x80 ? track.data() : byte
    const kind = running >> 4
    const second = kind === PROGRAM || kind === PRESSURE ? 0 : track.data()
    heard.messages.push({ tick, port, status: running, first, second })
  }
  return tick
}

function tempoOf(tick: number, body: Bytes): Tempo {
  const quarter = body.u8() * 65536 + body.u16()
  if (quarter === 0) throw new Error('MIDI 파일의 빠르기가 0입니다.')
  return { tick, quarter }
}

function meterOf(tick: number, body: Bytes): Meter {
  const numerator = body.u8()
  const power = body.u8()
  if (numerator === 0 || power > SHORTEST) throw new Error('MIDI 파일의 박자표가 잘못됐습니다.')
  return { tick, numerator, denominator: 2 ** power }
}

const byTick = (a: { readonly tick: number }, b: { readonly tick: number }) => a.tick - b.tick

function sameBytes(previous: Uint8Array, next: Uint8Array): boolean {
  if (previous.byteLength !== next.byteLength) return false
  for (let i = 0; i < previous.byteLength; i++) if (previous[i] !== next[i]) return false
  return true
}

/** A player can change speed, seek or move a loop without changing the
 * file. A maker may also edit its own buffer, so compare with a private
 * snapshot, even when the same typed array comes back. */
export function playingMidi() {
  let last: { bytes: Uint8Array; file: Smf } | undefined
  return {
    read(input: Uint8Array): Smf {
      if (last && sameBytes(last.bytes, input)) return last.file
      const bytes = new Uint8Array(input)
      const file = readSmf(bytes)
      last = { bytes, file }
      return file
    },
    clear(): void { last = undefined },
  }
}

export function readSmf(bytes: Uint8Array): Smf {
  const file = new Bytes(bytes, 0, bytes.byteLength)
  if (file.left < 14 || file.name() !== 'MThd') throw new Error('MIDI 파일이 아닙니다.')
  const header = file.part(file.u32())
  header.u16()
  header.u16()
  const clock = clockOf(header.u16())
  const heard: Heard = { tempos: [], meters: [], messages: [] }
  let end = 0
  while (file.left > 0) {
    const name = file.name()
    const chunk = file.part(file.u32())
    if (name === 'MTrk') end = Math.max(end, readTrack(chunk, heard))
  }
  return {
    clock,
    tempos: heard.tempos.sort(byTick),
    meters: heard.meters.sort(byTick),
    messages: heard.messages.sort(byTick),
    end,
  }
}
