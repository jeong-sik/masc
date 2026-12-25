import { useState } from 'react'
import type { Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { nowMs1sSignal, useNowMs1sTicker } from '../../lib/now-signal'
import { formatElapsedCompact } from './chat-blocks'

/** When the running-turn rows were read, and whether a turn event has asked for them again since. */
export interface KeeperTurnsObservation {
  readonly observedAt: number
  /** A turn event came after the read and the re-read has not answered: the rows may be over. */
  readonly stale: boolean
}

/**
 * The read a running turn's time counts on from. While a turn event's re-read is pending the rows may be over, so
 * the time stops (`KeeperTurnElapsed` with `live` false) and counts on when the re-read answers. The turns are not
 * kept through a failed read, so a failed read leaves no value and no time.
 */
export function keeperTurnsObservation(turns: Observed<unknown>): KeeperTurnsObservation | null {
  return turns.kind === 'value' ? { observedAt: turns.updatedAt, stale: turns.stale } : null
}

const TURN_ELAPSED_HINT = '턴 경과 시간'
const OPEN_WORK_SINCE_HINT = '이 상태로 지난 시간'

/** The clock in milliseconds, read again each second while `live`. */
export function useNowMs(live: boolean): number {
  useNowMs1sTicker(live)
  return live ? Math.max(nowMs1sSignal.value, Date.now()) : Date.now()
}

/** `42s`, `17m`, `1h 05m`: the seconds are left out once there is a minute. */
function formatElapsedMinutes(seconds: number): string {
  return seconds >= 60 && seconds < 3600 ? `${Math.floor(seconds / 60)}m` : formatElapsedCompact(seconds)
}

/** How long a running turn has run. While [live] it counts each second. When it stops it holds the time it
 *  showed then, so it never steps back to the last observation; drawn stopped, it shows the time at
 *  [observedAt]. In a list of many turns, [inMinutes] keeps the times short and still. */
export function KeeperTurnElapsed({ startedAt, observedAt, live, inMinutes = false }: {
  readonly startedAt: number
  readonly observedAt: number
  readonly live: boolean
  readonly inMinutes?: boolean
}) {
  const now = useNowMs(live)
  // Where the clock stood when [live] last changed: the moment it stopped, or the read it counts on from.
  const [mark, setMark] = useState(() => ({ live, at: observedAt }))
  const at = mark.live === live ? mark.at : live ? observedAt : Math.max(now, observedAt)
  if (mark.live !== live) setMark({ live, at })
  const elapsedAt = live ? Math.max(now, observedAt) : Math.max(at, observedAt)
  const seconds = (elapsedAt - startedAt) / 1000
  return html`<span className="kp-turn-elapsed" role="timer" aria-label=${TURN_ELAPSED_HINT} title=${TURN_ELAPSED_HINT}>${(inMinutes ? formatElapsedMinutes : formatElapsedCompact)(seconds)}</span>`
}

/** How long the state the progress line names has lasted. Drawn for a turn
 *  confirmed alive: a last observation says what was open, not for how long
 *  it still is. */
export function OpenWorkSince({ sinceUnix }: { readonly sinceUnix: number }) {
  const seconds = Math.max(0, useNowMs(true) / 1000 - sinceUnix)
  return html`<span className="kp-turn-elapsed" role="timer" aria-label=${OPEN_WORK_SINCE_HINT} title=${OPEN_WORK_SINCE_HINT}>${formatElapsedCompact(seconds)}</span>`
}
