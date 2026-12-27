// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { editPitch, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { setMeasure, setBeatText, setCredits } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { compareWrittenScore, exportMusicXml } from '../../../../tools/alphatex/studio-web/musicxml-export.mjs'

const start = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
function fixture() {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString(String.raw`\track "Test" \instrument 25 :4 0.1 0.1 r r | 0.1 r r r
    \track "Low" \instrument 33 :4 0.4 r r r | r r r r`, new engine.Settings())
  return openGpArchive(new engine.exporter.Gp7Exporter().export(input.readScore()), { engine, zip })
}
const read = data => engine.importer.ScoreLoader.loadScoreFromBytes(data, new engine.Settings())

function parseXml(bytes) {
  const document = new DOMParser().parseFromString(zip.strFromU8(bytes), 'application/xml')
  expect(document.querySelector('parsererror')).toBeNull()
  return document
}

function unpackScore(bytes) {
  const entries = zip.unzipSync(bytes)
  expect(Object.keys(entries)[0]).toBe('mimetype')
  expect(new DataView(bytes.buffer, bytes.byteOffset).getUint16(8, true)).toBe(0)
  const container = parseXml(entries['META-INF/container.xml'])
  const path = container.querySelector('rootfiles > rootfile')?.getAttribute('full-path')
  expect(path).toBeTruthy()
  expect(Object.hasOwn(entries, path)).toBe(true)
  return entries[path]
}

it.each([false, true])('retains the written parts, both voices and a tied chord in MusicXML (compressed %s)', compressed => {
  const editor = fixture()
  const title = 'A & B\u00a0<연습>  1'
  editor.edit(setCredits({ Title: title }))
  editor.edit(setMeasure(start, { start: true }))
  editor.edit(setMeasure({ ...start, bar: 1 }, { times: 2 }))
  editor.edit(editPitch(start, 'add', { string: 2, fret: 5 }))
  editor.edit(tieForward(start))
  editor.edit(setBeatText(start, '조금씩', '음'))
  editor.edit(setMark(start, 'PalmMuted', true))
  editor.edit(editBeat(start, 'voice', { duration: 'Half' }))
  editor.edit(editPitch({ ...start, voice: 1 }, 'add', { string: 6, fret: 0 }))
  const source = editor.current
  const bytes = exportMusicXml(source.score, { engine, zip, compressed })
  const scoreBytes = compressed ? unpackScore(bytes) : bytes
  const xml = parseXml(scoreBytes)
  // Preserve the author's spaces and escaped text in the document itself.
  expect(xml.querySelector('score-partwise > work > work-title')?.textContent).toBe(title)
  const target = read(bytes)
  expect(target.tracks).toHaveLength(2)
  expect(target.masterBars).toHaveLength(2)
  expect(target.masterBars[1].repeatCount).toBe(2)
  const first = target.tracks[0].staves[0].bars[0]
  expect(first.voices[1].beats[0].notes[0].realValue).toBe(40)
  expect(first.voices[0].beats[0].notes[0]).toMatchObject({ isPalmMute: true, isTieOrigin: true })
  expect(first.voices[0].beats[0].notes[1].fret).toBe(5)
  expect(first.voices[0].beats[0].lyrics).toEqual(['음'])
  // alphaTab displays work titles with non-breaking spaces.
  expect(target.title).toBe(title.replaceAll(' ', '\u00a0'))
  const copy = openGpArchive(bytes, { engine, zip })
  expect(copy.current.score.title).toBe(title)
  expect(read(copy.current.bytes).title).toBe(title)
  expect(editor.current).toBe(source)
  if (compressed) expect(read(scoreBytes).tracks[1].name).toBe('Low')
})

it('preserves tuplets without converting grace time to note lengths and reports a changed note', () => {
  const editor = fixture()
  for (const beat of [0, 1, 2]) editor.edit(editBeat({ ...start, beat }, 'rhythm',
    { duration: 'Eighth', numerator: 3, denominator: 2 }))
  const original = editor.current.score
  const bytes = exportMusicXml(original, { engine, zip, compressed: false })
  const actual = read(bytes)
  expect(actual.tracks[0].staves[0].bars[0].voices[0].beats[1].displayStart).toBe(320)
  editor.edit(editPitch(start, 'move', { string: 1, fret: 7 }))
  expect(() => compareWrittenScore(editor.current.score, actual)).toThrow(/1마디/)
  expect(editor.current.score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0].fret).toBe(7)
})
