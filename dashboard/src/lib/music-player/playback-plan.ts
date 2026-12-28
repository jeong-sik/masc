import type { Asked, Place } from '../../../../tools/music-rules/music-rules.mjs'
import type { Line, Song } from './song'

export const SONG = 1

/** How many messages come before a frame. */
function countBefore({ time }: Line, frame: number): number {
  let low = 0
  let high = time.length
  while (low < high) {
    const middle = (low + high) >> 1
    if (time[middle]! < frame) low = middle + 1
    else high = middle
  }
  return low
}

/**
 * The rules see one continuous pass. Before its first event, a marker
 * restores the instrument state. After its last frame, only count-in
 * events are allowed. A single clock carries fractional frames across
 * both boundaries, including when the pace changes.
 */
export interface PlaybackPlan extends Asked {
  readonly marker: number
  readonly finish: number
  readonly firstClick: number
  readonly between?: Line
}

export function planOf({ line, countIn, repeat, speed }: Song): PlaybackPlan {
  if (!repeat) return {
    song: line, countIn, speed, repeats: false, from: 0, upto: 0,
    finish: line.end, marker: Infinity, firstClick: Infinity,
  }
  const { from, upto: finish, between } = repeat
  if (from < 0 || from >= finish || finish > line.end) throw new Error('곡 안에서 반복할 구간을 고르세요.')
  const marker = countBefore(line, from)
  const last = countBefore(line, finish)
  const firstClick = last + 1
  const time = new Int32Array(firstClick + (between?.time.length ?? 0))
  time.set(line.time.subarray(0, marker))
  time[marker] = from
  time.set(line.time.subarray(marker, last), marker + 1)
  if (between) {
    for (let i = 0; i < between.time.length; i++) time[firstClick + i] = finish + between.time[i]!
  }
  const upto = finish + (between?.end ?? 0)
  return { song: { time, end: upto }, countIn, speed, repeats: true, from, upto,
    marker, finish, firstClick, between }
}

export function betweenPasses(plan: PlaybackPlan, place: Place): boolean {
  return !!plan.between && place.length !== 0 && place[0] === SONG && place[1] >= plan.finish
}

/** The cursor starts with no sounding notes during a count between passes. */
export function messagesBehind(plan: PlaybackPlan, place: Place): number | null {
  if (place.length === 0) return null
  if (betweenPasses(plan, place)) return 0
  const behind = place[3]
  return behind > plan.marker ? behind - 1 : behind
}
