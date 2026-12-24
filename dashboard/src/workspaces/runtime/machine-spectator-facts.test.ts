import { describe, expect, it } from 'vitest'
import { decodeActionFeed, decodeSeat, isSeatChange, readWav, screenFit, seatLine, wavChannel, type Turn } from './machine-spectator-facts'

describe('decodeActionFeed', () => {
  it('tells a machine without a feed from a feed it cannot read', () => {
    expect(decodeActionFeed(undefined)).toEqual({ kind: 'none' })
    expect(decodeActionFeed('press up')).toEqual({ kind: 'unreadable' })
    expect(decodeActionFeed([{ at: 1, who: 'a' }])).toEqual({ kind: 'unreadable' })
    expect(decodeActionFeed([{ at: Number.NaN, who: 'a', action: 'b' }])).toEqual({ kind: 'unreadable' })
    expect(decodeActionFeed([{ at: 1e13, who: 'a', action: 'b' }])).toEqual({ kind: 'unreadable' })
  })

  it('keeps the worker order, newest first', () => {
    expect(decodeActionFeed([
      { at: 20, who: 'goo-yang-bong', action: 'press up' },
      { at: 10, who: 'worker start', action: 'restore autosave' },
    ])).toEqual({
      kind: 'entries',
      entries: [
        { at: 20, who: 'goo-yang-bong', action: 'press up' },
        { at: 10, who: 'worker start', action: 'restore autosave' },
      ],
    })
  })
})

describe('seat', () => {
  const read = (controller: string | null, turn: Turn) =>
    decodeSeat({ name: 'operator', machine: true, controller, turn, can_move: turn !== 'another', connected: true })

  it('names who moves next the way the game room does', () => {
    expect(seatLine(read(null, 'nobody'))).toBe('조종권이 비어 있습니다. 먼저 누르는 사람이 가져갑니다.')
    expect(seatLine(read('operator', 'you'))).toBe('내 차례입니다 (operator)')
    expect(seatLine(read('goo-yang-bong', 'another'))).toBe('goo-yang-bong 님 차례입니다')
    expect(seatLine(read('goo-yang-bong', 'departed'))).toBe('goo-yang-bong 님이 떠났습니다. 먼저 누르는 사람이 이어받습니다.')
  })

  it('says when this name left the game room and cannot press', () => {
    expect(seatLine(decodeSeat({ name: 'operator', machine: true, controller: null, turn: 'nobody', can_move: false, connected: false })))
      .toBe('이 계정은 게임룸에서 조종 연결을 끊어 누를 수 없습니다.')
  })

  it('says nothing before a read or without a machine, and says when the read failed', () => {
    expect(seatLine({ kind: 'unread' })).toBeNull()
    expect(seatLine(decodeSeat({ name: 'operator', machine: false, controller: null, turn: null, can_move: false, connected: true })))
      .toBeNull()
    expect(seatLine(decodeSeat({ name: 'operator', machine: true, controller: 3, turn: 'another', can_move: false, connected: true })))
      .toBe('조종권을 확인하지 못했습니다.')
    expect(seatLine(decodeSeat({ name: 'operator', machine: true, controller: 'goo-yang-bong', turn: 'mine', can_move: true, connected: true })))
      .toBe('조종권을 확인하지 못했습니다.')
  })
})

describe('screenFit', () => {
  it('draws a whole multiple of the frame when the panel is wider', () => {
    expect(screenFit(700, 320)).toEqual({ width: 640, crisp: true })
    expect(screenFit(640, 640)).toEqual({ width: 640, crisp: true })
    expect(screenFit(1310, 640)).toEqual({ width: 1280, crisp: true })
  })

  it('grows by a multiple only with room left for a scrollbar, and keeps the width it shows', () => {
    expect(screenFit(1290, 640)).toEqual({ width: 640, crisp: true })
    expect(screenFit(1290, 640, 1280)).toEqual({ width: 1280, crisp: true })
    expect(screenFit(1275, 640, 1280)).toEqual({ width: 640, crisp: true })
  })

  it('shrinks smoothly when the panel is narrower than the frame', () => {
    expect(screenFit(636, 640)).toEqual({ width: 636, crisp: false })
  })
})

describe('isSeatChange', () => {
  const frame = (fields: Record<string, unknown>) => ({ type: 'workspace_dataset_changed', ts_unix: 1, ...fields })
  it('hears DOS machine, seat and client changes and nothing else', () => {
    expect(isSeatChange(frame({ dataset: 'machine_live', machine: 'dos' }))).toBe(true)
    expect(isSeatChange(frame({ dataset: 'play_seats' }))).toBe(true)
    expect(isSeatChange(frame({ dataset: 'clients' }))).toBe(true)
    expect(isSeatChange(frame({ dataset: 'machine_live', machine: 'msx' }))).toBe(false)
    expect(isSeatChange(frame({ dataset: 'play_room', machine: 'dos' }))).toBe(false)
    expect(isSeatChange({ type: 'keeper_heartbeat', dataset: 'play_seats' })).toBe(false)
  })
})

// A WAV file as Dos_audio.wav_header writes it, with fields a case can bend.
function wav(samples: readonly number[], { channels = 1, bits = 16, format = 1, rate = 49_716 } = {}): ArrayBuffer {
  const data = samples.length * 2
  const view = new DataView(new ArrayBuffer(44 + data))
  const tag = (at: number, text: string) => { for (let i = 0; i < 4; i += 1) view.setUint8(at + i, text.charCodeAt(i)) }
  tag(0, 'RIFF'); view.setUint32(4, 36 + data, true); tag(8, 'WAVE')
  tag(12, 'fmt '); view.setUint32(16, 16, true); view.setUint16(20, format, true); view.setUint16(22, channels, true)
  view.setUint32(24, rate, true); view.setUint32(28, rate * channels * (bits / 8), true)
  view.setUint16(32, channels * (bits / 8), true); view.setUint16(34, bits, true)
  tag(36, 'data'); view.setUint32(40, data, true)
  samples.forEach((sample, index) => view.setInt16(44 + index * 2, sample, true))
  return view.buffer
}

describe('readWav', () => {
  it('reads a mono 16-bit PCM clip at its own rate', () => {
    const clip = readWav(wav([0, 16_384, -32_768]))
    expect(clip.ok).toBe(true)
    if (!clip.ok) return
    expect(clip.value.rate).toBe(49_716)
    expect(clip.value.samples).toBe(3)
    expect([...wavChannel(clip.value)]).toEqual([0, 0.5, -1])
  })

  it('refuses every other file', () => {
    const truncated = wav([1, 2]).slice(0, 46)
    for (const bytes of [
      wav([1, 2], { channels: 2 }),
      wav([1, 2], { bits: 8 }),
      wav([1, 2], { format: 3 }),
      truncated,
      wav([]).slice(0, 43),
    ]) expect(readWav(bytes).ok).toBe(false)
  })
})
