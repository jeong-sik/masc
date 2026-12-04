import { encodeMidiFile, importMidiSource, meterEvent, midiSourcePattern } from './midi-source.mjs'
import { barSpan, meterSegments } from './meter-bars.mjs'

// The browser's AlphaSynth handles keys, but ignores MIDI CC64. Move key
// releases to pedal-up in the listening copy. Release a sustained copy before
// a new attack on the same key so the later release cannot silence the new one.
function sustainEvents(performance) {
  const pedals = new Map(), events = []
  function release(pedal, key, tick) {
    for (const event of pedal.get(key)) events.push({ ...event, tick })
    pedal.delete(key)
  }
  for (const event of performance.events) {
    if (event.kind === 'channel') {
      const [status, key, value] = event.bytes, type = status >> 4
      const route = event.port * 16 + (status & 15)
      const pedal = pedals.get(route)
      if (pedal) {
        if (type === 8 || (type === 9 && value === 0)) {
          if (!pedal.has(key)) pedal.set(key, [])
          pedal.get(key).push(event)
          continue
        }
        if (type === 9 && pedal.has(key)) release(pedal, key, event.tick)
        if (type === 11 && ((key === 64 && value < 64) || key === 120 || key === 121 || key === 123)) {
          for (const held of pedal.keys()) release(pedal, held, event.tick)
          if (key === 64 || key === 121) pedals.delete(route)
        }
      }
      if (type === 11 && key === 64) {
        if (value >= 64 && !pedal) pedals.set(route, new Map())
        continue
      }
    }
    events.push(event)
  }
  for (const pedal of pedals.values())
    for (const key of pedal.keys()) release(pedal, key, performance.ticks)
  return events
}

// AlphaSynth's silent seek clears sounding voices. Rebase a private listening
// copy to tick zero so a guitar note crossing the selection can be heard.
export async function auditionMidi(bytes, { startTick, endTick }) {
  if (!Number.isSafeInteger(startTick) || startTick < 0 || !Number.isSafeInteger(endTick) || endTick <= startTick)
    throw new Error('Select an increasing range in whole MIDI ticks')
  const performance = midiSourcePattern(importMidiSource(bytes))
  if (performance.timing.kind !== 'ppq') throw new Error('Audition needs a musical tick clock')
  const ppq = performance.timing.ppq, horizon = Math.max(performance.ticks, 4 * ppq)
  if (endTick > horizon) {
    const meters = performance.events.flatMap(event => {
      const meter = meterEvent(event)
      return meter ? [{ tick: event.tick, numerator: meter.numerator, denominator: meter.denominator }] : []
    })
    if (endTick > barSpan(horizon - 1, meterSegments(meters), ppq).end)
      throw new Error('Select a range within the final bar of the song')
  }
  const duration = endTick - startTick, wire = sustainEvents(performance)
  const entering = new Set(), closing = []
  const byId = new Map(wire.map(event => [event.id, event]))
  for (const note of performance.notes) {
    const release = byId.get(note.off)
    if (note.start >= endTick || release.tick <= startTick) continue
    if (note.start < startTick) entering.add(note.id)
    if (release.tick >= endTick) closing.push(release)
  }
  // A dangling attack in an imported SMF still sounds until the end of that
  // performance. Keep the attack when its voice overlaps the selection.
  for (const diagnostic of performance.diagnostics) {
    if (diagnostic.kind === 'unclosed-note') entering.add(diagnostic.event)
  }
  const atEntry = (type, fallback) => {
    const active = performance.events.findLast(event => event.tick <= startTick && event.kind === 'meta' && event.type === type)
    return { tick: 0, kind: 'meta', type, data: active?.data ?? fallback }
  }
  const events = [atEntry(0x51, [0x07, 0xa1, 0x20]), atEntry(0x58, [4, 2, 24, 8])]
  let port = 0
  function append(event, tick) {
    if (event.kind === 'channel' && event.port !== port) {
      port = event.port
      events.push({ tick, kind: 'meta', type: 0x21, data: [port] })
    }
    events.push({ ...event, tick })
  }
  for (const event of wire) {
    if (event.tick >= endTick) break
    if (event.kind === 'meta') {
      if (event.tick <= startTick || (event.type !== 0x51 && event.type !== 0x58)) continue
    } else if (event.kind === 'channel') {
      const type = event.bytes[0] >> 4
      if (event.tick < startTick && (type === 8 || type === 9) && !entering.has(event.id)) continue
    } else continue // The Studio browser synth accepts channel, tempo and meter events.
    // Merge in performance order: a program/bend on another SMF track can
    // precede an entering attack, including several changes at one tick.
    append(event, Math.max(0, event.tick - startTick))
  }
  for (const release of closing) append(release, duration)
  events.push({ tick: duration, kind: 'meta', type: 0x2f, data: [] })
  return encodeMidiFile({ division: performance.timing.ppq, tracks: [events] })
}
