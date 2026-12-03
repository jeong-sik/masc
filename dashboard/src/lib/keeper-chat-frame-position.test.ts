import { describe, expect, it } from 'vitest'
import { observerFramePosition } from './keeper-chat-frame-position'

describe('observerFramePosition', () => {
  it.each([
    [{}, { ok: true, position: null }],
    [{ seq: 4, frame_index: 0 }, { ok: true, position: { seq: 4, index: 0 } }],
    [{ seq: 4, frame_index: 3 }, { ok: true, position: { seq: 4, index: 3 } }],
    [{ seq: 4 }, { ok: false, field: 'frame_index' }],
    [{ frame_index: 0 }, { ok: false, field: 'seq' }],
    [{ seq: -1, frame_index: 0 }, { ok: false, field: 'seq' }],
    [{ seq: 4, frame_index: 0.5 }, { ok: false, field: 'frame_index' }],
  ])('reads the frame position from seq and frame_index together: %o', (fields: { seq?: number; frame_index?: number }, expected) => {
    expect(observerFramePosition(fields.seq, fields.frame_index)).toMatchObject(expected)
  })
})
