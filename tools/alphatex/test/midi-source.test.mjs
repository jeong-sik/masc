import test from 'node:test'
import assert from 'node:assert/strict'
import JZZ from 'jzz'
import midiFiles from 'jzz-midi-smf'
import { describePerformance } from '../studio-performance.mjs'
import { importMidiSource, exportMidiSource, midiSourcePattern, midiSourceInfo, midiSourceFromTracks, editMidiSourceNote, editMidiSourceNotes } from '../midi-source.mjs'
midiFiles(JZZ)
test('a missing channel byte cannot become a zero on export or device playback', () => {
  const from = bytes => midiSourceFromTracks([[
    { tick: 0, kind: 'channel', bytes },
    { tick: 1, kind: 'meta', type: 0x2f, data: [] },
  ]], { ppq: 480 })
  const missingNote = [0x90, 0, 96]
  delete missingNote[1]
  const missingStatus = Array(3)
  missingStatus[1] = 60
  missingStatus[2] = 96
  for (const message of [missingNote, missingStatus]) assert.throws(() => from(message), /MIDI byte/)
  assert.deepEqual(midiSourcePattern(from([0xc1, 0])).events.find(e => e.kind === 'channel').bytes, [0xc1, 0])
})

const chunk = (type, data, little = false) => {
  const header = Buffer.alloc(8); header.write(type)
  if (little) header.writeUInt32LE(data.length, 4); else header.writeUInt32BE(data.length, 4)
  return Buffer.concat([header, data])
}
const smf = (tracks, { format = 1, division = 480, extra = [] } = {}) => {
  const header = Buffer.alloc(6);header.writeUInt16BE(format);header.writeUInt16BE(tracks.length,2);header.writeUInt16BE(division,4)
  return Buffer.concat([chunk('MThd', header), ...extra, ...tracks.map(data => chunk('MTrk', Buffer.from(data)))])
}
const vlq = value => { const bytes = [value & 127];while ((value = Math.floor(value / 128))) bytes.unshift((value & 127) | 128);return bytes }
const end = [0,255,47,0]
// Actual bytes deliberately retain running status, unknown chunks/meta, both
// SysEx forms and expressive messages that the phrase schema cannot represent.
const conductor = [0,255,81,3,7,161,32, 0,255,88,4,4,2,24,8, 0x83,0x60,255,81,3,15,66,64, 0x83,0x60,255,47,0]
const expressive = [0,255,3,4,66,97,115,115, 0,0xb0,0,4, 0,0xc0,33,
  0,0xb0,64,127, 0,0xe0,0,65, 0,0xd0,60, 0,0xa0,60,70,
  0,0xf0,4,0x7e,0x7f,9,0xf7, 0,0xf7,2,0xf8,0xfa,
  0,0x90,60,100, 0,64,90, 0,67,80,
  0x83,0x60,0x90,60,0, 0,64,0, 0,67,0,
  0,255,0x7f,4,0xff,0xfe,0xfd,0xfc, ...end]

test('Studio projects the original channels and ports even after removing the last note of a lane', () => {
  const raw = smf([[0,255,3,4, ...Buffer.from('Keys'), 0,255,33,1,7,
    0,0x93,60,90, 120,60,0, 0,255,33,1,2, 0,0x91,48,70, 0,0x81,48,28, ...end]], { format: 0 })
  const source = importMidiSource(raw)
  const read = () => describePerformance({ kind: 'midi' }, source).tracks
  const [keys, bass] = read()
  assert.deepEqual([keys.name, keys.channel, bass.channel], ['Keys', 3, 1])
  const [first] = keys.notes
  assert.equal(first.port, 7)
  assert.equal(first.duration, 120)
  assert.deepEqual(first.release, { kind: 'note-on-zero' })
  assert.equal(bass.notes[0].duration, 0)
  assert.equal(bass.notes[0].port, 2)
  assert.deepEqual(bass.notes[0].release, { kind: 'note-off', velocity: 28 })
  first.pitch = 99
  assert.equal(read()[0].notes[0].pitch, 60)
  source.changes = [first.id, first.off].map(id => ({ id, removed: true }))
  const after = read()
  assert.deepEqual(after.map(t => [t.channel, t.notes.length]), [[3, 0], [1, 1]])
  assert.deepEqual(after[1], bass)
  source.changes = []
  assert.deepEqual(Buffer.from(exportMidiSource(source)), raw)
  assert.throws(() => describePerformance({ kind: 'midi' }, { ...source, orders: {} }), /Invalid MIDI event orders/)
  const shifted = midiSourcePattern(source, { tickOf: event => event.tick + 12 })
  assert.equal(shifted.notes[0].start, 12)
  assert.equal(read()[0].notes[0].tick, 0)
})

test('fallback track names keep source event bytes and existing names', () => {
  const notes = [0, 0x90, 60, 90, 12, 60, 0, ...end] // running-status note release
  const existing = [0, 0xff, 3, 4, ...Buffer.from('Lead'), ...notes]
  const extra = [chunk('Xtra', Buffer.from('keep'))]
  const source = importMidiSource(smf([notes, existing], { extra }))
  const actual = exportMidiSource(source, { fallbackTrackNames: ['Bass', 'Other'] })
  const labeled = [0, 0xff, 3, 4, ...Buffer.from('Bass'), ...notes]
  assert.deepEqual(Buffer.from(actual), smf([labeled, existing], { extra }))
})

test('import, JSON save/reopen, harmony and note edits retain an expressive performance and opaque data', () => {
  const bytes = smf([conductor, expressive], { extra: [chunk('Xtra', Buffer.from([0,255,7]))] })
  const source = importMidiSource(bytes, { name: 'Performance experiment' })
  assert.deepEqual(Buffer.from(exportMidiSource(source)), bytes)
  const reopened = JSON.parse(JSON.stringify(source))
  const before = midiSourcePattern(reopened)
  assert.equal(before.seconds, 1.5)
  assert.equal(before.notes.length, 3)
  assert.deepEqual(before.notes.map(n => n.durationSeconds), [.5,.5,.5])
  const changed = editMidiSourceNote(reopened, { id: before.notes[0].id, pitch: 62, velocity: 111, start: 240, duration: 480 })
  const output = exportMidiSource(changed), reparsed = importMidiSource(output)
  const after = midiSourcePattern(reparsed)
  assert.equal(after.notes.find(n => n.pitch === 62).durationSeconds, .75)
  assert.equal(after.notes.find(n => n.pitch === 62).velocity, 111)
  const unrelated = performance => performance.events.filter(e => !(e.kind === 'meta' && e.type === 0x2f)).filter(e => e.kind !== 'channel' || ![0x80,0x90].includes(e.bytes[0]&0xf0))
    .map(({id,seconds,...e}) => e)
  assert.deepEqual(unrelated(after), unrelated(before))
  assert.equal(after.events.find(e => e.track===1 && e.kind==='meta' && e.type===0x2f).tick,720)
  assert.ok(Buffer.from(output).includes(Buffer.from('Xtra')))
  assert.deepEqual(midiSourcePattern(source).notes.map(n => n.pitch), [60,64,67])
  const independent = new JZZ.MIDI.SMF(output)
  assert.ok([...independent].filter(t => t.type === 'MTrk').flatMap(t => [...t]).some(e => e[0]===0x90 && e[1]===62 && e[2]===111))
  const bytesAfter = Buffer.from(output)
  assert.ok(bytesAfter.includes(chunk('MTrk', Buffer.from(conductor))))
})

test('format-2 patterns remain independent, SMPTE drop-frame time ignores tempo, and RIFF originals roundtrip', () => {
  const first = [0,0x90,60,100,...vlq(2400),0x80,60,45,...end]
  const second = [0,255,81,3,15,66,64,0,0x90,64,90,...vlq(2400),0x80,64,50,...end]
  const bytes = smf([first,second], { format:2, division:0xe350 }) // -29,80 ticks/frame
  const source = importMidiSource(bytes)
  assert.throws(() => midiSourcePattern(source), /pattern explicitly/)
  const one = midiSourcePattern(source,{pattern:0}), two = midiSourcePattern(source,{pattern:1})
  assert.equal(one.seconds,1.001);assert.equal(two.seconds,1.001)
  assert.deepEqual(one.notes.map(n=>n.pitch),[60]);assert.deepEqual(two.notes.map(n=>n.pitch),[64])
  const body = Buffer.concat([Buffer.from('RMID'), chunk('JUNK',Buffer.from([7,8]),true), chunk('data',bytes,true),...(bytes.length%2?[Buffer.from([0])]:[])])
  const riff = chunk('RIFF',body,true), wrapped = importMidiSource(riff)
  assert.deepEqual(Buffer.from(exportMidiSource(wrapped)),riff)
  const changed = editMidiSourceNote(wrapped,{id:two.notes[0].id,pitch:65,pattern:1})
  const after = importMidiSource(exportMidiSource(changed))
  assert.equal(midiSourcePattern(after,{pattern:1}).notes[0].pitch,65)
  assert.ok(Buffer.from(exportMidiSource(changed)).includes(chunk('JUNK',Buffer.from([7,8]),true)))
  assert.equal(midiSourcePattern(source,{pattern:1}).notes[0].pitch,64)
})

test('cross-track note ownership, note-off velocity and malformed input remain explicit', () => {
  const source = importMidiSource(smf([[0,0x90,60,100,...vlq(480),255,47,0], [...vlq(480),0x80,60,77,...end]]))
  const note = midiSourcePattern(source).notes[0]
  assert.equal(note.track,0);assert.equal(note.off,'1:0')
  const changed = editMidiSourceNote(source,{id:note.id,pitch:61})
  assert.ok(midiSourcePattern(changed).events.some(e => e.kind==='channel' && e.bytes.join() === '128,61,77'))
  const broken = smf([[0,0x90,60,100,0,255,1,0,0,60,0,...end]])
  assert.throws(() => importMidiSource(broken), /running status/)
  assert.throws(() => importMidiSource(smf([[0,0x90,60]])), /Truncated/)
  assert.throws(() => importMidiSource(smf([[...end,0,0x90,60,100]])), /follow/)
  const incomplete = importMidiSource(smf([[0,0x90,60,100,...end]]))
  assert.deepEqual(midiSourcePattern(incomplete).diagnostics,[{kind:'unclosed-note',event:'0:0'}])
  const malformed = structuredClone(source);malformed.changes=[{id:'0:0',tick:0,bytes:[0x90,128,100]}]
  assert.throws(()=>exportMidiSource(malformed),/channel message/)
  assert.deepEqual(Buffer.from(exportMidiSource(source)), Buffer.from(exportMidiSource(JSON.parse(JSON.stringify(source)))))
})

test('editing notes does not cap a large vendor payload or normalize an untouched track', () => {
  const payload=Buffer.alloc(140000,0x40)
  const data=Buffer.concat([Buffer.from([0,0xf0,...vlq(payload.length)]),payload,Buffer.from([0,0xf7,1,0xf7,0,0x90,60,100,1,0x80,60,0,...end])])
  const source=importMidiSource(smf([data],{format:0}))
  const note=midiSourcePattern(source).notes[0]
  const output=exportMidiSource(editMidiSourceNote(source,{id:note.id,pitch:62}))
  const after=midiSourcePattern(importMidiSource(output))
  assert.deepEqual(after.events.find(e=>e.kind==='sysex').data,[...payload])
  assert.equal(after.notes[0].pitch,62)
})

test('a local edit keeps the release on its own track and respects other tracks with orders or a new clock', () => {
  const source = importMidiSource(smf([
    [0, 0x90, 60, 80, 120, 255, 47, 0],
    [72, 0x80, 60, 23, ...end],
    [0, 0xb0, 1, 9, 0, 0xb0, 11, 81, 0, 255, 33, 1, 3, ...end],
    [0, 255, 33, 1, 4, 24, 0xc0, 7, ...end],
  ]))
  const ordered = { ...source, orders: [{ track: 2, tick: 0, events: ['2:1', '2:0', '2:2'] }] }
  const edited = editMidiSourceNote(ordered, { id: '0:0', start: 60, duration: 90, pitch: 63 })
  const bytes = exportMidiSource(edited)
  const played = midiSourcePattern(importMidiSource(bytes))
  assert.deepEqual(played.notes.map(n => [n.track, n.start, n.duration, n.pitch]), [[0, 60, 90, 63]])
  assert.deepEqual(played.events.filter(e => e.track === 1 && e.bytes).map(e => e.bytes), [[0x80, 63, 23]])
  assert.deepEqual(played.events.filter(e => e.track === 2 && e.bytes).map(e => e.bytes[1]), [11, 1])
  const moved = midiSourcePattern(edited, { tickOf: e => e.id === '3:1' ? 190 : e.tick })
  assert.deepEqual(moved.events.filter(e => e.track === 3).map(e => [e.port, e.tick]), [[4, 0], [4, 190], [4, 190]])
  assert.equal(midiSourcePattern(edited).ticks, 150)
  const crossing = [{ track: 2, tick: 0, events: ['2:0', '2:2', '2:1'] }]
  assert.throws(() => exportMidiSource({ ...edited, orders: crossing }), /source port/)
})

test('only the original event ID can address a change, and two inserts cannot share an ID', () => {
  const source = importMidiSource(smf([[0, 0x90, 60, 80, 72, 0x80, 60, 0, ...end]]))
  const patch = { tick: 0, bytes: [0x90, 60, 72] }
  for (const id of ['00:0', '0:0:', '0:0:1', ':0', '0:', 'new:1', 0, null, '1:0', '0:9']) {
    assert.throws(() => exportMidiSource({ ...source, changes: [{ ...patch, id }] }), /Invalid or duplicate/)
  }
  const insert = { ...patch, id: 'new:1', track: 0 }
  assert.throws(() => midiSourcePattern({ ...source, insertions: [insert, insert] }), /Invalid inserted/)
  assert.equal(midiSourcePattern(source).notes[0].velocity, 80)
})

test('note edits retain each original port and refuse implicit rerouting transactionally', () => {
  const source = importMidiSource(smf([[0,255,33,1,1, 0,0x90,60,100, 10,0x80,60,0,
    10,255,33,1,2, 80,255,47,0]]))
  const before = structuredClone(source), note = midiSourcePattern(source).notes[0]
  assert.equal(note.port, 1)
  for (const start of [15, 30]) {
    assert.throws(() => editMidiSourceNote(source, { id: note.id, start }), /source port/)
    assert.deepEqual(source, before)
  }
  const changed = editMidiSourceNote(source, { id: note.id, pitch: 62, velocity: 90 })
  assert.deepEqual(midiSourcePattern(changed).notes.map(n => [n.id,n.off,n.port,n.pitch]), [[note.id,note.off,1,62]])
  const raw = structuredClone(source)
  raw.changes = [{ id: note.id, tick: 30, bytes: [0x90,60,100] }, { id: note.off, tick: 40, bytes: [0x80,60,0] }]
  assert.throws(() => exportMidiSource(raw), /original source port/)
})

test('same-tick cross-track ordering cannot destroy an edited pair while valid zero-length notes survive', () => {
  const source = importMidiSource(smf([[10,0x80,60,77,...end], [0,0x90,60,100,10,255,47,0]]))
  const before = structuredClone(source), note = midiSourcePattern(source).notes[0]
  assert.equal(note.id, '1:0'); assert.equal(note.off, '0:0')
  assert.throws(() => editMidiSourceNotes(source, [{ id: note.id, duration: 0 }]), /note-off pairing/)
  assert.deepEqual(source, before)
  const zero = importMidiSource(smf([[0,0x90,60,100,0,0x80,60,77,...end]], { format: 0 }))
  const paired = midiSourcePattern(zero).notes[0]
  const changed = editMidiSourceNote(zero, { id: paired.id, pitch: 62 })
  assert.deepEqual(midiSourcePattern(changed).notes.map(n => [n.id,n.off,n.duration,n.pitch]), [[paired.id,paired.off,0,62]])
  assert.equal(midiSourcePattern(importMidiSource(exportMidiSource(changed))).notes[0].duration, 0)
})

test('batch edits and inserted notes retain pairing and their active source route', () => {
  const source = importMidiSource(smf([[0,255,33,1,1, 0,0x90,60,100, 10,0x80,60,0,
    10,255,33,1,2, 80,255,47,0]]))
  const original = midiSourcePattern(source).notes[0]
  assert.equal(midiSourceInfo(source).tracks.length, 1)
  const changed = editMidiSourceNotes(source, [{ id: original.id, pitch: 62 },
    { kind: 'insert', track: 0, channel: 0, pitch: 64, velocity: 80, start: 30, duration: 10 }])
  const notes = midiSourcePattern(changed).notes, inserted = notes.find(note => note.pitch === 64)
  assert.deepEqual(notes.map(n => [n.pitch,n.port]), [[62,1],[64,2]])
  const moved = editMidiSourceNote(changed, { id: inserted.id, start: 35 })
  assert.equal(midiSourcePattern(moved).notes.find(n => n.id === inserted.id).port, 2)
  assert.throws(() => editMidiSourceNote(changed, { id: inserted.id, start: 0 }), /source port/)
  assert.throws(() => editMidiSourceNotes(source, [{ kind: 'insert', track: 0, channel: 0,
    pitch: 64, velocity: 80, start: 15, duration: 10 }]), /pairing|source port/)
  const roundtrip = midiSourcePattern(importMidiSource(exportMidiSource(moved)))
  assert.deepEqual(roundtrip.notes.map(n => [n.pitch,n.port,n.start]), [[62,1,0],[64,2,35]])
})

test('imported same-key overlaps retain explicit FIFO diagnostics and reject pairing swaps', () => {
  const source = importMidiSource(smf([[0,0x90,60,100,5,0x90,60,90,5,0x80,60,1,5,0x80,60,2,...end]], { format: 0 }))
  const before = structuredClone(source), performance = midiSourcePattern(source)
  assert.deepEqual(performance.diagnostics, [{ kind: 'overlapping-key', event: '0:1' }])
  const changed = editMidiSourceNotes(source, performance.notes.map(note => ({ id: note.id, pitch: 62 })))
  const after = midiSourcePattern(changed)
  assert.deepEqual(after.notes.map(n => [n.id,n.off,n.start,n.duration]), performance.notes.map(n => [n.id,n.off,n.start,n.duration]))
  assert.deepEqual(after.diagnostics, performance.diagnostics)
  assert.throws(() => editMidiSourceNote(source, { id: performance.notes[0].id, start: 6, duration: 4 }), /pairing/)
  assert.deepEqual(source, before)
})
