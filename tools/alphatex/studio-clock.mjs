// The original MIDI file remains the reference for controllers, lyrics and
// markers. A structural edit stores just the new tick of each displaced event.
// Notes already have editable times. Their IDs and release bytes stay intact.
import { meterBytes, meterEvent, midiSourcePattern, tempoBytes, tempoEvent } from './midi-source.mjs'

const endMarker = event => event.kind === 'meta' && event.type === 0x2f
const portChange = event => event.kind === 'meta' && event.type === 0x21
const keyEvent = event => event.kind === 'channel' && [0x80, 0x90].includes(event.bytes[0] & 0xf0)
const timed = event => !keyEvent(event) && !endMarker(event) && !portChange(event) && !meterEvent(event) && !tempoEvent(event)

export function scoreTick(value) {
  if (!Number.isSafeInteger(value) || value < 0) throw new Error('MIDI 시각은 0 이상의 정수여야 합니다.')
  return value
}

function signatureMap(rows, parse) {
  if (!Array.isArray(rows) || rows[0]?.tick !== 0) throw new Error('곡의 첫 박자와 빠르기가 필요합니다.')
  return rows.map((row, index) => {
    const tick = scoreTick(row.tick)
    if (index && tick <= rows[index - 1].tick) throw new Error('같은 위치에 박자나 빠르기를 두 번 쓸 수 없습니다.')
    return { tick, ...parse(row) }
  })
}

export function checkedClock(clock, ppq) {
  if (clock === null) return null
  const { tempos, meters, moves } = clock
  if (!Array.isArray(moves)) throw new Error('MIDI 위치 목록이 필요합니다.')
  return {
    tempos: signatureMap(tempos, ({ bpm }) => {
      const data = tempoBytes(bpm)
      return { bpm: tempoEvent({ kind: 'meta', type: 0x51, data }).value }
    }),
    meters: signatureMap(meters, ({ numerator, denominator, clocks, notated32nds }) => {
      const data = meterBytes({ numerator, denominator, clocks, notated32nds })
      if (!Number.isSafeInteger(ppq * 4 * numerator / denominator)) throw new Error('마디 경계가 MIDI 틱 사이에 있습니다.')
      return { numerator, denominator, clocks: data[2], notated32nds: data[3] }
    }),
    moves: moves.map(({ id, tick }) => {
      if (typeof id !== 'string' || !id) throw new Error('MIDI 이벤트를 선택하세요.')
      return { id, tick: scoreTick(tick) }
    }),
  }
}

// A MIDI port change after the start changes the identity of a key. The
// source editor cannot move a note through one and keep its route.
export function clockForEdit(song, sheet, move) {
  const performance = midiSourcePattern(song.midi)
  const clock = sheet.clock
  if (move && (performance.events.some(event => portChange(event) && event.tick > 0) ||
      performance.diagnostics.some(d => d.kind === 'unmatched-note-off' || d.kind === 'unclosed-note')))
    throw new Error('도중에 MIDI 포트가 바뀌거나 짝이 없는 음이 있어 마디를 옮길 수 없습니다.')
  const byTick = rows => [...new Map(rows.map(row => [row.tick, row])).values()]
  const meters = performance.events.map(meterEvent).filter(Boolean)
    .map(({ tick, numerator, denominator, clocks, notated32nds }) => ({ tick, numerator, denominator, clocks, notated32nds }))
  const times = new Map(clock?.moves.map(({ id, tick }) => [id, tick]))
  const moves = move ? performance.events.filter(timed).flatMap(event => {
    const at = times.get(event.id) ?? event.tick
    // Keep a file's setup, including its program and bank, at the start.
    const tick = at === 0 ? at : move(at)
    return tick === event.tick ? [] : [{ id: event.id, tick }]
  }) : clock?.moves ?? []
  return { moves, tempos: clock?.tempos ?? byTick(song.tempos),
    meters: clock?.meters ?? byTick([...song.meters, ...meters].sort((a, b) => a.tick - b.tick)) }
}

// Use the very same ordered events to describe, preview and export the song.
// All conductor events go to the first track, ahead of what sounds there.
export function scoredPerformance(source, sheet) {
  const clock = sheet?.clock
  if (!clock) return midiSourcePattern(source)
  const moves = new Map(clock.moves.map(({ id, tick }) => [id, tick]))
  if (moves.size !== clock.moves.length) throw new Error('MIDI 이벤트 위치가 중복됐습니다.')
  const performance = midiSourcePattern(source, { tickOf(event) {
    if (!moves.has(event.id) || !timed(event)) return event.tick
    const tick = moves.get(event.id)
    moves.delete(event.id)
    return tick
  } })
  if (moves.size) throw new Error('위치를 바꿀 수 없는 MIDI 이벤트입니다.')
  const meta = (tick, type, data) => ({ track: 0, tick, kind: 'meta', type, data })
  const events = [
    ...clock.tempos.map(({ tick, bpm }) => meta(tick, 0x51, tempoBytes(bpm))),
    ...clock.meters.map(meter => meta(meter.tick, 0x58, meterBytes(meter))),
  ]
  const ends = []
  for (const event of performance.events) {
    if (endMarker(event)) ends.push(event)
    else if (tempoEvent(event) || meterEvent(event)) continue
    else events.push(event)
  }
  events.sort((a, b) => a.tick - b.tick || a.track - b.track)
  const ticks = Math.max(sheet.endTick, events.at(-1)?.tick ?? 0)
  for (const end of ends) events.push({ ...end, tick: ticks })
  return { ...performance, events, ticks }
}
