import test from 'node:test'
import assert from 'node:assert/strict'
import { barGrid, clockText, eventSpan, layoutRows, notesAt, partWindow, shownSpans, visibleNoteRuns } from '../studio-web/cubase-arrange.mjs'

const tempo120 = { points: [{ tick: 0, seconds: 0, bpm: 120, ramp: false }], rehearsalBpm: 120 }
const clip = { name: 'Take', file: 'take.wav', folder: '/Audio/', secondsPerSample: 1 / 48000 }

test('counts bars and beats across time signature changes', () => {
  // 37 bars of 4/4, 40 bars of 5/4, then 4/4 again.
  const grid = barGrid([
    { tick: 0, numerator: 4, denominator: 4 },
    { tick: 71040, numerator: 5, denominator: 4 },
    { tick: 167040, numerator: 4, denominator: 4 },
  ])
  assert.equal(grid.counted, 'bars')
  assert.deepEqual(grid.position(0), { bar: 1, beat: 1, sixteenth: 1 })
  assert.deepEqual(grid.position(71040), { bar: 38, beat: 1, sixteenth: 1 })
  assert.deepEqual(grid.position(71040 + 600), { bar: 38, beat: 2, sixteenth: 2 })
  assert.deepEqual(grid.position(167040), { bar: 78, beat: 1, sixteenth: 1 })
  assert.deepEqual(grid.position(261120), { bar: 127, beat: 1, sixteenth: 1 })
  assert.deepEqual(grid.marks(71040 - 100, 71040 + 4800, 1).map(b => [b.tick, b.bar]), [[69120, 37], [71040, 38], [73440, 39]])
  assert.equal(grid.barLengthAt(100000), 2400)
})

test('counts eighth-note bars by eighths', () => {
  const grid = barGrid([{ tick: 0, numerator: 4, denominator: 4 }, { tick: 1920, numerator: 7, denominator: 8 }])
  assert.deepEqual(grid.position(1920 + 3 * 240), { bar: 2, beat: 4, sixteenth: 1 })
  assert.deepEqual(grid.marks(1920, 1920 + 1680 + 1, 1).map(b => [b.tick, b.bar]), [[1920, 2], [3600, 3]])
})

test('keeps bar marks to what the pixels can show', () => {
  // A song that ends ten billion ticks in, fitted to 1,000 pixels.
  const grid = barGrid([{ tick: 0, numerator: 4, denominator: 4 }])
  const end = 1e10, scale = 1000 / end
  const marks = grid.marks(0, end, scale)
  assert.ok(marks.length <= 1000 / 44 + 2, `${marks.length} marks`)
  assert.ok(marks.every(m => m.labelled))
  // 4/4 then 1/64 in one view: each signature spaces its own numbers, and a
  // bar too narrow for a line of its own is drawn only where it is numbered.
  const mixed = barGrid([{ tick: 0, numerator: 4, denominator: 4 }, { tick: 19200, numerator: 1, denominator: 64 }])
  const view = mixed.marks(0, 19200 + 30 * 400, 0.05)
  const fine = view.filter(m => m.tick >= 19200)
  assert.equal(view.filter(m => m.tick < 19200).length, 10)
  assert.ok(fine.length > 1 && fine.length < 400 / 16, `${fine.length} marks in the 1/64 part`)
  for (const part of [view.filter(m => m.tick < 19200 && m.labelled), fine]) {
    for (let i = 1; i < part.length; i++) assert.ok((part[i].tick - part[i - 1].tick) * 0.05 >= 44)
  }
  assert.ok(fine.every(m => m.labelled && (m.bar - 1) % 32 === 0))
})

test('counts quarter notes when the signature track is unreadable', () => {
  const grid = barGrid(null)
  assert.equal(grid.counted, 'beats')
  assert.deepEqual(grid.position(960).bar, 3)
})

test('ends an audio event by its sample length under the tempo map', () => {
  // One second at 120 BPM is two quarters.
  const audio = { type: 'audio', start: 1920, length: 48000, offset: 0, clip }
  assert.deepEqual(eventSpan(audio, tempo120), { start: 1920, end: 2880 })
  assert.deepEqual(eventSpan(audio, null), { start: 1920, end: null })
  assert.deepEqual(eventSpan({ type: 'midi-part', name: 'Riff', start: 0, length: 960, offset: 0 }, null), { start: 0, end: 960 })
})

test('stacks rows and labels one of the events that share a position', () => {
  const marker = (id, start) => ({ type: 'marker', id, name: '', start, length: 0, offset: 0 })
  const { rows, height, last } = layoutRows([
    { name: 'Markers', kind: 'Marker', depth: 0, events: [marker(1, 0), marker(2, 0), marker(3, 3840)] },
    { name: 'Vocal', kind: 'Audio', depth: 0, events: [{ type: 'audio', start: 1920, length: 96000, offset: 0, clip }] },
  ], tempo120)
  assert.deepEqual(rows.map(r => [r.y, r.height]), [[0, 26], [26, 46]])
  assert.equal(height, 72)
  assert.equal(last, 1920 + 1920)
  assert.deepEqual(rows[0].events.map(e => e.next), [3840, 0, Infinity])
})

test('draws a part\'s notes as pixel runs per pitch, clipped to each copy', () => {
  const notes = [
    { start: 0, length: 960, pitch: 60 },
    // Starts inside the note before and ends sooner: the same run.
    { start: 480, length: 96, pitch: 60 },
    // A note with no length still takes a pixel.
    { start: 1000, length: 0, pitch: 62 },
    { start: 1100, length: 100, pitch: 60 },
    // Starts inside the note before and ends later: the run grows.
    { start: 1150, length: 100, pitch: 60 },
  ]
  const at = notesAt(notes, 0.5)
  assert.deepEqual([...at.byPitch], [[60, [0, 480, 550, 625]], [62, [500, 501]]])
  assert.deepEqual(at.range, { low: 60, high: 62 })
  // Copies share the notes, so they share the runs until the zoom changes.
  assert.equal(notesAt(notes, 0.5), at)
  assert.notEqual(notesAt(notes, 0.25), at)
  const drawn = (runs, from, to) => {
    const out = []
    visibleNoteRuns(runs.byPitch, from, to, (pitch, a, b) => out.push([pitch, a, b]))
    return out
  }
  const runs = notesAt(notes, 0.5)
  assert.deepEqual(drawn(runs, 0, 1000), [[60, 0, 480], [60, 550, 625], [62, 500, 501]])
  // A copy that plays pixels 400 to 560 cuts the runs it crosses.
  assert.deepEqual(drawn(runs, 400, 560), [[60, 400, 480], [60, 550, 560], [62, 500, 501]])
  assert.deepEqual(drawn(runs, 501, 550), [])
  assert.deepEqual(drawn(runs, 300, 300), [])
})

test('keeps a dense part\'s runs to its pixels', () => {
  // 100,000 notes over four octaves in a part 1,000 pixels wide.
  const notes = Array.from({ length: 100000 }, (_, i) => ({ start: i * 10, length: 10, pitch: 36 + (i % 48) }))
  const at = notesAt(notes, 1000 / 1e6)
  let runs = 0
  for (const list of at.byPitch.values()) runs += list.length / 2
  assert.equal(runs, 48)
  // A thousand copies a pixel wide draw a pixel per pitch each.
  let rects = 0
  for (let copy = 0; copy < 1000; copy++) visibleNoteRuns(at.byPitch, copy, copy + 1, () => rects++)
  assert.equal(rects, 48 * 1000)
})

test('places a copy\'s note window on the canvas, a pixel at least', () => {
  // A part from tick 960 whose window starts 480 ticks into it, at half a
  // pixel per tick, scrolled 100 pixels.
  assert.deepEqual(partWindow({ offset: 480, length: 960 }, 960 - 480, 0.5, 100), { shift: 140, first: 240, last: 720 })
  // Narrower than a pixel: one pixel.
  assert.deepEqual(partWindow({ offset: 0, length: 1 }, 0, 0.001, 0), { shift: 0, first: 0, last: 1 })
})

test('gives each pixel column to the last box drawn over it', () => {
  const spans = shownSpans([{ a: 0, b: 10 }, { a: 5, b: 15 }, { a: 8, b: 9 }, { a: -4, b: 2 }, { a: 18, b: 30 }], 20)
  assert.deepEqual(spans, [[2, 5], [5, 8, 9, 15], [8, 9], [0, 2], [18, 20]])
  // A thousand boxes stacked on the whole row: the top one shows on every
  // column, the rest on none, so what they hold is drawn once.
  const stacked = shownSpans(Array.from({ length: 1000 }, () => ({ a: 0, b: 1280 })), 1280)
  assert.deepEqual(stacked.at(-1), [0, 1280])
  assert.ok(stacked.slice(0, -1).every(s => s.length === 0))
})

test('prints clock time to the millisecond', () => {
  assert.equal(clockText(0), '0:00.000')
  assert.equal(clockText(61.25), '1:01.250')
  assert.equal(clockText(370.90908), '6:10.909')
})
