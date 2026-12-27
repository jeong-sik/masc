import assert from 'node:assert/strict'
import test from 'node:test'
import * as alphaTab from '@coderline/alphatab'
import { exportMidiSource, importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { defaultInterpretation, interpretation } from '../score-interpretation.mjs'
import { scorePerformance } from '../score-performance.mjs'
import { readScore } from '../score-reader.mjs'

const row = changes => ({ track: 0, ...defaultInterpretation, ...changes })
const single = { staff: 0, bar: 0, voice: 0, beat: 0, note: 0, duration: 100, offset: 0, db: 0 }
const span = note => [note.start, note.start + note.duration]
const byTime = (a, b) => a.start - b.start || a.pitch - b.pitch
const perform = (written, tracks, notes = []) => scorePerformance(alphaTab, written,
  { expression: { notes, tracks, drums: [] } })

function play(written, change, notes) {
  const { midi, bars } = perform(written, change ? [row(change)] : [], notes)
  const bytes = exportMidiSource(midi)
  const heard = midiSourcePattern(importMidiSource(bytes))
  assert.deepEqual(heard.diagnostics, [])
  return { bytes, bars, notes: heard.notes.toSorted(byTime) }
}

test('written meter places accents through a pickup and meter changes, independently of tempo', () => {
  const written = readScore(String.raw`\track "Pulse" \ac :4 0.1 | \ts 4 4 :4 0.1 0.1 0.1 0.1 |
    \ts 6 8 \tempo 75 :8 0.1 0.1 0.1 0.1 0.1 0.1 |
    \ts 3 4 :4 0.1 0.1 0.1 | \ts 5 8 :8 0.1 0.1 0.1 0.1 0.1`)
  const plain = play(written)
  const played = play(written, { accent: 2 })
  const [, four, six, three, five] = plain.bars
  const strong = [four.tick, four.tick + 1920, six.tick, six.tick + 1440, three.tick, five.tick]
  assert.equal(four.tick, 960)
  assert.deepEqual(played.bars, plain.bars)
  assert.deepEqual(played.notes.map(span), plain.notes.map(span))
  assert.deepEqual(played.notes.map(n => n.velocity), plain.notes.map(n =>
    strong.includes(n.start) ? Math.min(127, Math.round(n.velocity * 10 ** 0.1)) : n.velocity))
  assert.deepEqual(play(written).bytes, plain.bytes)
})

test('manual accents, ghost notes, free time and other tracks keep their original attacks', () => {
  const marked = readScore(':4 0.1{ac} 0.1 0.1{g} 0.1')
  assert.deepEqual(play(marked, { accent: 12 }).bytes, play(marked).bytes)
  const free = readScore(':4 0.1 0.1 0.1 0.1')
  free.score.masterBars[0].isFreeTime = true
  assert.deepEqual(play(free, { accent: 12 }).bytes, play(free).bytes)
  const written = readScore(String.raw`\track "A" :4 0.1 0.2 0.3 0.4 \track "B" :4 0.1 0.2 0.3 0.4`)
  const plain = play(written)
  const after = play(written, { accent: 12, ring: true })
  const track = (played, id) => played.notes.filter(n => n.track === id).map(n => [...span(n), n.velocity])
  assert.deepEqual(track(after, 1), track(plain, 1))
  assert.deepEqual(track(after, 0)[0], [0, 3840, 127])
})

test('palm mute scales the actual tempo-dependent gate while individual note settings take priority', () => {
  const written = readScore(String.raw`\tempo 90 \track "Muted" :4 0.1{pm} 0.2{pm} 0.3{st} 0.4{pm} |
    \tempo 150 :4 0.1{pm} 0.2 0.3 0.4`)
  const notes = [{ ...single, duration: 200, offset: 15, db: -6 }]
  const before = play(written, undefined, notes)
  const after = play(written, { palm: 150, accent: 12, ring: true }, notes)
  assert.notEqual(before.notes[1].duration, before.notes[4].duration)
  for (const i of [1, 3, 4])
    assert.equal(after.notes[i].duration, Math.round(before.notes[i].duration * 1.5))
  assert.deepEqual(span(after.notes[0]), span(before.notes[0]))
  assert.equal(after.notes[0].velocity, before.notes[0].velocity)
  assert.deepEqual(span(after.notes[2]), span(before.notes[2]))
})

test('automatic strumming follows sounding pitch even when string order crosses and clamps short chords', () => {
  const written = readScore(':4 (0.1 8.2 0.3) r r r')
  const heard = brush => play(written, { brush }).notes.map(n => [n.pitch, ...span(n)])
  assert.deepEqual(heard(120), [[55, 0, 960], [64, 60, 960], [67, 120, 960]])
  assert.deepEqual(heard(-120), [[67, 0, 960], [64, 60, 960], [55, 120, 960]])
  assert.deepEqual(heard(0), [[55, 0, 960], [64, 0, 960], [67, 0, 960]])
  const quick = readScore(':64 (0.1 0.3) r')
  assert.deepEqual(play(quick, { brush: 240 }).notes.map(span), [[0, 60], [50, 60]])
})

test('a written brush, bend or individual attack keeps its whole chord in the original order', () => {
  for (const input of [':4 (0.1 0.3){bd 45} r r r', ':4 (0.1{b (0 4)} 0.3) r r r']) {
    const written = readScore(input)
    assert.deepEqual(play(written, { brush: -180 }).bytes, play(written).bytes)
  }
  const written = readScore(':4 (0.1 0.2 0.3) r r r')
  const notes = [{ ...single, offset: 15 }]
  assert.deepEqual(play(written, { brush: -180 }, notes).bytes, play(written, undefined, notes).bytes)
})

test('ringing stops at an actual retimed reattack on every visit and carries across the repeat boundary', () => {
  const written = readScore(String.raw`\ro :4 0.1 0.2 0.1 0.3 | \rc 2 :4 0.4 0.3 0.2 0.5`)
  const notes = [{ ...single, beat: 2, offset: -120, duration: 200 }]
  const take = play(written, { ring: true }, notes)
  const lane = pitch => take.notes.filter(n => n.pitch === pitch).map(span)
  assert.deepEqual(take.bars.map(b => b.index), [0, 1, 0, 1])
  assert.deepEqual(lane(64), [[0, 1800], [1800, 3720], [7680, 9480], [9480, 11400]])
  assert.deepEqual(lane(59), [[960, 5760], [5760, 8640], [8640, 13440], [13440, 15360]])
})

test('a new strum stops a ringing string at the delayed attack, then a rest releases the chord', () => {
  const written = readScore(':4 0.1 0.2 (5.1 0.3) r')
  const after = play(written, { brush: 120, ring: true })
  assert.deepEqual(after.notes.map(span), [[0, 2040], [960, 2880], [1920, 2880], [2040, 2880]])
})

test('string resonance preserves a unison, key resonance and unfretted instruments release it', () => {
  const written = readScore(':4 0.1 0.3 5.2 r')
  const strings = play(written, { ring: true })
  assert.deepEqual(strings.notes.map(span), [[0, 2880], [960, 2880], [1920, 2880]])
  assert.notEqual(strings.notes[0].channel, strings.notes[2].channel)
  const piano = readScore(String.raw`\track "Keys" \staff{score} \tuning piano \instrument acousticgrandpiano :4 c4 e4 c4 r`)
  const damped = [[0, 1920], [960, 2880], [1920, 2880]]
  assert.deepEqual(play(written, { ring: true, mode: 'key' }).notes.map(span), damped)
  assert.deepEqual(play(piano, { ring: true, mode: 'string' }).notes.map(span), damped)
})

test('a rest affects its own voice but touching a string in another voice damps it', () => {
  const written = readScore(String.raw`\voice :4 0.1 0.2 0.3 0.4 \voice :4 0.5 r 5.1 r`)
  const { notes } = play(written, { ring: true })
  const played = pitch => span(notes.find(n => n.pitch === pitch))
  assert.deepEqual(played(64), [0, 1920])
  assert.deepEqual(played(59), [960, 3840])
  assert.deepEqual(played(45), [0, 960])
})

test('simultaneous unisons share the next cutoff without reacting to a second staff', () => {
  const written = readScore(String.raw`\track "Twin" {instrument 25}
    \staff {score tabs} \tuning (E4 B3 G3 D3 A2 E2) :4 (0.1 5.2) 0.3 0.4 0.5 |
    \staff {score tabs} \tuning (E4 B3 G3 D3 A2 E2) :4 r 0.1 r r |`)
  assert.equal(written.score.tracks[0].staves.length, 2)
  const { notes } = play(written, { ring: true, mode: 'key' })
  assert.deepEqual(notes.filter(n => n.pitch === 64).map(span), [[0, 3840], [0, 3840], [960, 1920]])
})

test('deadened strings stop resonating at a dead slap even when it emits synthetic notes', () => {
  const written = readScore(':4 1.1 1.2 x.3{ds} r')
  const { notes } = play(written, { ring: true })
  assert.deepEqual(notes.filter(n => n.start < 1920).map(span), [[0, 1920], [960, 1920]])
})

test('ringing does not extend short, connected, bent or ornamented sounds', () => {
  for (const beginning of [':4 5.3{st}', ':4 5.3{pm}', ':4 5.3{b (0 4)}', ':4 5.3{v}', ':4 5.3{turn}',
    ':4 5.3{tp 16}', ':4 5.3{tr 7 16}', ':4 3.3{gr} 5.3', ':8 5.3 5.3{t}', ':8 5.3{sl} 7.3']) {
    const written = readScore(beginning + ' :4 0.2 0.2 r')
    assert.deepEqual(play(written, { ring: true }).bytes, play(written).bytes, beginning)
  }
})

test('track interpretation rejects malformed values, unavailable tracks and duplicate settings before rendering', () => {
  const written = readScore(':4 0.1 0.2 0.3 r')
  assert.deepEqual(play(written, defaultInterpretation).bytes, play(written).bytes)
  const changed = { accent: 12, palm: 25, brush: -240, mode: 'key', ring: true }
  assert.deepEqual(interpretation(row(changed)), changed)
  for (const error of [{ accent: -1 }, { accent: 13 }, { palm: 24 }, { palm: 201 }, { palm: 80.5 },
    { brush: -241 }, { brush: 241 }, { brush: NaN }, { mode: 'unknown' }, { ring: 'false' }, { track: 1 }])
    assert.throws(() => perform(written, [row(error)]))
  assert.throws(() => perform(written, [row({}), row({ accent: 1 })]))
  const drums = readScore(String.raw`\instrument percussion :4 38 r r r`)
  assert.throws(() => perform(drums, [row(changed)]))
})
