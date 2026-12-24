// Small MIDI files and a small SoundFont for the tests of the player.

const text = (name: string) => [...name].map(letter => letter.charCodeAt(0))
const bytesOf = (value: number, count: number) => Array.from({ length: count }, (_, i) => Math.floor(value / 256 ** i) % 256)
const u16 = (value: number) => bytesOf(value, 2)
const u32 = (value: number) => bytesOf(value, 4)
const big = (bytes: number[]) => bytes.reverse()

/** Seven bits in each byte, as MIDI files write lengths. */
export function long(value: number): number[] {
  const last = value % 128
  const rest = Math.floor(value / 128)
  return rest === 0 ? [last] : [...long(rest).map((byte, index, all) => (index === all.length - 1 ? byte + 128 : byte)), last]
}

/** What a track says at a tick, as the bytes of the file. */
export interface Said {
  readonly tick: number
  readonly bytes: readonly number[]
}

export const said = (tick: number, ...bytes: number[]): Said => ({ tick, bytes })
export const note = (tick: number, length: number, key: number, velocity = 100, channel = 0): Said[] => [
  said(tick, 0x90 + channel, key, velocity),
  said(tick + length, 0x80 + channel, key, 0),
]
export const tempo = (tick: number, quarter: number): Said => said(tick, 0xff, 0x51, 3, ...big(bytesOf(quarter, 3)))
export const meter = (tick: number, numerator: number, power: number): Said => said(tick, 0xff, 0x58, 4, numerator, power, 24, 8)

export function midiFile(division: number, end: number, ...tracks: ReadonlyArray<readonly Said[]>): Uint8Array {
  const chunks = tracks.map(track => {
    let at = 0
    const body: number[] = []
    // Of two things at one tick the one that was named first stays first.
    for (const { tick, bytes } of [...track].sort((a, b) => a.tick - b.tick)) {
      body.push(...long(tick - at), ...bytes)
      at = tick
    }
    body.push(...long(end - at), 0xff, 0x2f, 0)
    return [...text('MTrk'), ...big(u32(body.length)), ...body]
  })
  return Uint8Array.from([
    ...text('MThd'), 0, 0, 0, 6, 0, 1, ...big(u16(tracks.length)), ...big(u16(division)), ...chunks.flat(),
  ])
}

const chunk = (name: string, body: number[]): number[] => [...text(name), ...u32(body.length), ...body, ...(body.length % 2 ? [0] : [])]
const list = (name: string, ...chunks: number[][]) => chunk('LIST', [...text(name), ...chunks.flat()])
const NAME = Array.from({ length: 20 }, () => 0)

/** A SoundFont with one recording that every key of the given instruments plays. */
export function smallFont(...instruments: ReadonlyArray<readonly [bank: number, program: number]>): Uint8Array {
  const samples = Array.from({ length: 256 }, (_, i) => u16((i * 97) % 65536)).flat()
  const zone = (at: number) => [...u16(at), ...u16(0)]
  const presets = [...instruments, [0, 0] as const].flatMap(([bank, program], i) => [
    ...NAME, ...u16(program), ...u16(bank), ...u16(i), ...Array.from({ length: 12 }, () => 0),
  ])
  const setting = (which: number, value: number) => [...u16(which), ...u16(value)]
  const recording = [...NAME, ...u32(0), ...u32(256), ...u32(32), ...u32(224), ...u32(44_100), 60, 0, ...u16(0), ...u16(1)]
  return Uint8Array.from(chunk('RIFF', [
    ...text('sfbk'),
    ...list('INFO', chunk('ifil', [...u16(2), ...u16(4)])),
    ...list('sdta', chunk('smpl', samples)),
    ...list('pdta',
      chunk('phdr', presets),
      chunk('pbag', [...instruments, null].flatMap((_, i) => zone(i))),
      chunk('pmod', Array.from({ length: 10 }, () => 0)),
      chunk('pgen', [...instruments.flatMap(() => setting(41, 0)), ...setting(0, 0)]),
      chunk('inst', [...NAME, ...u16(0), ...NAME, ...u16(1)]),
      chunk('ibag', [...zone(0), ...zone(2)]),
      chunk('imod', Array.from({ length: 10 }, () => 0)),
      // It goes round while the key is held.
      chunk('igen', [...setting(54, 1), ...setting(53, 0), ...setting(0, 0)]),
      chunk('shdr', [...recording, ...Array.from({ length: 46 }, () => 0)])),
  ]))
}
