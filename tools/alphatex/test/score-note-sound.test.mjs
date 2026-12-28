import assert from 'node:assert/strict'
import test from 'node:test'
import * as alphaTab from '@coderline/alphatab'
import { exportMidiSource, importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { noteWheel, soundNotes, wheelCenter } from '../score-note-sound.mjs'
import { scorePerformance } from '../score-performance.mjs'
import { readScore } from '../score-reader.mjs'

const at = { staff: 0, bar: 0, voice: 0, beat: 0, note: 0, duration: 100, offset: 0, db: 0 }
const beats = ({ score }) => score.tracks[0].staves[0].bars[0].voices[0].beats
const timing = note => [note.start, note.start + note.duration]
const wheel = events => events.filter(e => e.kind === 'channel' && (e.bytes[0] & 0xf0) === 0xe0)
  .map(e => [e.tick, e.bytes[1] + 128 * e.bytes[2]])

const perform = (written, notes = [], extra = {}) =>
  scorePerformance(alphaTab, written, { expression: { notes, drums: [] }, ...extra })

function play(written, notes, extra) {
  const { midi, bars } = perform(written, notes, extra)
  const bytes = exportMidiSource(midi)
  const heard = midiSourcePattern(importMidiSource(bytes))
  assert.deepEqual(heard.diagnostics, [])
  return { ...heard, bars, bytes, notes: heard.notes.toSorted((a, b) => a.start - b.start) }
}

test('each repeat gets its own attack, release and complete pitch curve without changing the score', () => {
  const written = readScore(String.raw`\tempo 90 \track "Lead" \ro :4 r 5.3{b (0 4)} r r | \rc 2 r.1`)
  const timingOf = () => beats(written).map(b => [b.duration, b.displayStart, b.displayDuration,
    b.playbackStart, b.playbackDuration, b.dynamics])
  const notation = timingOf()
  const plain = play(written)
  const edited = play(written, [{ ...at, beat: 1, offset: 120, duration: 200, db: -6 }])
  assert.deepEqual(plain.bars.map(b => b.index), [0, 1, 0, 1])
  assert.deepEqual(edited.bars, plain.bars)
  assert.deepEqual(timingOf(), notation)
  assert.deepEqual(edited.notes.map(timing), [[1080, 3000], [8760, 10680]])
  assert.deepEqual(edited.notes.map(n => n.velocity), plain.notes.map(n => Math.round(n.velocity * 10 ** -0.3)))
  const bends = wheel(plain.events)
  assert.ok(bends.some(([, value]) => value > wheelCenter))
  assert.deepEqual(wheel(edited.events), bends.map(([tick, value]) => {
    const anchor = plain.notes.findLast(n => n.start <= tick).start
    return [anchor + 120 + 2 * (tick - anchor), value]
  }))
  const conductor = result => result.events.filter(e => e.kind === 'meta' && [0x51, 0x58].includes(e.type))
    .map(e => [e.tick, e.type, e.data])
  assert.deepEqual(conductor(edited), conductor(plain))
  assert.deepEqual(play(written).bytes, plain.bytes)
})

test('a shared bent chord separates into two pitch wheels when only one string moves', () => {
  const written = readScore(':1 (7.2{b (0 4)} 7.3{b (0 4)})')
  const before = play(written)
  const curve = wheel(before.events)
  assert.ok(curve.some(([, value]) => value > wheelCenter))
  assert.equal(before.notes[0].channel, before.notes[1].channel)
  const after = play(written, [{ ...at, duration: 50, offset: 300 }])
  const [held, moved] = after.notes
  assert.notEqual(held.channel, moved.channel)
  const curveOf = note => wheel(after.events.filter(e => e.kind === 'channel' && (e.bytes[0] & 15) === note.channel))
  assert.deepEqual(curveOf(held), curve)
  assert.deepEqual(curveOf(moved), curve.map(([tick, value]) => [300 + Math.round(tick / 2), value]))
})

test('a late unison keeps a separate release and the correct TAB position after the attacks swap', () => {
  const written = readScore(':4 5.2 0.1 r r')
  const plain = play(written)
  const tab = []
  const edited = play(written, [
    { ...at, offset: 960, duration: 125, db: 15 },
    { ...at, beat: 1, offset: -480, db: -15 },
  ], { onTabAttack: ({ tick, pitch, channel }, { fret }) => tab.push([tick, pitch, channel, fret]) })
  const [first, second] = edited.notes
  assert.deepEqual(edited.notes.map(timing), [[480, 1440], [960, 2160]])
  assert.notEqual(first.channel, second.channel)
  assert.equal(first.velocity, Math.round(plain.notes[1].velocity * 10 ** -0.75))
  assert.equal(second.velocity, 127)
  assert.deepEqual(tab, [[480, 64, first.channel, 0], [960, 64, second.channel, 5]])
})

for (const effect of ['tr 7 16', 'tp 16', 'turn']) {
  test(effect + ' stretches all strikes together, rounds shared boundaries once and restarts on repeats', () => {
    const written = readScore(String.raw`\ro :2 5.3{${effect}} r | \rc 2 r.1`)
    const before = play(written)
    const after = play(written, [{ ...at, offset: 90, duration: 137, db: -3 }])
    assert.ok(before.notes.length >= 4)
    assert.deepEqual(after.notes.map(n => n.pitch), before.notes.map(n => n.pitch))
    assert.deepEqual(after.notes.map(n => n.velocity), before.notes.map(n => Math.round(n.velocity * 10 ** -0.15)))
    for (const { tick } of before.bars.filter(b => b.index === 0)) {
      const hits = ({ notes }) => notes.filter(n => n.start >= tick && n.start < tick + 3840)
      const start = tick + 90
      assert.deepEqual(hits(after).map(timing), hits(before).map(n =>
        timing(n).map(t => start + Math.round((t - tick) * 137 / 100))))
      const group = hits(after)
      assert.equal(group[0].start, start)
      for (let i = 1; i < group.length; i++)
        assert.equal(group[i].start, group[i - 1].start + group[i - 1].duration)
    }
  })
}

test('rasgueado strokes on interleaved strings keep the first attack of each string as their anchor', () => {
  const written = readScore(':2 (5.3 0.1){rasg ii} r')
  const note = beats(written)[0].notes.findIndex(n => n.fret === 0)
  const before = play(written)
  const after = play(written, [{ ...at, note, duration: 200, offset: 120 }])
  const strokes = (p, key) => p.notes.filter(n => n.pitch === key).map(timing)
  const moved = strokes(before, 64)
  assert.equal(moved.length, 2)
  const anchor = moved[0][0]
  assert.ok(anchor > 0)
  assert.deepEqual(strokes(after, 64), moved.map(pair => pair.map(t => anchor + 120 + 2 * (t - anchor))))
  assert.deepEqual(strokes(after, 60), strokes(before, 60))
})

for (const kind of ['gr', 'gr ob']) {
  test(kind + ' uses the actual main attack on every pass, including multiple grace notes', () => {
    const written = readScore(String.raw`\ro :4 r 3.3{${kind}} 4.3{${kind}} 5.3 r r | \rc 2 r.1`)
    const plain = play(written)
    const edited = play(written, [{ ...at, beat: 3, duration: 200, offset: -60, db: -6 }])
    assert.equal(plain.notes.length, 6)
    for (const i of [0, 3]) {
      const anchor = plain.notes[i + 2].start
      const group = plain.notes.slice(i, i + 3)
      assert.deepEqual(edited.notes.slice(i, i + 3).map(timing), group.map(n =>
        timing(n).map(t => anchor - 60 + 2 * (t - anchor))))
      assert.deepEqual(edited.notes.slice(i, i + 3).map(n => n.velocity),
        group.map(n => Math.round(n.velocity * 10 ** -0.3)))
    }
  })
}

test('a grace before a chord follows only its own string', () => {
  const written = readScore(':4 r 3.3{gr} (5.3 0.1) r r')
  const note = beats(written)[2].notes.findIndex(n => n.fret === 5)
  const plain = play(written)
  const edited = play(written, [{ ...at, beat: 2, note, offset: 120 }])
  assert.deepEqual(edited.notes.map(n => [n.pitch, n.start]), [
    [58, plain.notes[0].start + 120], [64, 960], [60, 1080],
  ].sort((a, b) => a[1] - b[1]))
})

test('a grace with no matching string follows a common chord edit and refuses an ambiguous one', () => {
  const written = readScore(':4 r 3.4{gr} (5.3 0.1) r r')
  const row = { ...at, beat: 2, offset: 90 }
  const plain = play(written)
  assert.throws(() => perform(written, [row]))
  const changed = play(written, [row, { ...row, note: 1 }])
  assert.deepEqual(changed.notes.map(timing), plain.notes.map(n => timing(n).map(t => t + 90)))
})

test('a tie or a legato slide keeps a single attack while its full release moves', () => {
  for (const input of [':4 5.3 5.3{t} r r', ':4 5.3{sl} 7.3 r r']) {
    const written = readScore(input)
    const before = play(written)
    const after = play(written, [{ ...at, duration: 150, offset: 60 }])
    assert.deepEqual(before.notes.map(timing), [[0, 1920]])
    assert.deepEqual(after.notes.map(timing), [[60, 2940]])
    assert.deepEqual(wheel(after.events), wheel(before.events).map(([tick, value]) =>
      [60 + Math.round(1.5 * tick), value]))
  }
})

test('a long release extends the MIDI file without changing another track or adding a written bar', () => {
  const written = readScore(String.raw`\track "A" :1 5.3 \track "B" :1 5.3`)
  const row = { ...at, staff: 1, duration: 1200, offset: 960 }
  const both = play(written, [row])
  assert.deepEqual(both.notes.map(timing), [[0, 3840], [960, 47040]])
  assert.equal(both.ticks, 47040)
  assert.deepEqual(both.bars, [{ tick: 0, end: 3840, index: 0 }])
  assert.deepEqual(play(written, [row], { tracks: [0] }).notes.map(timing), [[0, 3840]])
  assert.deepEqual(play(written, [row], { tracks: [1] }).notes.map(timing), [[960, 47040]])
})

test('rejects a pre-roll before zero, a separate grace or arpeggio edit and malformed settings', () => {
  const written = readScore(':4 3.3{gr} 5.3 r r r')
  const original = play(written)
  assert.throws(() => perform(written, [{ ...at, db: 1 }]))
  assert.throws(() => perform(written, [{ ...at, beat: 1, offset: -1 }]))
  assert.deepEqual(play(written).bytes, original.bytes)
  const arpeggio = readScore(':4 (5.3 0.1){au 80} r r r')
  assert.throws(() => perform(arpeggio, [{ ...at, db: 1 }]))
  const plain = readScore(':4 5.3 r r r')
  assert.throws(() => perform(plain, [at, { ...at, db: 1 }]))
  for (const change of [{ offset: -1 }, { offset: 961 }, { offset: 0.25 }, { db: -16 }, { db: 16 },
    { duration: 24 }, { duration: 1201 }, { duration: NaN }, { beat: 1 }])
    assert.throws(() => perform(plain, [{ ...at, ...change }]))
})

test('collapsed bend samples use the last value at each tick and retain immutable inputs', () => {
  const source = { beat: {} }
  const steps = [[100, wheelCenter], [101, 8260], [102, 8999], [103, 9230], [110, wheelCenter], [112, 8620]]
  const original = Object.freeze({ on: 100, off: 112, source, strike: {}, velocity: 1, wheel: noteWheel(steps) })
  const notes = Object.freeze([original])
  const before = structuredClone(notes)
  const [after] = soundNotes(notes, new Map([[source, { duration: 25, offset: 5, db: -15 }]]))
  assert.deepEqual(notes, before)
  assert.deepEqual([after.on, after.off, after.velocity], [105, 108, 1])
  assert.deepEqual(after.wheel, noteWheel([[105, 8260], [106, 9230], [108, 8620]]))
})
