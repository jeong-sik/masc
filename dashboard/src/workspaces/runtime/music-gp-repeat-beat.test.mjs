// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { repeatBeat, tieBefore } from '../../../../tools/alphatex/studio-web/gp-repeat-beat.mjs'

/** A score with a cursor that goes where an edit puts it. What is read has been written and opened again. */
function writing(source, start = {}) {
  const archive = openGpArchive(String.raw`\track "Riff" \instrument 25 ` + source, { engine, zip })
  let pos = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0, ...start }
  const does = plan => () => {
    const { change, move } = plan(archive.current, pos)
    archive.edit(change)
    pos = { ...pos, ...move }
  }
  const bars = () => openGpArchive(archive.current.bytes, { engine, zip }).current.score.tracks[0].staves[0].bars
    .map(bar => bar.voices[0].beats)
  // As in the source: the length, and the fret and string of each note. A held note has a ~.
  const written = () => bars().map(beats => beats.map(({ duration, notes }) => duration + ':' +
    (notes.map(note => (note.isTieDestination ? '~' : '') + note.fret + '.' + (7 - note.string)).sort().join('+') || 'r')))
  return { archive, again: does(repeatBeat), tie: does(tieBefore), at: () => [pos.bar, pos.beat], bars, written }
}

it('writes the chord again with its marks, over the first beat of the next bar and into a new last bar', () => {
  const { archive, again, at, bars, written } = writing(':4 r r r (3.1{pm} 5.2{pm}) | 7.3 r r r', { beat: 3 })
  again()
  expect(at()).toEqual([1, 0])
  expect(written()).toEqual([['4:r', '4:r', '4:r', '4:3.1+5.2'], ['4:3.1+5.2', '4:r', '4:r', '4:r']])
  expect(bars()[1][0].notes.every(note => note.isPalmMute)).toBe(true)
  archive.undo()
  expect(archive.dirty).toBe(false)
  const last = writing(':2 r 5.2', { beat: 1 })
  last.again()
  expect(last.at()).toEqual([1, 0])
  expect(last.written()).toEqual([['2:r', '2:5.2'], ['2:5.2', '2:r']])
  last.archive.undo()
  expect(last.archive.dirty).toBe(false)
})

it('fills a rest from the last note, keeps the length of the bar, and changes nothing where it cannot go', () => {
  const { again, written, at } = writing(':8 5.2 r :4 r :2 r', { beat: 2 })
  again()
  expect(at()).toEqual([0, 2])
  expect(written()).toEqual([['8:5.2', '8:r', '8:5.2', '8:r', '2:r']])
  const rests = writing(':2 5.2 :4 r r')
  rests.again()
  expect(rests.written()).toEqual([['2:5.2', '2:5.2']])
  const short = writing(':2 r :4 5.2', { beat: 1 })
  short.again()
  expect(short.written()).toEqual([['2:r', '4:5.2', '4:5.2']])
  // The last one leaves an eighth free in its bar and is longer.
  for (const nowhere of [writing(':2 5.2 :4 7.2 7.2'), writing(':4 r 5.2 r r'), writing(':2 r :4 5.2{d}', { beat: 1 })]) {
    expect(nowhere.again).toThrow()
    expect(nowhere.archive.dirty).toBe(false)
  }
})

it('holds a note over the bar line and lets it go again, and strikes the copy of a held note', () => {
  const { tie, again, written, bars } = writing(':2 r 5.2 | :4 r r r r', { bar: 1 })
  tie()
  expect(written()).toEqual([['2:r', '2:5.2'], ['2:~5.2', '4:r', '4:r']])
  expect(bars()[0][1].notes[0].isTieOrigin).toBe(true)
  again()
  expect(written()[1]).toEqual(['2:~5.2', '2:5.2'])
  const struck = writing(':4 5.2 5.2 r r', { beat: 1 })
  struck.tie()
  expect(struck.written()).toEqual([['4:5.2', '4:~5.2', '4:r', '4:r']])
  struck.tie()
  expect(struck.written()).toEqual([['4:5.2', '4:5.2', '4:r', '4:r']])
})
