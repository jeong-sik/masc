import test from 'node:test'
import assert from 'node:assert/strict'
import { fifthsOf, signedKeys, signsFor } from '../studio-web/key-signature.mjs'
import { activeKeys } from '../studio-web/score-numbered.mjs'
import { keyOnward, withKey } from '../studio-web/section-keys.mjs'
import { inAnotherKey } from '../studio-web/score-draft.mjs'
import { scorePage, staffY, turnX, xAt } from '../studio-web/score-layout.mjs'
import { scoreMove, scorePoint } from '../studio-web/score-surface.mjs'
import { scoreFretboard } from '../studio-web/score-fingering.mjs'
import { selectionBar } from '../studio-web/proposal-audition.mjs'
import { printLayout } from '../studio-web/score-print-layout.mjs'
import { midiSourceFromEvents } from '../midi-source.mjs'
import { emptySheet, withSection } from '../studio-sheet.mjs'

const bar = 1920, song = { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] }
const note = (id, tick, pitch, duration = 480) => ({ id, tick, pitch, duration, velocity: 90 })
const section = (from, until, tonic, scale = 'major') => ({ startTick: from * bar, endTick: until * bar, tonic, scale, chord: null })
function page(notes, sections, options = {}) {
  const track = { id: 'solo', channel: 0, program: 0, notes }, fretboard = scoreFretboard(undefined, track)
  const state = { song, track, fretboard, instrument: fretboard.instrument, sections, profile: 'score', step: 240,
    bars: [0, 1, 2].map(index => selectionBar(song, index * bar, 3 * bar)), ...options }
  return { state, layout: scorePage(state, 4000) }
}
const signsOf = (layout, tick) => layout.rows[0].bars.flatMap(bar => bar.columns).find(column => column.tick === tick).heads.map(head => head.sign)

test('a key has the sharps or flats of its major or minor, whichever single notes its scale raises', () => {
  const fifths = (tonic, scale) => fifthsOf({ tonic, scale })
  assert.deepEqual([fifths('C', 'major'), fifths('G', 'major'), fifths('F', 'major'), fifths('E', 'minor'), fifths('C', 'minor')], [0, 1, -1, 1, -3])
  assert.deepEqual([fifths('D', 'dorian'), fifths('A', 'harmonic minor'), fifths('C', 'minor pentatonic')], [0, 0, -3])
  for (const { fifths, ...key } of signedKeys.flat()) assert.equal(fifthsOf(key), fifths, key.label)
})

test('a staff states its key once, and marks only the notes outside it', () => {
  // Two bars in G, then one in C. F sharp belongs to the first key and not to the second.
  const notes = [note('sharp', 0, 66), note('natural', 480, 65), note('again', bar, 66), note('later', 2 * bar, 66)]
  const { layout } = page(notes, [section(0, 2, 'G')])
  const [first, second, third] = layout.rows[0].bars
  assert.deepEqual([first, second, third].map(b => b.keySigns.map(s => s.alter)), [[1], [], [0]])
  assert.equal(second.signature, 0)
  assert.deepEqual([signsOf(layout, 0), signsOf(layout, bar)], [[undefined], [undefined]])
  assert(signsOf(layout, 480)[0])
  assert(signsOf(layout, 2 * bar)[0])
  // TAB says nothing about the key and gives it no room.
  const tab = page(notes, [section(0, 2, 'G')], { profile: 'tab' }).layout.rows[0].bars[0]
  assert.equal(tab.keySpace, 0)
})

test('a line of the staff gives the pitch of the key, for a click and for a drag', () => {
  const { state, layout } = page([note('g', 0, 67)], [section(0, 1, 'G'), section(1, 3, 'F')])
  const row = layout.rows[0], at = (tick, degree) => scorePoint(layout, state.step,
    xAt(row.bars.find(b => tick < b.endTick), tick), staffY(row, degree))
  const g = layout.written(state.track.notes[0]).degree
  assert.equal(at(480, g - 1).pitch % 12, 6)
  assert.equal(at(bar + 480, g - 1).pitch % 12, 5)
  assert.equal(at(bar + 480, g + 2).pitch % 12, 10)
  const start = { ...at(0, g), note: state.track.notes[0], notes: state.track.notes }
  assert.equal(scoreMove(layout, state, start, at(0, g - 1)).pitch, -1)
})

test('a key that begins inside a bar stands there, and counts for the notes and clicks after it', () => {
  // G from the third beat of the first bar, F from the last beat of the last one, under a held note.
  const notes = [note('natural', 0, 65), note('sharp', 960, 66), note('again', bar, 66), note('held', 2 * bar, 67, bar)]
  const { state, layout } = page(notes, [{ ...section(0, 3, 'G'), startTick: 960, endTick: 2 * bar + 1440 }, { ...section(2, 3, 'F'), startTick: 2 * bar + 1440 }])
  const row = layout.rows[0], [first, second, third] = row.bars
  assert.deepEqual([first, second, third].map(b => b.keySigns.length), [0, 0, 0])
  assert.deepEqual(first.turns.map(turn => [turn.tick, turn.signs.map(sign => sign.alter)]), [[960, [1]]])
  assert.deepEqual([signsOf(layout, 0), signsOf(layout, 960), signsOf(layout, bar)], [[undefined], [undefined], [undefined]])
  const x = turnX(first, first.turns[0], 0)
  assert(x > xAt(first, 480) && x < xAt(first, 960))
  // Nothing is left for it to count for, so it stands before the bar line.
  assert.deepEqual(third.turns.map(turn => [turn.tick, turn.signs.map(sign => sign.alter)]), [[3 * bar, [-1]]])
  const on = tick => scorePoint(layout, state.step, xAt(first, tick), staffY(row, layout.written(notes[3]).degree - 1)).pitch % 12
  assert.deepEqual([on(480), on(1200)], [5, 6])
})

test('a staff draws a meter where it changes, not where it is stated again', () => {
  const four = { numerator: 4, denominator: 4 }, meters = [{ tick: 0, ...four }, { tick: bar, ...four }, { tick: 2 * bar, numerator: 3, denominator: 4 }]
  const waltz = { ...song, meters }, bars = [0, 1, 2].map(index => selectionBar(waltz, index * bar, 2 * bar + 1440))
  const { layout } = page([note('a', 0, 60)], [], { song: waltz, bars })
  assert.deepEqual(layout.rows[0].bars.map(({ meterSpace }) => meterSpace > 0), [true, false, true])
})

test('an accidental before a key that begins inside the bar does not count after it', () => {
  const notes = [note('natural', 0, 65), note('held', 480, 65), note('again', 960, 65), note('sharp', 1440, 66)]
  const { layout } = page(notes, [{ ...section(0, 1, 'G'), endTick: 960 }, { ...section(0, 1, 'D'), startTick: 960 }])
  const natural = signsOf(layout, 0)[0], sharp = signsOf(layout, 1440)[0]
  assert(natural && sharp && natural !== sharp)
  assert.deepEqual([signsOf(layout, 480), signsOf(layout, 960)], [[undefined], [natural]])
})

test('a new key keeps the names and chords inside it, and goes on past the end', () => {
  const chorus = { ...section(1, 2, 'C'), label: 'Chorus', chord: 'Am' }
  const sheet = withKey(withSection({ ...emptySheet, endTick: 4 * bar }, chorus, chorus), { startTick: 0, endTick: 4 * bar }, { tonic: 'G', scale: 'major' })
  assert.deepEqual(sheet.sections.map(s => [s.startTick / bar, s.endTick / bar, s.tonic, s.label, s.chord]),
    [[0, 1, 'G', undefined, null], [1, 2, 'G', 'Chorus', 'Am'], [2, 4, 'G', undefined, null]])
  assert.equal(keyOnward(sheet.sections, 4 * bar, 6 * bar).at(-1).endTick, 6 * bar)
  // A section that ends before the song does is over.
  const verse = [section(0, 2, 'D')]
  assert.equal(keyOnward(verse, 4 * bar, 6 * bar), verse)
  const whole = withKey(sheet, { startTick: 0, endTick: bar }, { tonic: 'E', scale: 'minor' })
  assert.deepEqual(withKey(whole, { startTick: 0, endTick: bar }, { tonic: 'G', scale: 'major' }), sheet)
})

test('bars that move away from a key of the MIDI file say their new key', () => {
  const midi = midiSourceFromEvents([{ tick: 0, kind: 'meta', type: 0x59, data: [255, 0] },
    { tick: 2 * bar, kind: 'meta', type: 0x2f, data: [] }], { ppq: 480 })
  const draft = { tracks: [], parts: [{ id: 'a', name: 'A', channel: 0, notes: [note('f', 0, 65)] }], sheet: null }
  const moved = inAnotherKey(draft, { startTick: 0, endTick: bar }, 2, () => true, activeKeys({ ...song, midi }, []))
  assert.deepEqual(moved.sheet.sections, [section(0, 1, 'G')])
  // Nothing is known about the key of a song that names none.
  assert.equal(inAnotherKey(draft, { startTick: 0, endTick: bar }, 2, () => true, activeKeys(song, [])).sheet, null)
})

test('printed staves of one system leave the same room for a key that only one of them shows', () => {
  const lead = { id: 'lead', channel: 0, program: 0, notes: [note('a', 0, 66), note('b', bar, 66)] }
  const drums = { id: 'drums', channel: 9, notes: [note('kick', 0, 36)] }
  const { pages } = printLayout({ tracks: [drums, lead], song: { ...song, sheet: { ...emptySheet, sections: [section(0, 2, 'D')] } }, horizon: 2 * bar },
    { paper: 'A4', orientation: 'landscape', margin: 12, staff: 7, perLine: 4, profile: 'score', scope: 'all' })
  const [kit, staff] = pages[0].map(part => part.page.rows[0].bars)
  assert.deepEqual(staff.map(b => b.keySigns.length), [2, 0])
  assert.deepEqual(kit.map(b => b.left), staff.map(b => b.left))
})
