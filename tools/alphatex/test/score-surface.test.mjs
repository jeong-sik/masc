import test from 'node:test'
import assert from 'node:assert/strict'
import { atTick } from '../studio-web/score-engraving.mjs'
import { degreeOf, fingersFor, fretAt, pitchAt, scorePage, scoreLayout, staffY, stringY, xAt } from '../studio-web/score-layout.mjs'
import { scoreMove, scorePoint } from '../studio-web/score-surface.mjs'
import { scoreFretboard } from '../studio-web/score-fingering.mjs'
import { pageOf, scorePages } from '../studio-web/score-bars.mjs'
import { selectionBar } from '../studio-web/proposal-audition.mjs'

const guitar = { tuning: [64, 59, 55, 50, 45, 40], frets: 24, capo: 0, clef: 'treble8' }
const note = (id, tick, pitch, duration = 480) => ({ id, tick, pitch, duration, velocity: 100 })
function score(notes, input = {}) {
  const song = { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }, { tick: 1920, numerator: 3, denominator: 8 }] }
  const { track = { id: 'solo', channel: 0, program: 27, notes }, strings, ...options } = input
  const sheet = strings && { staves: [{ id: track.id, instrument: guitar, positions: Array.from(strings, ([id, string]) => ({ id, string })) }] }
  const fretboard = scoreFretboard(sheet, track)
  return {
    song, track, instrument: fretboard.instrument, fretboard,
    bars: [0, 1920, 2640].map(tick => selectionBar(song, tick, 3360)),
    profile: 'score-tab', step: 120, ...options,
  }
}

test('a note can keep sounding as the next one takes the only string it can use', () => {
  // E4 would usually be open on string 1, but the later E6 needs that string.
  const low = note('low', 0, 64, 960), high = note('high', 480, 88)
  const fingers = fingersFor([high, low], guitar, new Map())
  assert.deepEqual(fingers.get(low.id), { string: 2, fret: 5 })
  assert.deepEqual(fingers.get(high.id), { string: 1, fret: 24 })
  // With strings 2–6 unavailable at the onset, moving E4 to string 2
  // later would make two notes start on string 2 at the same time.
  const duo = { ...guitar, tuning: [64, 59] }
  const playing = fingersFor([low, note('early', 0, 59), high], duo, new Map())
  assert.equal(playing.get('low').string, 1)
  assert.equal(playing.get('early').string, 2)
  assert.equal(playing.has('high'), false)
})

test('a released string can be reassigned at its earlier attack so the last open string stays playable', () => {
  const notes = [note('first', 0, 45), note('middle', 240, 46), note('last', 480, 40)]
  const fingers = fingersFor(notes.toReversed(), guitar, new Map())
  assert.deepEqual(notes.map(n => fingers.get(n.id)), [
    { string: 6, fret: 5 }, { string: 5, fret: 1 }, { string: 6, fret: 0 },
  ])
  const fixed = fingersFor(notes, guitar, new Map([['first', 5]]))
  assert.deepEqual(fixed.get('first'), { string: 5, fret: 0 })
  assert.deepEqual(fixed.get('middle'), { string: 6, fret: 6 })
  assert.equal(fixed.has('last'), false)
})

test('automatic positions fit every playable combination of four overlapping notes on a short neck', () => {
  const instrument = { ...guitar, tuning: [50, 45, 40], frets: 6, capo: 1 }
  const pitches = [41, 46, 47, 51, 55]
  const possible = (notes, ends) => {
    if (!notes.length) return true
    const [head, ...rest] = notes
    return instrument.tuning.some((open, i) => ends[i] <= head.tick &&
      head.pitch >= open + instrument.capo && head.pitch <= open + instrument.frets &&
      possible(rest, ends.with(i, head.tick + head.duration)))
  }
  for (const a of pitches) for (const b of pitches) for (const c of pitches) for (const d of pitches) {
    const notes = [note('a', 0, a, 480), note('b', 120, b, 480), note('c', 240, c, 600), note('d', 480, d)]
    const fingers = fingersFor(notes, instrument, new Map())
    assert.equal(fingers.size === notes.length, possible(notes, [0, 0, 0]))
    const ends = new Map()
    for (const n of notes) {
      const f = fingers.get(n.id)
      if (!f) continue
      assert.ok((ends.get(f.string) ?? 0) <= n.tick)
      assert.equal(instrument.tuning[f.string - 1] + instrument.capo + f.fret, n.pitch)
      ends.set(f.string, n.tick + n.duration)
    }
  }
})

test('page turns, zoom and the fretboard share positions until the track, pins or tuning change', t => {
  const barTicks = 1920, count = 120, perPage = 12
  const notes = Array.from({ length: count }, (_, i) => [45, 46, 40].map((pitch, j) =>
    note(i + '-' + j, i * barTicks + j * 240, pitch))).flat()
  const track = { id: 'lead', channel: 0, program: 27, notes }
  const song = { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] }
  const pages = Array.from({ length: count / perPage }, (_, i) => pageOf(song, i * perPage * barTicks, count * barTicks, perPage))
  const layout = (bars, fretboard, width) =>
    scorePage({ song, track, bars, profile: 'score-tab', instrument: fretboard.instrument, fretboard }, width)
  const separate = pages.map(bars => layout(bars, scoreFretboard(undefined, track), 1400).fingers)
  let board = scoreFretboard(undefined, track)
  const shared = pages.map((bars, index) => {
    board = scoreFretboard(undefined, track, board)
    const { fingers } = layout(bars, board, index % 2 ? 700 : 1400)
    assert.equal(fingers, board.positions())
    assert.deepEqual(fingers, separate[index])
    assert.equal(fingers.size, notes.length)
    return fingers
  })
  t.diagnostic('Distinct fingering maps for ' + notes.length + ' notes over ' + pages.length + ' pages, fresh ' +
    new Set(separate).size + ', shared ' + new Set(shared).size)
  assert.equal(new Set(shared).size, 1)
  const edited = { ...track, notes: [note('lead', 0, 64)] }
  const newNotes = scoreFretboard(undefined, edited, board)
  assert.deepEqual([...newNotes.positions()], [['lead', { string: 1, fret: 0 }]])
  const staff = { id: edited.id, instrument: guitar, positions: [{ id: 'lead', string: 2 }] }
  const pinned = scoreFretboard({ staves: [staff] }, edited, newNotes)
  assert.deepEqual(pinned.positions().get('lead'), { string: 2, fret: 5 })
  const capo = { ...staff, instrument: { ...guitar, capo: 2 } }
  const retuned = scoreFretboard({ staves: [capo] }, edited, pinned)
  assert.deepEqual(retuned.positions().get('lead'), { string: 2, fret: 3 })
  assert.equal(scoreFretboard({ staves: [capo] }, edited, retuned).positions(), retuned.positions())
})

test('a pickup and repeated GP bars on opposite sides of a page break keep their playback ticks', () => {
  const bars = Array.from({ length: 14 }, (_, i) => ({
    index: i === 12 ? 11 : i, tick: i ? 120 + (i - 1) * 1920 : 0, end: 120 + i * 1920,
  }))
  const song = { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }], bars }
  const pages = scorePages(song, bars.at(-1).end, 12)
  const [first, again] = bars.slice(11)
  const state = score([note('before', first.tick, 63), note('after', again.tick, 64)], { song, pages })
  const chart = scoreLayout(state, 900)
  const y = atTick(chart.at(again.tick), again.tick).row.top
  const view = chart.visible(y - 80, y + 120)
  for (const [i, occurrence] of [first, again].entries()) {
    const { tick } = occurrence
    const { bar, row } = atTick(view, tick)
    assert.equal(bar.bar, 12)
    assert.equal(bar.columns[0].heads[0].note.id, i ? 'after' : 'before')
    assert.equal(scorePoint(view, state.step, xAt(bar, tick), row.tabTop).tick, tick)
  }
})

test('meter changes can cut a short bar and a page without shifting the next attack', () => {
  const change = 23 * 1920 + 337, end = change + 19 * 720 + 1
  const song = { ppq: 480, meters: [
    { tick: 0, numerator: 4, denominator: 4 }, { tick: change, numerator: 3, denominator: 8 },
  ] }
  const pages = scorePages(song, end, 12)
  const expected = []
  for (let tick = 0; tick < end;) {
    const bar = selectionBar(song, tick, end)
    expected.push(bar)
    assert.equal(pages.indexAt(bar.startTick), pages.indexAt(Math.min(bar.endTick, end) - 1))
    tick = bar.endTick
  }
  assert.deepEqual(Array.from({ length: pages.length }, (_, i) => pages.bars(i)).flat(), expected)
  assert.equal(pages.indexAt(change), 2)
  assert.equal(scorePages(song, 0, 12), null)
  assert.equal(scorePages({ ppq: 1, meters: [{ tick: 0, numerator: 1, denominator: 8 }] }, 24, 12), null)
})

test('long rests and a held note scroll to the correct occurrence without measuring every empty or tied page', () => {
  const song = { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] }
  const count = 60000, end = count * 1920
  for (const held of [false, true]) {
    const source = scorePages(song, end, 12)
    const measured = []
    const pages = { ...source, bars(index) { measured.push(index); return source.bars(index) } }
    const state = score(held ? [note('held', 0, 64, end)] : [note('late', end - 480, 64)], { song, pages })
    const chart = scoreLayout(state, 900)
    const tick = 30000 * 1920
    const middle = atTick(chart.at(tick), tick)
    const view = chart.visible(middle.row.top, middle.row.bottom)
    const { bar, row } = atTick(view, tick)
    assert.equal(bar.bar, 30001)
    assert.equal(scorePoint(view, state.step, xAt(bar, tick), row.tabTop).tick, tick)
    if (held) {
      assert.equal(bar.columns[0].heads[0].incoming, true)
      assert.equal(bar.columns[0].heads[0].outgoing, true)
    } else assert.equal(bar.columns[0].rest.fullBar, true)
    const tail = chart.visible(chart.height - 250, chart.height)
    const last = atTick(tail, end - 1).bar
    assert.equal(last.bar, count)
    assert.equal(last.columns.at(-1).heads[0].note.id, held ? 'held' : 'late')
    assert.ok(measured.length < 10, 'measured ' + measured.length + ' of ' + source.length + ' pages')
  }
})

test('adding and undoing empty bars keeps earlier lines, but measures the changed last page again', () => {
  const song = { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] }
  const state = score([note('first', 0, 64), note('last', 12 * 1920, 67)], { song })
  const draw = (count, previous) => {
    const pages = scorePages(song, count * 1920, 12)
    const chart = scoreLayout({ ...state, pages }, 500, previous)
    return { chart, rows: chart.visible(0, chart.height).rows }
  }
  const before = draw(13), after = draw(23, before.chart), fresh = draw(23)
  assert.ok(after.chart.height > before.chart.height)
  assert.equal(after.chart.height, fresh.chart.height)
  assert.equal(after.rows[0], before.rows[0])
  assert.deepEqual(after.rows, fresh.rows)
  const end = after.chart.visible(after.chart.height - 200, after.chart.height)
  assert.equal(atTick(end, 23 * 1920 - 1).bar.bar, 23)
  const restored = draw(13, after.chart)
  assert.deepEqual(restored.rows, before.rows)
  assert.equal(restored.chart.height, before.chart.height)
  assert.equal(atTick(restored.chart.at(13 * 1920), 13 * 1920), null)
})

test('an edit gives the score that a fresh layout gives, and keeps every row that looks the same', () => {
  const song = { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] }
  const bars = 48, end = bars * 1920, pages = scorePages(song, end, 12)
  const notes = Array.from({ length: bars * 8 }, (_, i) => note('n' + i, i * 240, 52 + i * 5 % 20, 240))
  const draw = (notes, options, previous) => {
    const chart = scoreLayout(score(notes, { song, pages, ...options }), 900, previous)
    return { chart, rows: chart.visible(0, chart.height).rows }
  }
  const replace = (at, change) => notes.map((n, i) => i === at ? { ...n, ...change } : n)
  const edits = {
    pitch: [replace(200, { pitch: 53 })],
    height: [replace(8, { pitch: 100 })],
    velocity: [replace(200, { velocity: 20 })],
    across: [replace(103, { duration: 960 })],
    removed: [notes.toSpliced(200, 3)],
    entry: [notes, { entry: { tick: 200 * 240, pitch: 96 } }],
    fingering: [notes, { strings: new Map([['n200', 5]]) }],
    key: [notes, { sections: [{ startTick: 0, endTick: end, tonic: 'E', scale: 'major' }] }],
  }
  for (const profile of ['score-tab', 'score', 'tab', 'numbered', 'slash']) {
    const before = draw(notes, { profile })
    for (const [name, [edited, options]] of Object.entries(edits)) {
      const fresh = draw(edited, { profile, ...options }), after = draw(edited, { profile, ...options }, before.chart)
      assert.deepEqual(after.rows, fresh.rows, profile + ' ' + name)
      assert.equal(after.chart.height, fresh.chart.height)
      const back = draw(notes, { profile }, after.chart)
      assert.deepEqual(back.rows, before.rows, profile + ' ' + name + ' undone')
    }
    const kept = new Set(before.rows), { rows } = draw(edits.pitch[0], { profile }, before.chart)
    assert.deepEqual(rows.filter(row => !kept.has(row)).map(row => row.bars.some(bar => bar.bar === 26)), [true], profile)
  }
})

test('the numbered view measures a held note again after a section key changes its octave dots', () => {
  const song = { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] }
  const pageTicks = 12 * 1920, end = pageTicks * 9
  const sections = [{ startTick: 3 * pageTicks, endTick: 7 * pageTicks, scale: 'major', tonic: 'B' }]
  const pages = scorePages(song, end, 12)
  const state = score([note('held', 0, 60, end)], { song, pages, sections, profile: 'numbered' })
  const chart = scoreLayout(state, 880)
  let height = 0
  for (let i = 0; i < pages.length; i++) {
    const direct = scorePage({ ...state, bars: pages.bars(i) }, 880)
    const tick = i * pageTicks
    assert.equal(atTick(chart.at(tick), tick).row.top, height + direct.rows[0].top)
    height += direct.height
  }
  assert.equal(chart.height, height)
})

test('a pinned fingering reserves its whole duration, with the capo reducing the available frets', () => {
  const instrument = { ...guitar, capo: 3 }
  const notes = [note('first', 0, 67), note('later', 240, 70), note('free', 720, 67), note('outside', 1200, 89)]
  const fingers = fingersFor(notes, instrument, new Map([['later', 1]]))
  assert.deepEqual(fingers.get('first'), { string: 2, fret: 5 })
  assert.deepEqual(fingers.get('later'), { string: 1, fret: 3 })
  assert.deepEqual(fingers.get('free'), { string: 1, fret: 0 })
  assert.equal(fingers.has('outside'), false)
  assert.equal(fretAt(instrument, 1, 88), 21)
  assert.equal(fretAt(instrument, 1, 89), null)
  assert.equal(fretAt(instrument, 7, 64), null)
})

test('TAB uses a different string for each sounding chord tone and preserves a chosen voicing across a bar line', () => {
  const notes = [note('root', 1680, 64), note('third', 1680, 68), note('fifth', 1680, 71)]
  const page = scorePage(score(notes, { strings: new Map([['root', 3]]) }), 420)
  const strings = new Set()
  for (const { id, pitch } of notes) {
    const finger = page.fingers.get(id)
    assert.equal(guitar.tuning[finger.string - 1] + finger.fret, pitch)
    assert.ok(!strings.has(finger.string))
    strings.add(finger.string)
  }
  assert.equal(page.fingers.get('root').string, 3)
  const first = atTick(page, 1680), second = atTick(page, 1920)
  assert.notEqual(first.row, second.row)
  for (const source of notes) {
    const fragment = bar => bar.columns.flatMap(c => c.heads).find(head => head.note === source)
    const a = fragment(first.bar), b = fragment(second.bar)
    assert.equal(a.outgoing, true)
    assert.equal(b.incoming, true)
    assert.equal(a.ticks + b.ticks, source.duration)
  }
  assert.equal(atTick(page, 3360), null)
})

test('a pickup-sized rest, a dotted value, a triplet and an off-grid release keep exact durations', () => {
  const page = scorePage(score([note('dot', 120, 64, 720), note('three', 840, 65, 160), note('human', 1000, 66, 143)]), 1200)
  const { bar } = atTick(page, 0)
  assert.equal(bar.columns[0].rest.ticks, 120)
  const heads = bar.columns.flatMap(c => c.heads)
  assert.equal(heads.find(h => h.note.id === 'dot').dots, 1)
  assert.equal(heads.find(h => h.note.id === 'three').triplet, true)
  const human = heads.find(h => h.note.id === 'human')
  assert.ok(human.exactTicks)
  assert.equal(human.ticks, 143)
  assert.equal(bar.columns.reduce((sum, c) => sum + (c.rest ?? c.heads[0]).ticks, 0), bar.endTick)
  assert.ok(atTick(page, 1920).bar.columns[0].rest.fullBar)
})

test('explicit harmony changes spelling, while a tie across it keeps its pitch and staff position', () => {
  const sections = [
    { startTick: 0, endTick: 1920, tonic: 'F', scale: 'major', chord: null },
    { startTick: 1920, endTick: 2640, tonic: 'B', scale: 'major', chord: null },
  ]
  const previous = note('flat', 1680, 70), next = note('sharp', 2160, 70, 240)
  const page = scorePage(score([previous, next], { sections }), 1200)
  const sound = head => pitchAt(page.clef, head.degree) + head.alter
  const attack = atTick(page, 1680).bar.columns.find(c => c.tick === previous.tick).heads[0]
  const [over, fresh] = atTick(page, 1920).bar.columns.flatMap(c => c.heads)
  assert.equal(attack.alter, -1)
  assert.equal(over.degree, attack.degree)
  assert.equal(over.alter, attack.alter)
  assert.equal(fresh.alter, 1)
  assert.equal(fresh.degree, attack.degree - 1)
  assert.equal(sound(over), previous.pitch)
  assert.equal(sound(fresh), next.pitch)
})

test('TAB rhythm follows every attack and release and keeps a single target for each tied string', () => {
  for (const [top, bass] of [[1920, 480], [480, 1920]]) {
    const notes = [note('treble', 0, 64, top), note('bass', 0, 40, bass), note('inner', 720, 55, 480)]
    const page = scorePage(score(notes, { profile: 'tab' }), 800)
    const { columns } = atTick(page, 0).bar
    assert.deepEqual(columns.map(c => [c.tick, c.heads[0].ticks]), [[0, 480], [480, 240], [720, 480], [1200, 720]])
    for (const column of columns) assert.ok(column.heads.every(head => head.ticks === column.heads[0].ticks))
    for (const source of notes) {
      const fragments = columns.flatMap(c => c.heads.filter(h => h.note === source))
      assert.equal(fragments.reduce((sum, h) => sum + h.ticks, 0), source.duration)
      assert.ok(fragments.every((h, i) => h.incoming === (i > 0) && h.outgoing === (i + 1 < fragments.length)))
    }
    const both = atTick(scorePage(score(notes), 800), 0).bar
    assert.deepEqual(both.columns[0].heads.map(h => h.ticks), [top, bass])
  }
})

test('an immediate MIDI release on a bar line is a selectable attack only in the new bar', () => {
  const instant = note('tap', 1920, 42, 0)
  const page = scorePage(score([instant]), 800)
  const attacks = bar => bar.columns.flatMap(column => column.heads.map(head => head.note))
  assert.deepEqual(attacks(atTick(page, 0).bar), [])
  assert.deepEqual(attacks(atTick(page, 1920).bar), [instant])
})

test('dense note spacing and line wraps preserve the click-to-tick map in both notations', () => {
  const state = score([note('a', 0, 61, 25), note('b', 25, 62, 60), note('high', 120, 91)])
  for (const width of [340, 1200]) {
    const page = scorePage(state, width)
    for (const tick of [0, 120, 360, 960, 1800, 1920, 2520, 2640]) {
      const { row, bar } = atTick(page, tick)
      const x = xAt(bar, tick)
      const onStaff = scorePoint(page, state.step, x, staffY(row, 0))
      const onTab = scorePoint(page, state.step, x, stringY(row, 3))
      assert.equal(onStaff.tick, tick)
      assert.equal(onStaff.pitch, 52) // E4 on guitar's octave-transposing staff
      assert.equal(onTab.tick, tick)
      assert.equal(onTab.string, 3)
      assert.equal(scorePoint(page, state.step, bar.right - 1, row.tabTop).tick, bar.endTick - state.step)
    }
  }
})

test('a relative drag keeps human timing and all selected intervals, with TAB moves keeping the fret', () => {
  const a = note('a', 21, 65), b = note('b', 141, 70)
  const state = score([a, b], { strings: new Map([['a', 1]]) })
  const page = scorePage(state, 1200)
  const start = { part: 'tab', note: a, notes: [a, b], time: 21, string: 1 }
  assert.deepEqual(scoreMove(page, state, start, { time: 154, string: 2 }), { tick: 120, pitch: -5, string: 2 })
  const { degree } = page.written(a), [bar] = page.rows[0].bars
  const staff = { ...start, part: 'staff', degree }
  assert.deepEqual(scoreMove(page, state, staff, { part: 'staff', time: -180, degree: degree + 1, bar }), { tick: -21, pitch: 2 })
  // The head would fit by itself but its partner is already at the top.
  assert.equal(scoreMove(page, state, { ...staff, notes: [a, note('top', 40, 127)] },
    { part: 'staff', time: 21, degree: degree + 1, bar }).pitch, 0)
})

test('drum keys are reachable on their own staff and never acquire guitar fret numbers', () => {
  const drums = [note('kick', 0, 36), note('snare', 480, 38), note('hat', 480, 42), note('crash', 960, 49)]
  const state = score(drums, { profile: 'tab', track: { channel: 9, notes: drums } })
  const page = scorePage(state, 1100)
  assert.equal(page.tab, false)
  assert.equal(page.staff, true)
  for (const n of drums) {
    const { bar, row } = atTick(page, n.tick)
    const position = degreeOf(page.clef, n.pitch)
    assert.equal(scorePoint(page, state.step, xAt(bar, n.tick), staffY(row, position)).pitch, n.pitch)
  }
  for (let key = 0; key < 128; key++) assert.equal(pitchAt(page.clef, degreeOf(page.clef, key)), key)
})
