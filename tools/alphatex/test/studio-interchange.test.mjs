import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { studioCommand } from '../studio-command.mjs'

const xml = `<?xml version="1.0" encoding="UTF-8"?>
<score-partwise version="4.0">
  <part-list><score-part id="P1"><part-name>Test</part-name></score-part></part-list>
  <part id="P1"><measure number="1">
    <attributes><divisions>4</divisions><time><beats>4</beats><beat-type>4</beat-type></time>
      <clef><sign>G</sign><line>2</line></clef></attributes>
    <note><pitch><step>C</step><octave>4</octave></pitch><duration>16</duration><type>whole</type></note>
  </measure></part>
</score-partwise>`
for (const [name, text, pitch] of [['Test.MusicXML', xml, 60], ['Study.atex', ':1 0.1', 64]]) {
  test(name + ' keeps its original while the performance is copied to MIDI', async t => {
    const root = await mkdtemp(join(tmpdir(), 'masc-studio-interchange-'))
    t.after(() => rm(root, { recursive: true, force: true }))
    const data = Buffer.from(text).toString('base64')
    const { id, revision } = await studioCommand(root, { op: 'import', name, data })
    const project = await studioCommand(root, { op: 'open', id })
    assert.deepEqual(project.source, { name, data })
    assert.deepEqual(project.bars.map(bar => bar.index), [0])
    const copy = await studioCommand(root, { op: 'save-as', id, revision, format: 'midi', title: 'Copy' })
    assert.notEqual(copy.id, id)
    assert.equal(copy.kind, 'midi')
    assert.deepEqual(copy.tracks.flatMap(track => track.notes.map(note => note.pitch)), [pitch])
    assert.deepEqual(await studioCommand(root, { op: 'export', id, format: 'original' }), { name, data })
  })
}
