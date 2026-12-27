// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { beatIn } from '../../../../tools/alphatex/studio-web/gp-beat-selection.mjs'
import { previewLyrics, readVerse, trackLines } from '../../../../tools/alphatex/studio-web/gp-lyrics-plan.mjs'
import { setLyrics } from '../../../../tools/alphatex/studio-web/gp-lyrics.mjs'
import { setBeatText } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { append, child, children, gpPlace, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = body => open(String.raw`\track "A" \instrument 25 ` + body)
const reopen = a => open(a.current.bytes)
const beat = (a, pos = {}) => beatIn(a.current.score, { ...at, ...pos })
const line = (a, verse, pos = {}) => beat(a, pos).lyrics?.[verse] ?? ''
const played = a => midiSourcePattern(importMidiSource(a.performance().bytes)).notes
  .map(n => [n.track, n.start, n.duration, n.pitch, n.velocity])
const raw = (a, track, verse) => textOf(trackLines(a.current.tree, track)[verse], 'Text')

function originalLines(a, records) {
  a.edit(tree => {
    for (const [track, start, text] of records) {
      const part = tree.row('Tracks', tree.order[track])
      const lyrics = child(part, 'Lyrics')
      lyrics.setAttribute('dispatched', 'false')
      const line = append(lyrics, 'Line')
      append(line, 'Text', text)
      append(line, 'Offset', start)
    }
  })
  return reopen(a)
}

it('previews and writes verse five across bars, skipping rests, a tied continuation and a grace note', () => {
  const a = guitar(':4 r 0.1 0.1 (0.1 0.2) | :8 0.1{gr} 0.1 r 0.1 0.1 r r r r')
  const start = { ...at, beat: 1 }
  a.edit(tieForward(start))
  a.edit(setBeatText(start, '표시', '나'))
  const before = a.current, notes = played(a)
  const value = { verse: 4, start: 0, text: '[A]\n\n아-오 가+나  음' }
  const rows = previewLyrics(before.score, at, value)
  expect(rows.map(({ pos, after }) => [pos.bar, pos.beat, after])).toEqual([
    [0, 1, '아-'], [0, 3, '오'], [1, 1, '가 나'], [1, 3, ''], [1, 4, '음'],
  ])
  expect(a.current).toBe(before)
  a.edit(setLyrics(at, value))
  const copy = reopen(a)
  expect(readVerse(copy.current.tree, copy.current.score, at, 4)).toMatchObject(value)
  expect(beat(copy, start)).toMatchObject({ text: '표시', lyrics: ['나', '', '', '', '아-'] })
  expect(beat(copy, start).notes[0].tieDestination).toBe(beat(copy, { beat: 2 }).notes[0])
  expect(beat(copy, { beat: 3 }).notes).toHaveLength(2)
  for (const row of rows) expect(line(copy, 4, row.pos)).toBe(row.after)
  for (const pos of [at, { beat: 2 }, { bar: 1 }, { bar: 1, beat: 2 }]) expect(line(copy, 4, pos)).toBe('')
  expect(played(copy)).toEqual(notes)
  a.undo()
  expect(beat(a, start).lyrics).toEqual(['나'])
  a.redo()
  expect(beat(a, start).lyrics[4]).toBe('아-')
  a.edit(setLyrics(at, { verse: 4, start: 0, text: null }))
  expect(beat(reopen(a), start).lyrics).toEqual(['나'])
  expect(line(a, 4, { bar: 1, beat: 4 })).toBe('')
  expect(played(a)).toEqual(notes)
})

it('preserves raw track lyrics and other voices when distributing a new line on the leading staff', () => {
  const source = guitar(String.raw`\voice :2 0.1 0.1 | :2 r 0.1
    \voice :1 0.2 | :1 0.2 \track "B" \instrument 25 :1 0.2 | :1 0.2`)
  const a = originalLines(source, [[0, 0, '아 오'], [0, 1, '음'], [1, 0, '가 나']])
  expect(line(a, 0, { track: 1, bar: 1 })).toBe('나')
  expect(line(a, 1, { bar: 1, beat: 1 })).toBe('음')
  const notes = played(a)
  const low = { ...at, voice: 1 }
  a.edit(setLyrics(low, { verse: 2, start: 0, text: '오--아' }))
  const copy = reopen(a)
  expect(beat(copy).lyrics).toEqual(['아', '', '오-'])
  expect(line(copy, 0, { beat: 1 })).toBe('오')
  expect(beat(copy, { bar: 1, beat: 1 }).lyrics).toEqual(['', '음', '아'])
  expect(line(copy, 2, low)).toBe('')
  expect(line(copy, 0, { track: 1, bar: 1 })).toBe('나')
  expect(raw(copy, 1, 0)).toBe('가 나')
  expect(raw(copy, 0, 0)).toBe('아 오')
  copy.edit(setBeatText(low, undefined, '어', 2))
  copy.edit(setLyrics(at, { verse: 2, start: 1, text: '라' }))
  expect(line(copy, 2, low)).toBe('어')
  expect(line(copy, 2)).toBe('')
  expect(line(copy, 2, { bar: 1, beat: 1 })).toBe('라')
  expect(played(copy)).toEqual(notes)
  a.undo()
  expect(beat(a).lyrics).toEqual(['아', ''])
  expect(a.current.tree.doc.getElementsByTagName('Beat')[0].getElementsByTagName('Lyrics')).toHaveLength(0)
})

it('keeps other track lyrics visible when the old one-beat form adds the first dispatched syllable', () => {
  const a = originalLines(guitar(String.raw`:1 0.1 | 0.1 \track "B" \instrument 25 :1 0.2 | 0.2`),
    [[0, 0, '아 오'], [1, 1, '음']])
  a.edit(setBeatText(at, '지시', '아'))
  expect(one(gpPlace(a.current.tree, a.current.score, at).pulse, 'Lyrics')).toBeFalsy()
  a.edit(setBeatText(at, '지시', '라'))
  const copy = reopen(a)
  expect(beat(copy)).toMatchObject({ text: '지시', lyrics: ['라'] })
  expect(line(copy, 0, { bar: 1 })).toBe('오')
  expect(line(copy, 0, { track: 1, bar: 1 })).toBe('음')
  expect(raw(copy, 0, 0)).toBe('아 오')
  const record = readVerse(copy.current.tree, copy.current.score, at, 0)
  expect(record.printed).toMatchObject({ start: 0, text: '라 오' })
  expect(record.text).toBe('아 오')
  a.undo()
  expect(beat(a)).toMatchObject({ text: '지시', lyrics: ['아'] })
})

it('clears the last printed word without resurrecting the source line and can restore it', () => {
  const a = originalLines(guitar(':1 0.1'), [[0, 0, '아']])
  a.edit(setBeatText(at, undefined, ''))
  expect(line(reopen(a), 0)).toBe('')
  expect(raw(a, 0, 0)).toBe('아')
  a.edit(setLyrics(at, { verse: 0, start: 0, text: '아' }))
  expect(line(reopen(a), 0)).toBe('아')
})

it('separates reused beats and keeps free text on a 5/8 whole rest', () => {
  const a = guitar(':1 0.1')
  a.edit(editMeasure(0, 'duplicate'))
  a.edit(setLyrics(at, { verse: 0, start: 1, text: '라' }))
  const copy = reopen(a)
  expect(line(copy, 0)).toBe('')
  expect(line(copy, 0, { bar: 1 })).toBe('라')
  copy.edit(setBeatText(at, undefined, '아'))
  expect(line(copy, 0, { bar: 1 })).toBe('라')
  const rest = guitar(String.raw`\ts 5 8 :1 r`)
  const duration = beat(rest).playbackDuration
  rest.edit(setBeatText(at, 'look', ''))
  expect(beat(reopen(rest))).toMatchObject({ isFullBarRest: true, text: 'look', playbackDuration: duration })
})

it('refuses an incomplete line, bad location or extra syllable without altering redo', () => {
  const a = guitar(':4 0.1 r 0.1 r')
  const lineInput = { verse: 0, start: 0, text: '라 마' }
  a.edit(setLyrics(at, lineInput))
  a.undo()
  const before = a.current
  for (const override of [{ verse: -1 }, { verse: 5 }, { start: 1 }, { start: 0.5 }, { text: '' },
    { text: '가 [나' }, { text: '가]' }, { text: '가\u0000' }, { text: '[A]' }, { text: '아  오' }]) {
    expect(() => a.edit(setLyrics(at, { ...lineInput, ...override }))).toThrow()
    expect(a.current).toBe(before)
  }
  expect(a.canUndo).toBe(false)
  expect(a.canRedo).toBe(true)
  a.redo()
  expect(line(a, 0, { beat: 2 })).toBe('마')
})

it('rolls back if another track loses its lyric when the GP reader sees a beat-level line', () => {
  const a = originalLines(guitar(String.raw`:1 0.1 \track "B" \instrument 25 :1 0.2`), [[1, 0, '라']])
  const before = a.current
  let checked = false
  expect(() => a.edit((tree, score) => {
    const verify = setLyrics(at, { verse: 0, start: 0, text: '음' })(tree, score)
    const { pulse } = gpPlace(tree, score, { ...at, track: 1 })
    children(one(pulse, 'Lyrics'), 'Line')[0].remove()
    return next => { checked = true; verify(next) }
  })).toThrow()
  expect(checked).toBe(true)
  expect(a.current).toBe(before)
  expect(line(a, 0, { track: 1 })).toBe('라')
  expect(a.canUndo).toBe(false)
})
