// Where a Keeper chat frame sits on the wire: the journal seq of the event
// that produced it and its index among that event's frames, counted from 0
// (RFC-agui-1-0-conformance D2, frame position and resume). One journal event
// can produce several frames, so the seq alone does not name a frame.
//
// The server's lib/sse_wire/chat_frame_position.mli owns the shape. The
// observer stream spells a position as integer fields `seq` and `frame_index`,
// both or neither; the TUI reads them with the same rule.

import { isCount } from './type-guards'

export interface ChatFramePosition {
  readonly seq: number
  readonly index: number
}

export type ObserverFramePosition =
  | { readonly ok: true; readonly position: ChatFramePosition | null }
  | { readonly ok: false; readonly field: 'seq' | 'frame_index'; readonly reason: string }

/** Reads the observer's `seq` and `frame_index`. A missing or null field is
 * absent; a frame without a position carries neither. One field alone, or a
 * value that is not a non-negative integer, is an error. */
export function observerFramePosition(seq: unknown, frameIndex: unknown): ObserverFramePosition {
  const hasSeq = seq !== undefined && seq !== null
  const hasIndex = frameIndex !== undefined && frameIndex !== null
  if (!hasSeq && !hasIndex) return { ok: true, position: null }
  if (!hasIndex) return { ok: false, field: 'frame_index', reason: 'seq without frame_index' }
  if (!hasSeq) return { ok: false, field: 'seq', reason: 'frame_index without seq' }
  if (!isCount(seq)) return { ok: false, field: 'seq', reason: 'seq must be an integer >= 0' }
  if (!isCount(frameIndex)) return { ok: false, field: 'frame_index', reason: 'frame_index must be an integer >= 0' }
  return { ok: true, position: { seq, index: frameIndex } }
}

const STREAM_FRAME_ID = /^(0|[1-9][0-9]*):(0|[1-9][0-9]*)$/

/** Reads the SSE id of a chat stream's frame. `null` for a frame without a position. */
export function streamFramePosition(id: string | null): ChatFramePosition | null {
  const parts = id === null ? null : STREAM_FRAME_ID.exec(id)
  if (parts === null) return null
  const seq = Number(parts[1])
  const index = Number(parts[2])
  return isCount(seq) && isCount(index) ? { seq, index } : null
}

/** Orders by seq, then index. */
export function compareChatFramePosition(a: ChatFramePosition, b: ChatFramePosition): number {
  return a.seq - b.seq || a.index - b.index
}

/** The chat stream's SSE id spelling, `<seq>:<index>`; also a Map key. */
export function chatFramePositionKey(position: ChatFramePosition): string {
  return `${position.seq}:${position.index}`
}
