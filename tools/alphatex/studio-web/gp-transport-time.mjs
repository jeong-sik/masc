import { importMidiSource, midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { sourceSecondsAtTick, sourceTickAtSeconds } from '../midi-source-playback.mjs'
import { tempoPoints, valueAt, writtenBars } from '../score-mix.mjs'
import { beatIn } from './gp-beat-selection.mjs'

export function minutes(ms) {
  const field = n => String(n).padStart(2, '0')
  return field(Math.floor(ms / 60000)) + ':' + field(Math.floor(ms / 1000) % 60)
}

// Cursor moves must not render a performance. Use the written tempo marks
// until the first actual playback or seek supplies an expanded timeline.
export function writtenTempo(score) {
  const points = tempoPoints(score)
  const bars = points.some(p => p.linear) ? writtenBars(score) : []
  const lane = { points, bars, base: score.tempo }
  return pos => {
    const length = score.masterBars[pos.bar].calculateDuration()
    const offset = beatIn(score, pos)?.displayStart ?? 0
    return valueAt(lane, { bar: pos.bar, position: length ? offset / length : 0 })
  }
}

function lastIndex(rows, tick) {
  let first = 0, after = rows.length
  while (after - first > 1) {
    const mid = Math.floor((first + after) / 2)
    if (rows[mid].tick <= tick) first = mid
    else after = mid
  }
  return first
}

// Preserve MIDI tempo boundaries and the final release, including notes
// sustained beyond the last written bar. The display does not retain every
// MIDI message or try to infer time from the playback speed.
export function performanceTime({ bytes, bars }, count) {
  let played
  try { played = midiSourcePattern(importMidiSource(bytes)) }
  catch (cause) { throw new Error('MIDI에서 원곡의 재생 시간을 읽을 수 없습니다.', { cause }) }
  const { ticks, seconds, timing } = played
  if (timing.kind !== 'ppq' || !(seconds > 0) || !Array.isArray(bars) || !bars.length ||
      bars.some(({ tick, end, index }, i) => !Number.isInteger(index) || index < 0 || index >= count ||
        !Number.isSafeInteger(tick) || !Number.isSafeInteger(end) || tick !== (i ? bars[i - 1].end : 0) ||
        end <= tick || end > ticks))
    throw new Error('MIDI에 맞는 마디별 재생 위치를 확인할 수 없습니다.')
  const events = [{ tick: 0, seconds: 0, bpm: 120 }]
  for (const event of played.events) {
    const change = tempoEvent(event)
    if (!change) continue
    if (events.at(-1).tick === event.tick) events.pop()
    events.push({ tick: event.tick, seconds: event.seconds, bpm: change.value })
  }
  if (events.at(-1).tick < ticks) events.push({ tick: ticks, seconds, bpm: events.at(-1).bpm })
  const clock = { ticks, seconds, events }
  return {
    bars, ticks, ms: Math.max(1, Math.round(seconds * 1000)),
    visit: tick => lastIndex(bars, tick),
    bpm: tick => events[lastIndex(events, tick)].bpm,
    millis: tick => Math.round(sourceSecondsAtTick(clock, tick) * 1000),
    seek: ms => Math.min(ticks - 1, Math.max(0, Math.round(sourceTickAtSeconds(clock, ms / 1000)))),
  }
}
