import assert from 'node:assert/strict'
import test from 'node:test'
import { readPowerTab } from '../powertab-reader.mjs'
import { powerTabFixture } from './powertab-fixture.mjs'

// A second source for the reader test, independent of the fixture writer.
// Numbers include every object slot, even the nested note. A half note
// on the highest string at fret 3 and a half rest share class ID 7.
function smallLesson() {
  const characters = s => [...new TextEncoder().encode(s)]
  const zero = n => Array(n).fill(0)
  const font = [0, 8, 0, 0, 0, 144, 1, ...zero(9)]
  return Uint8Array.of(
    ...characters('ptab'), 4, 0, 1, 1, 88, ...zero(7),
    1, 0, 255, 255, 1, 0, 7, 0, ...characters('CGuitar'),
    0, 1, 71, 25, 104, 64, 0, 0, 0, 0, 2, 0, 25, 6, 64, 59, 55, 50, 45, 40,
    ...zero(12), // six lists before the system
    1, 0, 255, 255, 1, 0, 8, 0, ...characters('CSection'),
    ...zero(16), 0, 20, 0, 0, 0,
    0, 0, 0, 0, 128, 1, 26, 4, 127, 0, ...zero(6),
    1, 0, 255, 255, 1, 0, 6, 0, ...characters('CStaff'),
    6, 0, 0, 0, 0,
    2, 0, 255, 255, 1, 0, 9, 0, ...characters('CPosition'),
    1, 0, 0, 0, 0, 0, 2, 0,
    1, 0, 255, 255, 1, 0, 9, 0, ...characters('CLineData'),
    3, 0, 0, 0,
    7, 128, 9, 0, 0, 4, 0, 0, 2, 0, 0, 0,
    ...zero(4), ...zero(16), // lower voice, barlines and empty bass
    ...font, ...font, ...font)
}

const upper = part => part.systems[0].staves[0].voices[0]
const change = (bytes, at, ...data) => {
  const result = bytes.slice()
  result.set(data, at)
  return result
}
function refused(bytes) {
  const before = bytes.slice()
  assert.throws(() => readPowerTab(bytes), err => err.constructor === Error && err.message.includes('PowerTab'))
  assert.deepEqual(bytes, before)
}

test('reads a hand-packed lesson from a slice and keeps notation separate from sounding pitch', () => {
  const lesson = smallLesson()
  const buffer = Uint8Array.of(1, 2, 3, ...lesson, 4, 5)
  const doc = readPowerTab(buffer.subarray(3, -2))
  assert.equal(doc.title, 'X')
  assert.equal(doc.kind, 'lesson')
  const [part, bass] = doc.scores
  assert.equal(part.kind, 'guitar')
  assert.equal(bass.kind, 'bass')
  assert.deepEqual(bass.systems, [])
  const [guitar] = part.guitars
  const [attack, silence] = upper(part)
  const [note] = attack.notes
  assert.deepEqual([guitar.program, guitar.volume, guitar.pan, guitar.notationOffset], [25, 104, 64, 12])
  assert.deepEqual([note.string, note.fret, guitar.capo], [0, 3, 2])
  assert.equal(guitar.tuning[note.string] + guitar.capo + note.fret, 69)
  assert.deepEqual([attack.position, attack.duration, silence.position, silence.duration], [1, 2, 9, 2])
  assert.ok(silence.rest)
  assert.deepEqual(buffer.subarray(3, -2), lesson)
})

test('reads each release header and the bass after nested class references in the guitar score', () => {
  for (const [release, expected] of ['audio', 'video', 'bootleg', null].entries()) {
    const bytes = powerTabFixture({ bass: true, release, traditional: release === 2 })
    const doc = readPowerTab(bytes)
    assert.equal(doc.source?.kind ?? null, expected)
    assert.equal(doc.author, release === 2 ? '' : 'Author')
    assert.equal(doc.copyright, 'Copyright')
    assert.equal(doc.notes, 'Memo')
    const [guitar, bass] = doc.scores
    assert.equal(guitar.tempos[0].bpm, 120)
    assert.deepEqual(bass.guitars[0].tuning, [43, 38, 33, 28])
    assert.equal(bass.guitars[0].program, 33)
    assert.equal(bass.systems[0].staves[0].clef, 'bass')
    assert.deepEqual(bass.guitarIns, [{ system: 0, position: 0, staff: 0, mask: 1 }])
    assert.deepEqual(upper(bass), upper(guitar))
  }
})

test('keeps long text, extended list counts, wide class IDs and non-ASCII bytes distinct', () => {
  for (const length of [254, 255, 65534]) {
    const title = 'é'.repeat(length)
    const doc = readPowerTab(powerTabFixture({ title, lesson: true, guitar: false, bass: true,
      wideCounts: true, wideClass: true }))
    assert.equal(doc.title, title)
    assert.equal(doc.subtitle, 'Study')
    assert.ok(doc.warnings.length)
    assert.equal(upper(doc.scores[1])[2].duration, 2)
  }
})

test('retains both voices, a meter and key change, repeat bounds and the start of the next system', () => {
  const first = { type: 0x60, letter: 65, description: 'Study' }
  const bars = [{ position: 12, type: 0x82, key: 0x49, meter: 0x13000000, pulses: 3 }]
  const lower = [{ at: 1, duration: 2, flags: 5 }, { at: 14, duration: 8, flags: 6 }]
  const guitar = { offsetByte: 0x98, systems: [{ first, bars, lower }, { first: { key: 0x29 } }],
    decorations: true, tempos: [0x09800060] }
  const { scores: [part], warnings } = readPowerTab(powerTabFixture({ guitar }))
  assert.ok(warnings.length)
  assert.equal(part.tempos[0].bpm, 144)
  assert.equal(part.guitars[0].notationOffset, -12)
  const [a, b] = part.systems
  assert.deepEqual(a.bars.map(m => [m.position, m.numerator, m.denominator, m.keySignature, m.minor,
    m.repeatStart, m.repeatCount]), [[0, 4, 4, 0, false, true, 2], [12, 3, 8, -2, true, false, 0]])
  assert.deepEqual(a.bars[0].section, { letter: 'A', description: 'Study' })
  assert.equal(b.bars[0].keySignature, 0)
  assert.deepEqual(a.staves[0].voices[1].map(p => p.dots), [1, 2])
})

test('carries the first tuplet ratio through its group and distinguishes flags from slide and bend fields', () => {
  const upper = [
    { at: 1, duration: 8, group: 17, flags: 0x202200, notes: [
      { packed: 1, flags: 8, effects: [0x64000102] }, { packed: 0x23, flags: 0x82 }] },
    { at: 4, duration: 8, flags: 0x400000, notes: [{ packed: 3, flags: 16, effects: [0x65010240] }] },
    { at: 7, duration: 8, flags: 0x880000, notes: [{ packed: 1, flags: 0x40 }] },
    { at: 9, duration: 2, flags: 1, notes: [{ packed: 1, flags: 1 }] },
  ]
  const doc = readPowerTab(powerTabFixture({ guitar: { systems: [{ upper, end: 0x83 }] } }))
  const system = doc.scores[0].systems[0]
  const [beats] = system.staves[0].voices
  assert.equal(system.bars[0].repeatCount, 3)
  assert.deepEqual(beats.map(b => b.tuplet), [
    ...['start', 'middle', 'end'].map(group => ({ group, actual: 3, normal: 2 })), null])
  assert.ok(beats[0].staccato && beats[0].palmMute && beats[2].letRing)
  const [first, second] = beats[0].notes
  assert.ok(first.hammer && second.ghost && second.dead)
  assert.deepEqual(first.slide, { into: 0, out: 1, steps: 2 })
  assert.deepEqual([second.string, second.fret], [1, 3])
  assert.ok(beats[1].notes[0].pullOff && beats[2].notes[0].harmonic && beats[3].notes[0].tie)
  assert.deepEqual(beats[1].notes[0].bend, { type: 0, pitch: 4, release: 0, duration: 2, start: 0, end: 1 })
})

test('refuses every truncated prefix, trailing bytes, false versions and impossible sizes without touching input', () => {
  const bytes = powerTabFixture({ bass: true })
  for (let end = 0; end < bytes.length; end++) refused(bytes.subarray(0, end))
  refused(Uint8Array.of(...bytes, 0))
  refused(change(bytes, 0, 0x50))
  refused(change(bytes, 4, 3))
  refused(change(bytes, 6, 8))
  refused(change(bytes, 8, 255, 255, 255, 255, 255, 255, 255))
  refused(change(bytes, 8, 255, 254, 255))
  refused(change(smallLesson(), 16, 255, 255, 255, 255, 255, 255))
})

test('does not treat a null, instance, different class or forward PID as a position', () => {
  const bytes = smallLesson()
  const tag = bytes.findIndex((value, i) => value === 7 && bytes[i + 1] === 128)
  assert.ok(tag > 0)
  for (const pid of [0, 8, 0x8000, 0x8008, 0x8009, 0x8012]) refused(change(bytes, tag, pid, pid >>> 8))
  refused(change(bytes, 20, 2))
  refused(change(bytes, 24, 88))
  refused(change(bytes, tag, 255, 127, 1, 0, 0, 128))
})

test('rejects invalid fingering, timing, references and unsupported notation before returning a score', () => {
  const strike = { at: 0, duration: 1, notes: [{ packed: 0 }] }
  for (const guitar of [{ capo: 13 }, { tuning: [52, 48] }, { program: 128 }, { mask: 2 },
    { tempos: [0x09000001] }, { tempos: [0x11000078] }])
    refused(powerTabFixture({ guitar }))
  for (const system of [{ slash: true }, { first: { type: 0x40 } }, { end: 0x81 },
    { bars: [{ position: 0 }] }, { upper: [strike, strike] }])
    refused(powerTabFixture({ guitar: { systems: [system] } }))
  for (const invalid of [{ duration: 3 }, { flags: 4 }, { flags: 0x400000 }, { flags: 0x200000, group: 17 },
    { notes: [{ packed: 30 }] }, { notes: [{ packed: 0xc0 }] }, { notes: [{ packed: 1 }, { packed: 2 }] },
    { effects: [0x6a000004] }, { notes: [{ packed: 0, effects: [0xff000000] }] }])
    refused(powerTabFixture({ guitar: { systems: [{ upper: [{ ...strike, ...invalid }] }] } }))
})
