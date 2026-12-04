import { encodeMidiFile, importMidiSource, midiSourcePattern } from './midi-source.mjs'

// AlphaSynth's silent seek clears sounding voices. Rebase a private listening
// copy to tick zero so a guitar note crossing the selection can be heard.
export async function auditionMidi(bytes, { startTick, endTick }) {
  if (!Number.isSafeInteger(startTick) || startTick < 0 || !Number.isSafeInteger(endTick) || endTick <= startTick)
    throw new Error('Select an increasing range in whole MIDI ticks')
  const performance = midiSourcePattern(importMidiSource(bytes))
  if (performance.timing.kind !== 'ppq') throw new Error('Audition needs a musical tick clock')
  const duration = endTick - startTick
  const entering = new Set(), closing = []
  const byId = new Map(performance.events.map(event => [event.id, event]))
  for (const note of performance.notes) {
    const end = note.start + note.duration
    if (note.start >= endTick || end <= startTick) continue
    if (note.start < startTick) entering.add(note.id)
    if (end >= endTick) closing.push(byId.get(note.off))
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
  for (const event of performance.events) {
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
