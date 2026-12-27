// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { convertScore } from '../../../../tools/alphatex/studio-web/batch-convert.mjs'
import { importAsciiTab } from '../../../../tools/alphatex/studio-web/ascii-tab.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setCredits, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { parseAlphaTex, scoreSource } from '../../../../tools/alphatex/studio-web/score-formats.mjs'
import { importMidiSource, midiSourceInfo, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'

const open = source => openGpArchive(source, { engine, zip })
const convert = (name, bytes, target) => convertScore({ name, bytes, target, engine, zip })
const note = score => score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0]
const lead = '\\track "Lead" \\instrument 25 :1 3.1'
const title = '한 음 & A  B'
function fixture(source = lead) {
  const editor = open(source)
  editor.edit(setCredits({ Title: title }))
  return editor
}

it.each(['7.0', '8.0'])('copies GP %s including opaque members without passing it through the GP writer', version => {
  const members = zip.unzipSync(fixture().current.bytes)
  members.VERSION = zip.strToU8(version)
  members['Content/Assets/other.dat'] = Uint8Array.of(0, 1, 255)
  const source = zip.zipSync(members)
  const original = source.slice()
  const { files, warnings } = convert('Other name.GP', source, 'gp')
  expect(files.map(item => item.suffix)).toEqual(['.gp'])
  expect(warnings).toEqual([])
  expect(files[0].bytes).toEqual(original)
  expect(source).toEqual(original)
  const { score } = open(files[0].bytes).current
  expect(score.title).toBe(title)
  expect(note(score).realValue).toBe(67)
})

it('keeps the selected bytes across windows and rejects non-byte inputs', () => {
  const frame = document.createElement('iframe')
  document.body.append(frame)
  try {
    const payload = zip.strToU8(':1 0.1')
    const storage = new frame.contentWindow.Uint8Array(payload.length + 2).fill(255)
    storage.set(payload, 1)
    const input = storage.subarray(1, -1)
    const result = convert('test.atex', input, 'musicxml')
    expect(note(open(result.files[0].bytes).current.score).realValue).toBe(64)
    expect(storage[0]).toBe(255)
    expect(storage.at(-1)).toBe(255)
    for (const wrong of [new Int8Array(input), new Uint16Array(input), new DataView(input.buffer), [...input]])
      expect(() => convert('test.atex', wrong, 'gp')).toThrow()
  } finally { frame.remove() }
})

it.each(['.atex', '.ALPHATEX'])('recognizes short %s input and creates an editable GP copy', extension => {
  const { files, warnings } = convert('short' + extension, zip.strToU8(':1 0.1'), 'gp')
  const editor = open(files[0].bytes)
  expect(editor.converted).toBe(false)
  expect(note(editor.current.score).realValue).toBe(64)
  expect(warnings.length).toBeGreaterThan(0)
  editor.edit(setCredits({ Title: title }))
  expect(open(editor.current.bytes).current.score.title).toBe(title)
})

it.each(['musicxml', 'mxl'])('checks the original title, pitch and fingering through %s and back to GP', target => {
  const editor = fixture()
  const heading = title + '\u00a0<연습>'
  editor.edit(setCredits({ Title: heading }))
  const before = editor.current.bytes.slice()
  const { files, warnings } = convert('part.gp', editor.current.bytes, target)
  expect(files.map(item => item.suffix)).toEqual(['.' + target])
  expect(warnings.length).toBeGreaterThan(0)
  const reader = open(files[0].bytes)
  expect(reader.current.score.title).toBe(heading)
  expect(note(reader.current.score)).toMatchObject({ fret: 3, string: 6, realValue: 67 })
  for (const name of target === 'mxl' ? ['part.mxl'] : ['part.xml', 'part.MusicXML']) {
    const copy = convert(name, files[0].bytes, 'gp')
    const gp = open(copy.files[0].bytes)
    expect(gp.converted).toBe(false)
    expect(gp.current.score.title).toBe(heading)
    expect(note(gp.current.score).fret).toBe(3)
  }
  expect(editor.current.bytes).toEqual(before)
})

it('reads exported AlphaTex and rejects a writer that changes the title or a fret', () => {
  const bytes = fixture().current.bytes
  const { files, warnings } = convert('piece.gp', bytes, 'atex')
  expect(warnings.length).toBeGreaterThan(0)
  expect(files.map(item => item.suffix)).toEqual(['.atex'])
  const score = parseAlphaTex(engine, scoreSource('copy.atex', files[0].bytes))
  expect(score.title).toBe(title)
  expect(note(score)).toMatchObject({ fret: 3, string: 6, realValue: 67 })
  for (const output of [lead, '\\title "' + title + '" \\track "Lead" \\instrument 25 :1 4.1']) {
    class ChangedExporter { export() { return zip.strToU8(output) } }
    const altered = { ...engine, exporter: { ...engine.exporter, AlphaTexExporter: ChangedExporter } }
    expect(() => convertScore({ name: 'piece.gp', bytes, target: 'atex', engine: altered, zip })).toThrow()
  }
  expect(note(open(bytes).current.score).fret).toBe(3)
})

it('exports expanded MIDI in performance order and keeps the two written bars in the source', () => {
  const editor = fixture(lead + ' | :1 0.1')
  const pos = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
  editor.edit(setMeasure(pos, { start: true }))
  editor.edit(setMeasure({ ...pos, bar: 1 }, { times: 2 }))
  const { files, warnings } = convert('part.gp', editor.current.bytes, 'mid')
  expect(files.map(item => item.suffix)).toEqual(['.mid'])
  expect(warnings.length).toBeGreaterThan(0)
  const midi = importMidiSource(files[0].bytes)
  expect(midiSourceInfo(midi).tracks.map(track => track.name)).toEqual(['Lead'])
  const played = midiSourcePattern(midi)
  expect(played.notes.map(n => [n.start, n.pitch])).toEqual([[0, 67], [3840, 64], [7680, 67], [11520, 64]])
  expect(open(editor.current.bytes).current.score.masterBars).toHaveLength(2)
})

it('numbers TAB files by source track, skips drums and refuses a result with no eligible tracks', () => {
  const drums = '\\track "Kit" \\instrument percussion :1 38'
  const source = fixture([lead, drums, '\\track "Bass" \\instrument 33 :1 0.4'].join('\n')).current.bytes
  const { files, warnings } = convert('mixed.gp', source, 'txt')
  expect(files.map(item => item.suffix)).toEqual(['-1.txt', '-3.txt'])
  expect(warnings.some(message => message.includes('2번 트랙'))).toBe(true)
  const scores = files.map(file => importAsciiTab(zip.strFromU8(file.bytes), { engine }).score)
  expect(scores.map(score => score.title)).toEqual([title, title])
  expect(scores.map(score => note(score).realValue)).toEqual([67, 28])
  expect(() => convert('kit.gp', fixture(drums).current.bytes, 'txt')).toThrow()
})

it('rejects invalid files, mislabeled containers and unsupported input or output, then converts the next file', () => {
  const original = fixture().current.bytes
  for (const name of ['test.gp1', 'test.gp2', 'test.mid', 'test.txt', 'test.unknown', 'no-extension'])
    expect(() => convert(name, original, 'gp')).toThrow()
  expect(() => convert('test.gp', original, 'wav')).toThrow()
  expect(() => convert('test.mxl', original, 'gp')).toThrow()
  expect(() => convert('test.gp', zip.zipSync({ data: Uint8Array.of(1) }), 'gp')).toThrow()
  expect(() => convert('test.atex', Uint8Array.of(255), 'gp')).toThrow()
  expect(() => convert('test.atex', zip.strToU8('  '), 'gp')).toThrow()
  expect(() => convert('test.gp', new Uint8Array(), 'gp')).toThrow()
  for (const name of ['test.xml', 'test.gpx', 'test.gp3', 'test.gp4', 'test.gp5'])
    expect(() => convert(name, zip.strToU8(lead), 'gp')).toThrow()
  const copy = convert('next.gp', original, 'gp')
  expect(note(open(copy.files[0].bytes).current.score).realValue).toBe(67)
})
