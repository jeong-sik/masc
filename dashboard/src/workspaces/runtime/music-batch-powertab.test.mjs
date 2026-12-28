// @vitest-environment jsdom
import { expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { powerTabFixture } from '../../../../tools/alphatex/test/powertab-fixture.mjs'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { importAsciiTab } from '../../../../tools/alphatex/studio-web/ascii-tab.mjs'
import { convertScore } from '../../../../tools/alphatex/studio-web/batch-convert.mjs'
import { pickScores } from '../../../../tools/alphatex/studio-web/batch-files.mjs'
import { convertBatch } from '../../../../tools/alphatex/studio-web/batch-run.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { editPitch, noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { powerTabPreview, scoreExtensions, scoreSource } from '../../../../tools/alphatex/studio-web/score-formats.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const convert = (bytes, target, firstBar) => convertScore({ engine, zip, name: 'Test.PTB', bytes, target, firstBar })
const short = () => powerTabFixture({ guitar: { systems: [{ upper: [{ at: 0, duration: 4, notes: [{ packed: 2 }] }] }, {}] } })
const file = (name, bytes) => ({ name, size: bytes.length, webkitRelativePath: 'folder/' + name,
  arrayBuffer: vi.fn(async () => bytes.slice().buffer) })
const batch = (files, chooseFirstBar, signal = new AbortController().signal) =>
  convertBatch({ files, target: 'gp', signal, chooseFirstBar, progress() {} },
    { notationEngine: engine, loadScoreArchive: async () => zip })

function unzip(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(new Uint8Array(reader.result))
    reader.onerror = () => reject(reader.error)
    reader.readAsArrayBuffer(blob)
  }).then(bytes => zip.unzipSync(bytes))
}

it('checks both scores before asking about a pickup without running a GP exporter', () => {
  const settingsOnly = { Settings: engine.Settings }
  const content = short(), before = content.slice()
  const question = { code: 'PTB_FIRST_BAR', usedTicks: 960, fullTicks: 3840 }
  expect(powerTabPreview(settingsOnly, content)).toMatchObject(question)
  expect(() => convert(content, 'gp')).toThrow(expect.objectContaining(question))
  expect(() => convert(content, 'gp', 'automatic')).toThrow()
  expect(() => powerTabPreview(settingsOnly, content.subarray(0, -1))).toThrow(/PowerTab/)
  expect(powerTabPreview(settingsOnly, powerTabFixture({ bass: true }))).toBeNull()
  const bytes = scoreSource('Sketch.ptb', content, { engine, firstBar: 'pickup' })
  const editor = open(bytes)
  expect(editor.current.score.masterBars[0].isAnacrusis).toBe(true)
  expect(noteAt(editor.current.score, at).realValue).toBe(66)
  editor.edit(editPitch(at, 'move', { string: 1, fret: 4 }))
  expect(noteAt(open(editor.current.bytes).current.score, at).realValue).toBe(68)
  expect(noteAt(open(bytes).current.score, at).realValue).toBe(66)
  expect(content).toEqual(before)
})

it.each(['gp', 'musicxml', 'mxl', 'atex', 'txt', 'mid'])('reads the resulting %s and preserves the PTB input', target => {
  const source = powerTabFixture({ title: 'Study', guitar: {
    systems: [{ upper: [{ at: 0, duration: 1, notes: [{ packed: 3 }] }] }],
  } })
  const before = source.slice()
  const { files, warnings } = convert(source, target)
  expect(warnings.some(message => message.includes('PowerTab'))).toBe(true)
  expect(files.map(f => f.suffix)).toEqual([target === 'txt' ? '-1.txt' : '.' + target])
  const [{ bytes }] = files
  if (target === 'mid') {
    const pattern = midiSourcePattern(importMidiSource(bytes))
    expect(pattern.notes.map(n => [n.start, n.pitch, n.duration])).toEqual([[0, 67, 3840]])
  } else {
    const score = target === 'txt' ? importAsciiTab(zip.strFromU8(bytes), { engine }).score
      : open(scoreSource('copy.' + target, bytes)).current.score
    expect(score.title).toBe('Study')
    expect(noteAt(score, at)).toMatchObject({ string: 6, fret: 3, realValue: 67 })
  }
  expect(source).toEqual(before)
})

it('asks per file, reports a skipped and a malformed file, and writes both decisions to the ZIP', async () => {
  const files = [file('Pick.PTB', short()), file('Skip.ptb', short()), file('Bad.ptb', zip.strToU8(':1 0.1')),
    file('Full.ptb', short()), file('Both.ptb', powerTabFixture({ guitar: { decorations: true }, bass: true }))]
  expect(pickScores(files, { recursive: true, extensions: scoreExtensions }).selected).toEqual(files)
  const choose = vi.fn().mockResolvedValueOnce('pickup').mockResolvedValueOnce(null).mockResolvedValueOnce('full')
  const { blob, results } = await batch(files, choose)
  expect(choose.mock.calls.map(([q]) => [q.path, q.usedTicks, q.fullTicks])).toEqual([
    ['folder/Pick.PTB', 960, 3840], ['folder/Skip.ptb', 960, 3840], ['folder/Full.ptb', 960, 3840],
  ])
  for (const f of files) expect(f.arrayBuffer).toHaveBeenCalledOnce()
  expect(results[1]).toMatchObject({ outputs: [], error: expect.any(String) })
  expect(results[2]).toMatchObject({ outputs: [], error: expect.any(String) })
  expect(results[4].warnings.some(w => w.includes('셈여림'))).toBe(true)
  const entries = await unzip(blob)
  expect(JSON.parse(zip.strFromU8(entries['conversion-report.json'])).results).toEqual(results)
  expect(open(entries['folder/Both.gp']).current.score.tracks.map(t => t.name)).toEqual(['Guitar', 'Bass'])
  for (const [name, start] of [['Pick', 960], ['Full', 3840]]) {
    const editor = open(entries['folder/' + name + '.gp'])
    expect(editor.performance().bars[1].tick).toBe(start)
  }
})

it('does not guess a missing first bar choice or read another file after cancellation', async () => {
  const source = file('Short.ptb', short())
  const skipped = await batch([source])
  expect(skipped.blob).toBeNull()
  expect(skipped.results[0]).toMatchObject({ outputs: [], error: expect.any(String) })
  const controller = new AbortController(), next = file('Next.ptb', powerTabFixture())
  await expect(batch([source, next], async () => {
    controller.abort()
    return 'full'
  }, controller.signal)).rejects.toMatchObject({ name: 'AbortError' })
  expect(next.arrayBuffer).not.toHaveBeenCalled()
})
