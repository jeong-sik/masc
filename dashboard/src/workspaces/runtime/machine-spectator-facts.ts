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
    if (typeof at !== 'number' || !Number.isFinite(at) || typeof who !== 'string' || typeof action !== 'string') {
      return { kind: 'unreadable' }
    }
    entries.push({ at, who, action })
  }
  return { kind: 'entries', entries }
}

/** The newest rows the viewer lists; the feed is newest first. */
export const SHOWN_ACTIONS = 5

/**
 * `GET /api/v1/play/seat` as the dashboard reads it: who this session is,
 * whether a DOS machine runs, and who holds its controller.
 */
export type Seat =
  | { readonly kind: 'unread' }
  | { readonly kind: 'unreadable' }
  | {
      readonly kind: 'read'
      readonly me: string
      readonly machine: boolean
      readonly controller: string | null
      readonly recoverable: boolean
    }

export function decodeSeat(value: unknown): Seat {
  if (!isJsonRecord(value)) return { kind: 'unreadable' }
  const { name, machine, controller, controller_recoverable: recoverable } = value
  if (typeof name !== 'string' || typeof machine !== 'boolean' || typeof recoverable !== 'boolean'
    || (controller !== null && typeof controller !== 'string')) {
    return { kind: 'unreadable' }
  }
  return { kind: 'read', me: name, machine, controller, recoverable }
}

/** The holder line under the screen, or nothing when there is nothing to say yet. */
export function seatLine(seat: Seat): string | null {
  switch (seat.kind) {
    case 'unread':
      return null
    case 'unreadable':
      return '조종권을 확인하지 못했습니다.'
    case 'read':
      if (!seat.machine) return null
      if (seat.controller === null) return '조종권이 비어 있습니다. 먼저 누르는 사람이 가져갑니다.'
      if (seat.controller === seat.me) return '내 차례입니다 (' + seat.me + ')'
      if (seat.recoverable) return seat.controller + ' 님이 떠났습니다. 먼저 누르는 사람이 이어받습니다.'
      return seat.controller + ' 님 차례입니다'
  }
}

/**
 * How wide to draw a frame in [available] CSS pixels. Pixels stay square
 * only at a whole multiple of the machine's own width, so a wider panel gets
 * the largest one that fits. A narrower panel shrinks the frame smoothly:
 * shrinking it pixel for pixel would drop whole rows of the picture.
 */
export function screenFit(available: number, frameWidth: number): { readonly width: number; readonly crisp: boolean } {
  if (available >= frameWidth) return { width: frameWidth * Math.floor(available / frameWidth), crisp: true }
  return { width: available, crisp: false }
}
