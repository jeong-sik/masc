import assert from 'node:assert/strict'
import test from 'node:test'
import { emptySheet, instrumentFor, stringsFor, withStaff } from '../studio-sheet.mjs'
import { withBarsOf } from '../studio-web/bar-takes.mjs'

const note = (id, tick, pitch, duration = 480) => ({ id, tick, pitch, duration, velocity: 90 })
const song = (notes, strings, sections) => {
  const lead = { id: 'lead', name: 'Lead', channel: 0, program: 27, notes }
  const sheet = { ...emptySheet, endTick: 5760, sections }
  return { tracks: [], parts: [lead], sheet: withStaff(sheet, lead, instrumentFor(sheet, lead), new Map(Object.entries(strings))) }
}
const shown = ({ parts: [lead], sheet }) => ({
  notes: lead.notes.toSorted((a, b) => a.tick - b.tick).map(n => [n.id, n.tick, n.pitch]),
  strings: Object.fromEntries([...stringsFor(sheet, lead)].sort()), keys: sheet.sections.map(row => [row.startTick, row.endTick, row.tonic]),
})
const inKey = (tonic, startTick, endTick) => ({ startTick, endTick, tonic, scale: 'major', chord: null })
const bar = { startTick: 1920, endTick: 3840 }

test('another version of bars brings its notes, strings and key, and the bars around stay as they are now', () => {
  const first = song([note('before', 0, 64), note('moved', 2400, 59), note('after', 3840, 67)], { moved: 2, after: 1 }, [inKey('C', 0, 5760)])
  // One note went out of the bar and another came in, on a string of its own. The next bar was changed too.
  const second = song([note('before', 0, 64), note('moved', 1440, 59), note('added', 1920, 62), note('after', 3840, 69)], { moved: 3, added: 3, after: 1 },
    [inKey('C', 0, 1920), inKey('G', 1920, 3840), inKey('C', 3840, 5760)])
  const back = withBarsOf(second, first, bar)
  assert.deepEqual(shown(back), { notes: [['before', 0, 64], ['moved', 2400, 59], ['after', 3840, 69]],
    strings: { moved: 2, after: 1 }, keys: [[0, 5760, 'C']] })
  assert.deepEqual(shown(withBarsOf(back, second, bar)), shown(second))
  assert.equal(withBarsOf(second, second, bar), second)
  assert.equal(withBarsOf(back, first, bar), back)
})

test('a version is refused where it would sound over the same pitch outside of its bars', () => {
  const held = song([note('long', 3360, 60, 960)], {}, []), short = song([note('long', 3360, 60), note('next', 3840, 60)], {}, [])
  assert.throws(() => withBarsOf(short, held, bar), /겹칩니다/)
})
