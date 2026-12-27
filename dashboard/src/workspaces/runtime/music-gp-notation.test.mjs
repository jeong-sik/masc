// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { scoreSource } from '../../../../tools/alphatex/studio-web/score-formats.mjs'
import { setMark, setPitchCurve } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { attr, gpPlace, refs, one } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'

const address = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const fixture = () => {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString(String.raw`\track "Test" \instrument 25 :4 0.1 0.1 r r | 0.1 r r r`, new engine.Settings())
  return new engine.exporter.Gp7Exporter().export(input.readScore())
}
const beats = score => score.tracks[0].staves[0].bars[0].voices[0].beats
const read = data => engine.importer.ScoreLoader.loadScoreFromBytes(data, new engine.Settings())

it('selects the AlphaTex reader for a score shorter than a binary GP header', () => {
  const source = zip.strToU8(':1 0.1')
  for (const name of ['Study.atex', 'Study.ALPHATEX']) {
    const session = openGpArchive(scoreSource(name, source), { engine, zip })
    expect(beats(session.current.score)[0].notes[0].realValue).toBe(64)
    expect(session.converted).toBe(true)
  }
  expect(() => scoreSource('invalid.atex', new Uint8Array([0xff]))).toThrow()
  expect(scoreSource('Study.gp', source)).toBe(source)
})

it('keeps the standard kit when a short AlphaTex percussion score becomes GP', () => {
  const text = String.raw`\instrument percussion :1 38`
  const session = openGpArchive(scoreSource('Kit.atex', zip.strToU8(text)), { engine, zip })
  const [track] = read(session.current.bytes).tracks
  expect(track.staves[0].isPercussion).toBe(true)
  expect(track.playbackInfo.program).toBe(0)
})

it('opens a compressed MusicXML container as a GP copy without altering the original', () => {
  const xml = zip.strToU8(`<?xml version="1.0" encoding="UTF-8"?>
<score-partwise version="4.0">
  <part-list><score-part id="P1"><part-name>Test</part-name></score-part></part-list>
  <part id="P1"><measure number="1">
    <attributes><divisions>4</divisions><time><beats>4</beats><beat-type>4</beat-type></time>
      <clef><sign>G</sign><line>2</line></clef></attributes>
    <note><pitch><step>C</step><octave>4</octave></pitch><duration>16</duration><type>whole</type></note>
  </measure></part>
</score-partwise>`)
  const source = zip.zipSync({
    'META-INF/container.xml': zip.strToU8('<container><rootfiles><rootfile full-path="part.musicxml"/></rootfiles></container>'),
    'part.musicxml': xml,
  })
  const editor = openGpArchive(source, { engine, zip })
  expect(editor.converted).toBe(true)
  expect(beats(editor.current.score)[0].notes[0].realValue).toBe(60)
  editor.edit(setMark(address, 'Staccato', true))
  expect(beats(read(editor.current.bytes))[0].notes[0].isStaccato).toBe(true)
  expect([...zip.unzipSync(source)['part.musicxml']]).toEqual([...xml])
  expect(openGpArchive(editor.current.bytes, { engine, zip }).converted).toBe(false)
})

it('edits one occurrence of a reused beat and preserves opaque GP members and unrelated XML', () => {
  const files = zip.unzipSync(fixture()), path = 'Content/score.gpif'
  const doc = new DOMParser().parseFromString(zip.strFromU8(files[path]), 'application/xml')
  const list = doc.getElementsByTagName('Voice')[0].getElementsByTagName('Beats')[0]
  const ids = list.textContent.trim().split(/\s+/)
  ids[1] = ids[0]
  list.textContent = ids.join(' ')
  doc.documentElement.appendChild(doc.createElement('OtherEditor')).textContent = '그대로'
  files[path] = zip.strToU8(new XMLSerializer().serializeToString(doc))
  const opaque = new Uint8Array([0, 42, 255, 19])
  files['Content/Assets/extra.dat'] = opaque
  const source = zip.zipSync(files)
  const session = openGpArchive(source, { engine, zip })
  const old = session.current
  session.edit(setMark(address, 'PalmMuted', true))
  const after = beats(read(session.current.bytes))
  expect(after[0].notes[0].isPalmMute).toBe(true)
  expect(after[1].notes[0].isPalmMute).toBe(false)
  expect(beats(old.score)[0].notes[0].isPalmMute).toBe(false)
  expect(session.current.tree.root.getElementsByTagName('OtherEditor')[0].textContent).toBe('그대로')
  const result = zip.unzipSync(session.current.bytes)
  for (const key of Object.keys(files)) if (key !== path) expect(result[key]).toEqual(files[key])
  expect(session.dirty).toBe(true)
  session.undo()
  expect(session.current.bytes).toEqual(source)
  expect(session.dirty).toBe(false)
  expect(() => session.edit(setMark({ ...address, beat: 2 }, 'Muted', true))).toThrow(/음표/)
  expect(session.canRedo).toBe(true)
  session.redo()
  expect(beats(session.current.score)[0].notes[0].isPalmMute).toBe(true)
  session.saved(session.current.id)
  expect(session.dirty).toBe(false)
  session.undo()
  expect(session.dirty).toBe(true)
})

it('retains independent note flags, beat dynamics, a bend and the original fret after reimport', () => {
  const session = openGpArchive(fixture(), { engine, zip })
  for (const [key, value] of [['Staccato', true], ['Accent', '4'], ['AntiAccent', true],
    ['Vibrato', 'Slight'], ['LeftFingering', 'I'], ['Dynamic', 'FF'], ['PickStroke', 'Up']])
    session.edit(setMark(address, key, value))
  session.edit(setPitchCurve(address, false, { start: 0, peak: 4, end: 0, from: 40, to: 60 }))
  const [first, second] = beats(read(session.current.bytes))
  expect(first.notes[0]).toMatchObject({ fret: 0, isGhost: true, isStaccato: true,
    accentuated: engine.model.AccentuationType.Heavy, vibrato: engine.model.VibratoType.Slight,
    leftHandFinger: engine.model.Fingers.IndexFinger })
  expect(first.dynamics).toBe(engine.model.DynamicValue.FF)
  expect(first.pickStroke).toBe(engine.model.PickStroke.Up)
  expect(first.notes[0].bendPoints.map(point => point.value)).toContain(4)
  expect(second.notes[0].isGhost).toBe(false)
  const played = midiSourcePattern(importMidiSource(session.performance().bytes))
  expect(played.events.some(e => e.kind === 'channel' && e.bytes[0] >> 4 === 14 && e.bytes[2] !== 64)).toBe(true)
  const same = session.current
  expect(() => session.edit(setPitchCurve(address, false, { start: 0, peak: 1, end: 2, from: 80, to: 40 }))).toThrow()
  expect(session.current).toBe(same)
  session.edit(setMark(address, 'Accent', ''))
  expect(beats(session.current.score)[0].notes[0].isStaccato).toBe(true)
})

it('rejects a broken reference or an ambiguous score file before publishing an edit', () => {
  const session = openGpArchive(fixture(), { engine, zip })
  const { tree, score } = session.current
  const { pulse, head } = gpPlace(tree, score, address)
  expect(refs(pulse, 'Notes')).toContain(attr(head, 'id'))
  expect(() => session.edit(draft => one(draft.masters[0], 'Bars').textContent = '99999')).toThrow()
  expect(session.canUndo).toBe(false)
  const files = zip.unzipSync(fixture())
  expect(() => openGpArchive(zip.zipSync({ ...files, 'Alt/score.gpif': files['Content/score.gpif'] }),
    { engine, zip })).toThrow(/하나/)
})
