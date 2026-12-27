// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { checkedDiagram, atDiagram, scalePath, scaleRows, setDiagram } from '../../../../tools/alphatex/studio-web/gp-scale-data.mjs'
import { copyBeats, cutBeats, pasteBeats } from '../../../../tools/alphatex/studio-web/gp-beat-clip.mjs'
import { copyWritten, deleteWritten, pasteWritten } from '../../../../tools/alphatex/studio-web/gp-range.mjs'
import { editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { rebarVoice } from '../../../../tools/alphatex/studio-web/gp-rebar.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const reopen = archive => open(archive.current.bytes)
const point = { string: 1, fret: 0, text: 'E', symbol: 'diamond', fill: '#104879', ink: '#ffffff' }
const diagram = { name: '개방현', strings: 6, first: 0, frets: 5, vertical: false, markers: true,
  points: [point, { ...point, fret: 1, text: 'F', symbol: 'triangle' }] }
const read = (archive, bar = 0, beat = 0) => atDiagram(archive.current.tree, archive.current.score, { ...at, bar, beat })

it('keeps a diagram on its beat through detachment, undo and an archive round trip', () => {
  const archive = open(':1 0.1')
  const original = archive.current.bytes
  archive.edit(setDiagram(at, diagram))
  archive.edit(editMeasure(0, 'duplicate'))
  const second = { ...at, bar: 1 }
  const named = { ...diagram, name: '2마디', vertical: true }
  archive.edit(setDiagram(second, named))
  const copy = reopen(archive)
  expect(read(copy)).toEqual(diagram)
  expect(read(copy, 1)).toEqual(named)
  expect(scaleRows(copy.current.tree)).toHaveLength(2)
  archive.undo()
  expect(read(archive, 1)).toEqual(diagram)
  archive.redo()
  expect(read(archive, 1)).toEqual(named)
  archive.edit(setDiagram(second, null))
  archive.edit(deleteWritten(0, 0))
  expect(read(reopen(archive))).toBeUndefined()
  expect(zip.unzipSync(archive.current.bytes)[scalePath]).toBeUndefined()
  expect(read(open(original))).toBeUndefined()
})

it('keeps filtered copies separate and copies only the selected diagram between songs', () => {
  const archive = open(':2 0.1 r')
  archive.edit(setDiagram(at, diagram))
  const bars = copyWritten(archive.current, 0, 0)
  archive.edit(pasteWritten(bars, 1, { exclude: ['diagrams'] }))
  archive.edit(pasteWritten(bars, 2, { exclude: ['text'], times: 2 }))
  const copy = reopen(archive)
  expect([0, 1, 2, 3].map(i => read(copy, i))).toEqual([diagram, undefined, diagram, diagram])
  const clip = copyBeats(copy.current, at, at)
  copy.edit(cutBeats(at, at))
  expect(read(copy)).toBeUndefined()
  const target = open(':2 r r')
  target.edit(pasteBeats(clip, at, { mode: 'replace' }))
  expect(read(reopen(target))).toEqual(diagram)
  const piano = open('\\staff {score} \\tuning piano \\instrument 0 :4 c4')
  expect(() => piano.edit(pasteBeats(clip, at))).toThrow(/음계도/)
  expect(piano.canUndo).toBe(false)
  piano.edit(pasteBeats(clip, at, { mode: 'rhythm' }))
  expect(read(piano)).toBeUndefined()
})

it('attaches a scale only at the attack of a note split into tied beats', () => {
  const archive = open('\\ts 3 4 :1 0.1')
  archive.edit(setDiagram(at, diagram))
  archive.edit(rebarVoice(at, 0, 0))
  const copy = reopen(archive)
  expect(read(copy)).toEqual(diagram)
  expect(read(copy, 1)).toBeUndefined()
  expect(copy.current.score.tracks[0].staves[0].bars[1].voices[0].beats[0].notes[0].isTieDestination).toBe(true)
})

it('rejects duplicate positions, malformed labels and unreachable attachment IDs', () => {
  const source = open(':4 0.1')
  const original = source.current
  for (const points of [[point, point], [{ ...point, string: 0 }], [{ ...point, fret: 5 }],
    [{ ...point, ink: 'red' }], [{ ...point, text: '1234' }], [{ ...point, symbol: 'star' }]])
    expect(() => source.edit(setDiagram(at, { ...diagram, points }))).toThrow()
  expect(() => checkedDiagram({ ...diagram, name: ' ' })).toThrow()
  expect(source.current).toBe(original)
  expect(source.canUndo).toBe(false)
  const attach = list => zip.zipSync({ ...zip.unzipSync(original.bytes),
    [scalePath]: zip.strToU8(JSON.stringify(list)) }, { level: 0 })
  expect(() => open(attach([{ beat: '9999', diagram }]))).toThrow(/음계도/)
  source.edit(setDiagram(at, diagram))
  const row = scaleRows(source.current.tree)[0]
  expect(() => open(attach([row, row]))).toThrow(/음계도/)
})
