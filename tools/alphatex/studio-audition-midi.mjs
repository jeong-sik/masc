import { encodeMidiFile, importMidiSource, midiSourcePattern } from './midi-source.mjs'

// A key that is let go while the pedal is down sounds until the pedal comes up. Its
// release moves there in the listening copy, so each note says how long it sounds.
// Release a sustained copy before a new attack on the same key so the later release
// cannot silence the new one.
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

// A song that begins at a place strikes no key that went down before it. Rebase a
// private listening copy to tick zero so a guitar note crossing the selection can be
// heard.
export function auditionEvents(performance, { startTick, endTick, lastAttackTick = endTick - 1 }, { keepPedal = false } = {}) {
  if (!Number.isSafeInteger(startTick) || startTick < 0 || !Number.isSafeInteger(endTick) || endTick <= startTick)
    throw new Error('Select an increasing range in whole MIDI ticks')
  if (!Number.isSafeInteger(lastAttackTick) || lastAttackTick < startTick || lastAttackTick >= endTick)
    throw new Error('The last attack must be inside the listening range')
  if (performance.timing.kind !== 'ppq') throw new Error('Audition needs a musical tick clock')
  const duration = endTick - startTick, sounding = sustainEvents(performance)
  const wire = keepPedal ? performance.events : sounding
  const entering = new Set(), closing = [], omitted = new Set()
  const byId = new Map(sounding.map(event => [event.id, event]))
  for (const note of performance.notes) {
    // While the matched voices finish, keep the tempo and controllers
    // but exclude both events of any note from the following phrase.
    if (note.start > lastAttackTick && note.start < endTick) {
      omitted.add(note.id)
      omitted.add(note.off)
      continue
    }
    const release = byId.get(note.off)
    // The old key can come up after a new strike at the very same tick.
    // Its attack is outside the clip, so its release must stay out too.
    if (note.start < startTick && release.tick === startTick) omitted.add(note.off)
    if (note.start >= endTick || release.tick <= startTick) continue
    if (note.start < startTick) entering.add(note.id)
    // An external synth hears the actual pedal changes. If the key was
    // already up at entry, play its release there, under the held pedal.
    const offTick = keepPedal ? note.start + note.duration : release.tick
    if (offTick < startTick) entering.add(note.off)
    if (offTick >= endTick) closing.push(release)
  }
  // A dangling attack in an imported SMF still sounds until the end of that
  // performance. Keep the attack when its voice overlaps the selection.
  for (const diagnostic of performance.diagnostics) {
    if (diagnostic.kind === 'unclosed-note') {
      if (performance.ticks <= startTick || byId.get(diagnostic.event).tick > lastAttackTick) omitted.add(diagnostic.event)
      else entering.add(diagnostic.event)
    }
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
      if (omitted.has(event.id)) continue
      const type = event.bytes[0] >> 4
      if (event.tick < startTick && (type === 8 || type === 9) && !entering.has(event.id)) continue
    } else continue // The player takes channel, tempo and meter events.
    // Merge in performance order: a program/bend on another SMF track can
    // precede an entering attack, including several changes at one tick.
    append(event, Math.max(0, event.tick - startTick))
  }
  for (const release of closing) append(release, duration)
  events.push({ tick: duration, kind: 'meta', type: 0x2f, data: [] })
  return events
}

export async function auditionMidi(bytes, range) {
  const performance = midiSourcePattern(importMidiSource(bytes))
  const events = auditionEvents(performance, range)
  return encodeMidiFile({ division: performance.timing.ppq, tracks: [events] })
}
