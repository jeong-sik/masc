import { describe, expect, it } from 'vitest'
import { decodeActionFeed, decodeSeat, screenFit, seatLine } from './machine-spectator-facts'

describe('decodeActionFeed', () => {
  it('tells a machine without a feed from a feed it cannot read', () => {
    expect(decodeActionFeed(undefined)).toEqual({ kind: 'none' })
    expect(decodeActionFeed('press up')).toEqual({ kind: 'unreadable' })
    expect(decodeActionFeed([{ at: 1, who: 'a' }])).toEqual({ kind: 'unreadable' })
    expect(decodeActionFeed([{ at: Number.NaN, who: 'a', action: 'b' }])).toEqual({ kind: 'unreadable' })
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
  const read = (controller: string | null, recoverable = false) =>
    decodeSeat({ name: 'operator', machine: true, controller, controller_recoverable: recoverable, connected: true })

  it('names who moves next the way the game room does', () => {
    expect(seatLine(read(null))).toBe('조종권이 비어 있습니다. 먼저 누르는 사람이 가져갑니다.')
    expect(seatLine(read('operator'))).toBe('내 차례입니다 (operator)')
    expect(seatLine(read('goo-yang-bong'))).toBe('goo-yang-bong 님 차례입니다')
    expect(seatLine(read('goo-yang-bong', true))).toBe('goo-yang-bong 님이 떠났습니다. 먼저 누르는 사람이 이어받습니다.')
  })

  it('says nothing before a read or without a machine, and says when the read failed', () => {
    expect(seatLine({ kind: 'unread' })).toBeNull()
    expect(seatLine(decodeSeat({ name: 'operator', machine: false, controller: null, controller_recoverable: false })))
      .toBeNull()
    expect(seatLine(decodeSeat({ name: 'operator', machine: true, controller: 3, controller_recoverable: false })))
      .toBe('조종권을 확인하지 못했습니다.')
  })
})

describe('screenFit', () => {
  it('draws a whole multiple of the frame when the panel is wider', () => {
    expect(screenFit(700, 320)).toEqual({ width: 640, crisp: true })
    expect(screenFit(640, 640)).toEqual({ width: 640, crisp: true })
    expect(screenFit(1290, 640)).toEqual({ width: 1280, crisp: true })
  })

  it('shrinks smoothly when the panel is narrower than the frame', () => {
    expect(screenFit(636, 640)).toEqual({ width: 636, crisp: false })
  })
})
