import test from 'node:test'
import assert from 'node:assert/strict'
import { barAt, barSpan, meterSegments } from '../meter-bars.mjs'
import { barsSelection, selectionBar, selectionSpan } from '../studio-web/proposal-audition.mjs'
import { pageOf, scorePages, writtenEnd } from '../studio-web/score-bars.mjs'
import { atTick } from '../studio-web/score-engraving.mjs'
import { scoreFretboard } from '../studio-web/score-fingering.mjs'
import { scoreLayout, stringY, xAt } from '../studio-web/score-layout.mjs'
import { printLayout } from '../studio-web/score-print-layout.mjs'
import { scorePoint } from '../studio-web/score-surface.mjs'

const meter = (tick, numerator, denominator) => ({ tick, numerator, denominator })
const note = (id, tick, duration, pitch) => ({ id, tick, duration, pitch, velocity: 90 })
const guitar = notes => ({ id: 'guitar', channel: 0, program: 27, notes })
const settings = { paper: 'A4', margin: 8, staff: 7, perLine: 4, orientation: 'portrait', profile: 'score-tab' }

test('a fractional final meter leaves the first twelve bars visible without rounding or selecting the rest', () => {
  const song = { ppq: 100, meters: [meter(0, 4, 4), meter(4800, 5, 32)], ticks: 4925 }
  const end = writtenEnd(song, { tracks: [], parts: [] })
  assert.equal(end, song.ticks)
  const pages = scorePages(song, end, 12)
  assert.equal(pages.incomplete, true)
  assert.equal(pages.length, 1)
  const first = pageOf(song, 0, end, 12)
  assert.equal(first.length, 12)
  assert.deepEqual(first.at(-1), { bar: 12, startTick: 4400, endTick: 4800, breakAfter: true })
  assert.deepEqual(barsSelection(song, 12, 12, end), { firstBar: 12, lastBar: 12, startTick: 4400, endTick: 4800 })
  for (const at of [4800, 4862, 4863, 4924, end]) {
    assert.equal(selectionBar(song, at, end), null)
    assert.deepEqual(pageOf(song, at, end, 12), [])
  }
  assert.equal(barsSelection(song, 12, 13, end), null)
  assert.equal(selectionSpan(song, 4700, 4801, end), null)
})

test('two valid bars on opposite sides of an unaddressable interval cannot create one edit or print range', () => {
  const song = { ppq: 100, meters: [meter(0, 4, 4), meter(4800, 5, 32), meter(4925, 3, 4)] }
  const end = 5525, pages = scorePages(song, end, 12)
  assert.equal(pages.incomplete, true)
  assert.equal(pages.bars(0).at(-1).breakAfter, true)
  assert.deepEqual(pages.bars(1)[0], { bar: 15, startTick: 4925, endTick: 5225, breakBefore: true })
  assert.equal(selectionSpan(song, 4500, 4950, end), null)
  assert.equal(selectionSpan(song, 4950, 4500, end), null)
  assert.equal(barsSelection(song, 12, 15, end), null)
  assert.equal(barsSelection(song, 14, 14, end), null)
  const range = { firstBar: 15, lastBar: 16, startTick: 4925, endTick: end }
  assert.deepEqual(selectionSpan(song, 5300, 4925, end), range)
  assert.deepEqual(barsSelection(song, 15, 16, end), range)
  const printable = { song, tracks: [guitar([])], horizon: end, range }
  assert.throws(() => printLayout(printable, { ...settings, scope: 'all' }), /마디선/)
  const print = printLayout(printable, { ...settings, scope: 'selected' })
  assert.equal(print.pages[0][0].page.rows[0].bars[0].startTick, 4925)
})

test('a gap splits ties, preserves the sounding pitches and keeps TAB, slash and numbered positions aligned', () => {
  const song = { ppq: 100, meters: [meter(0, 4, 4), meter(4800, 5, 32), meter(4925, 3, 4)] }
  const sustained = note('held', 4000, 1525, 64), attack = note('new', 4925, 100, 67)
  const track = guitar([sustained, note('hidden', 4810, 100, 69), attack])
  const fretboard = scoreFretboard(undefined, track)
  const sections = [{ startTick: 4820, endTick: 5525, tonic: 'B', scale: 'major', chord: null }]
  for (const perPage of [12, 24]) for (const profile of ['score-tab', 'tab', 'slash', 'numbered']) {
    const pages = scorePages(song, 5525, perPage)
    const entry = { tick: 4810, pitch: 69 }
    const chart = scoreLayout({ song, pages, track, profile, sections, fretboard, instrument: fretboard.instrument, entry }, 12000)
    const view = chart.visible(0, chart.height)
    assert.equal(pages.indexAt(entry.tick), null)
    assert.equal(chart.at(entry.tick), null)
    assert.equal(pages.indexAt(5525), pages.length - 1)
    assert.equal(atTick(chart.at(5525), 5525), null)
    const left = atTick(view, 4799), right = atTick(view, 4925)
    assert.notEqual(left.row, right.row)
    assert.equal(atTick(view, 4810), null)
    assert.equal(left.bar.columns.at(-1).heads[0].outgoing, false)
    const held = right.bar.columns.flatMap(column => column.heads.filter(head => head.note === sustained))
    assert.equal(held[0].incoming, false)
    assert.equal(held.at(-1).outgoing, true)
    assert.equal(atTick(view, 5225).bar.columns[0].heads[0].incoming, true)
    if (view.tab) {
      const finger = view.fingers.get(attack.id)
      const target = scorePoint(view, 25, xAt(right.bar, 4925), stringY(right.row, finger.string))
      assert.equal(target.tick, 4925)
      assert.equal(target.string, finger.string)
    }
    if (profile === 'slash') assert.deepEqual(view.compact.groups.get(4925), [attack])
    if (profile === 'numbered') assert.equal(view.compact.keyAt(4925).tonic, 'B')
  }
})

test('a short bar with exact endpoints survives a fractional signature without shifting later bar numbers', () => {
  for (const change of [40, 125, 150, 200]) {
    const song = { ppq: 100, meters: [meter(0, 5, 32), meter(change, 3, 4)] }
    const segments = meterSegments(song.meters), horizon = change + 601
    const pages = scorePages(song, horizon, 12)
    assert.equal(pages.incomplete, change !== 40)
    for (let at = 0; at < horizon; at++) {
      let expected
      try {
        const { start, end } = barSpan(at, segments, song.ppq)
        expected = { startTick: start, endTick: end, bar: barAt(at, segments, song.ppq).bar }
      } catch (error) {
        assert.match(error.message, /between MIDI ticks/)
        expected = null
      }
      assert.deepEqual(selectionBar(song, at, horizon), expected)
    }
  }
})

test('the last visible bar follows an end attack, an edit that shortens a part, and undo', () => {
  const song = { ppq: 480, ticks: 1920, meters: [meter(0, 4, 4)] }
  const track = guitar([note('end', 3840, 0, 67), note('start', 0, 480, 64)])
  const draft = { tracks: [], parts: [track] }
  const end = () => writtenEnd(song, draft)
  assert.equal(end(), 5760)
  draft.parts[0] = guitar([note('start', 0, 480, 64)])
  assert.equal(end(), 1920)
  draft.parts[0] = track
  assert.equal(end(), 5760)
})

test('a ringing GP note after a pickup starts its printable tail at the final performed boundary', () => {
  const song = { ppq: 480, meters: [meter(0, 4, 4)], ticks: 2040, bars: [
    { index: 0, tick: 0, end: 120 }, { index: 1, tick: 120, end: 2040 },
  ] }
  const track = guitar([note('held', 2000, 60, 64)])
  const horizon = writtenEnd(song, { tracks: [track], parts: [] })
  assert.equal(horizon, 3840)
  const pages = scorePages(song, horizon, 2)
  assert.equal(pages.incomplete, false)
  assert.equal(selectionBar(song, 2039, horizon).startTick, 120)
  const tail = selectionBar(song, 2040, horizon)
  assert.equal(tail.startTick, 2040)
  assert.equal(tail.endTick, horizon)
  assert.deepEqual(pages.bars(1), [tail])
  const range = selectionSpan(song, 2059, 2040, horizon)
  assert.equal(range.startTick, 2040)
  assert.equal(range.endTick, 3840)
  const print = printLayout({ song, tracks: [track], horizon, range }, { ...settings, scope: 'selected' })
  assert.equal(print.pages[0][0].page.rows[0].bars[0].startTick, 2040)
  song.bars = []
  assert.equal(selectionBar(song, 2040, horizon).startTick, 1920)
  song.meters = [meter(0, 3, 4)]
  assert.equal(selectionBar(song, 2040, horizon).startTick, 1440)
})
