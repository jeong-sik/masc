// The events of a Cubase MIDI part. After the part's name comes a list head
// like a track's (time domain, the tempo and signature tracks, a count), which
// the caller reads. A list that is not empty then counts the event classes it
// declares: the first part of a project declares the seven MIDI event classes,
// later parts declare none. Each event starts with a status byte:
//   0          an archive object follows: a note kept as an object (MMidiNote)
//              or a Standard MIDI File event (MSmfEvent)
//   0xa0-0xe0  poly pressure, controller, program change, aftertouch or pitch
//              bend: start, channel, two data bytes, five flag bytes, then
//              a count byte and that many tagged attributes (a
//              four-character tag, u16 type, 8 bytes)
//   0x90       a note: the same, then its length, 16 bytes and its release
//              velocity
// Starts and lengths are f64 ticks in the part's own time.
import { UnreadableLayout } from './cubase-archive.mjs'

const noteStatus = 0x90
const otherStatuses = new Set([0xa0, 0xb0, 0xc0, 0xd0, 0xe0])
const flagBytes = 5
const attributeBytes = 4 + 2 + 8
const noteTailBytes = 16 + 1

function unreadable(message) { throw new UnreadableLayout(message) }

function fields(body) {
  const start = body.view.getFloat64(body.take(8))
  const channel = body.u8(), data1 = body.u8(), data2 = body.u8()
  body.take(flagBytes)
  body.take(body.u8() * attributeBytes)
  if (!Number.isFinite(start) || channel > 15) unreadable('Invalid Cubase MIDI event')
  return { start, channel, data1, data2 }
}

function note(body) {
  const { start, channel, data1, data2 } = fields(body)
  const length = body.view.getFloat64(body.take(8))
  body.take(noteTailBytes)
  if (!(length >= 0) || !Number.isFinite(length) || data1 > 127 || data2 > 127) unreadable('Invalid Cubase MIDI note')
  return { start, length, pitch: data1, velocity: data2, channel }
}

// Reads `count` events after the list head. Notes come back sorted by start;
// other events are only counted.
export function midiPartEvents(body, count, next) {
  const notes = [], objects = new Set()
  let otherEvents = 0
  if (count) {
    for (let classes = body.u8(); classes; classes--) {
      const declared = next(body)
      if (declared.body.pos !== declared.body.end) unreadable('Unknown Cubase MIDI event class')
    }
  }
  for (let i = 0; i < count; i++) {
    const status = body.u8()
    if (status === 0) {
      const object = next(body)
      if (objects.has(object.at)) unreadable('Repeated Cubase MIDI event')
      objects.add(object.at)
      if (object.name === 'MMidiNote') {
        notes.push(note(object.body))
        if (object.body.pos !== object.body.end) unreadable('Unknown Cubase MIDI note')
      } else if (object.name === 'MSmfEvent') otherEvents++
      else unreadable('Unknown Cubase MIDI event')
    } else if (status === noteStatus) notes.push(note(body))
    else if (otherStatuses.has(status)) {
      fields(body)
      otherEvents++
    } else unreadable('Unknown Cubase MIDI event')
  }
  if (body.pos !== body.end) unreadable('Unread Cubase MIDI data')
  notes.sort((a, b) => a.start - b.start)
  return { notes, otherEvents }
}

// Cubase names middle C (MIDI 60) C3.
const pitchNames = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B']
export const noteName = pitch => pitchNames[pitch % 12] + (Math.floor(pitch / 12) - 2)

// The lowest and highest pitch among notes, or null without notes.
export function pitchRange(notes) {
  if (!notes?.length) return null
  let low = 127, high = 0
  for (const n of notes) {
    if (n.pitch < low) low = n.pitch
    if (n.pitch > high) high = n.pitch
  }
  return { low, high }
}
