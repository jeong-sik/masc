import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { studioCommand } from '../studio-command.mjs'
import { readScore } from '../score-reader.mjs'
import { exporter } from '@coderline/alphatab'
import { zip } from './zip-fixture.mjs'
import { mixPath } from '../score-mix.mjs'
import { midiSourcePattern } from '../midi-source.mjs'
import { withScoreFiles } from '../score-archive.mjs'

const xml = `<?xml version="1.0" encoding="UTF-8"?>
<score-partwise version="4.0">
  <part-list><score-part id="P1"><part-name>Test</part-name></score-part></part-list>
  <part id="P1"><measure number="1">
    <attributes><divisions>4</divisions><time><beats>4</beats><beat-type>4</beat-type></time>
      <clef><sign>G</sign><line>2</line></clef></attributes>
    <note><pitch><step>C</step><octave>4</octave></pitch><duration>16</duration><type>whole</type></note>
  </measure></part>
</score-partwise>`

test('reopening a Studio GP copy restores actual MIDI controller changes from its archive', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-gp-mixer-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const { score } = readScore(':4 0.1 r 0.1 r')
  const file = Buffer.from(new exporter.Gp7Exporter().export(score))
  const name = 'Content/score.gpif'
  const text = await withScoreFiles(file, read => read(name))
  const row = { track: 0, bar: 0, position: 0.5, value: 31, linear: false, kind: 'pan' }
  const payload = points => zip([{ name, text }, { name: mixPath, text: JSON.stringify(points) }]).toString('base64')
  const create = data => studioCommand(root, { op: 'import', name: 'Mix.gp', gpCopy: true, data })
  await assert.rejects(create(payload([{ ...row, bar: 2 }])))
  const data = payload([row])
  const { id } = await create(data)
  const result = await studioCommand(root, { op: 'open', id })
  assert.equal(result.source.data, data)
  const events = midiSourcePattern(result.midi).events
  assert.ok(events.some(e => e.tick === 1920 && e.kind === 'channel'
    && (e.bytes[0] & 0xf0) === 0xb0 && e.bytes[1] === 10 && e.bytes[2] === 31))
})

test('only a GP copy accepts written harmony and maps the choice onto every performance', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-gp-harmony-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const run = request => studioCommand(root, request)
  const { score } = readScore(':1 0.1 | 0.1')
  score.masterBars[0].isRepeatStart = true
  score.masterBars[1].repeatCount = 2
  const data = Buffer.from(new exporter.Gp7Exporter().export(score)).toString('base64')
  const original = { op: 'import', name: 'Study.gp', data }
  const choice = { tonic: 'C', scale: 'dorian', chord: 'Cm7' }
  const row = { index: 1, ...choice }
  const save = { ...original, gpCopy: true, gpHarmony: [row] }
  await assert.rejects(run({ ...original, gpHarmony: [row] }))
  for (const gpHarmony of [[row, row], [{ ...row, index: 4 }], [{ ...row, chord: 'unknown' }], [{ ...row, scale: '1 5 4' }]])
    await assert.rejects(run({ ...save, gpHarmony }))
  assert.equal((await run({ op: 'list' })).projects.length, 0)
  for (const harmony of [choice, { ...choice, scale: '1 2 b3 4 5 b7' }]) {
    const { id } = await run({ ...save, gpHarmony: [{ index: row.index, ...harmony }] })
    const project = await run({ op: 'open', id })
    assert.deepEqual(project.bars.map(bar => bar.index), [0, 1, 0, 1])
    assert.deepEqual(project.sheet.sections, project.bars.filter(bar => bar.index === row.index)
      .map(bar => ({ startTick: bar.tick, endTick: bar.end, ...harmony })))
    assert.equal(project.source.data, data)
  }
})

test('the library can reopen each saved GP copy by its own title without renaming the score', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-studio-gp-copy-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const run = request => studioCommand(root, request)
  const save = async fret => {
    const { score } = readScore(String.raw`\title "Study" . :1 ${fret}.1`)
    const data = Buffer.from(new exporter.Gp7Exporter().export(score)).toString('base64')
    await run({ op: 'import', name: 'Study.gp', data, ...(fret ? { gpCopy: true } : {}) })
    return data
  }
  const original = await save(0)
  const first = await save(2)
  const second = await save(4)
  const { projects } = await run({ op: 'list' })
  assert.equal(projects.length, 3)
  for (const [title, data] of [['Study', original], ['Study (GP 사본 1)', first], ['Study (GP 사본 2)', second]]) {
    const { id } = projects.find(project => project.title === title)
    const project = await run({ op: 'open', id })
    assert.equal(project.title, title)
    assert.equal(project.source.data, data)
    assert.equal(readScore(Buffer.from(project.source.data, 'base64')).score.title, 'Study')
  }
  await assert.rejects(run({ op: 'import', gpCopy: true, name: 'Study.mid', data: first }), /GP/)
})

test('the project list and part names retain authored spacing in plain and compressed MusicXML', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-studio-mxl-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const title = 'A & B\u00a0<연습>  1', part = 'Lead\u00a0& Bass'
  const score = xml.replace('<part-list>',
    '<work><work-title>A &amp; B&#160;&lt;연습&gt;  1</work-title></work><movement-title>Movement 1</movement-title><part-list>')
    .replace('<part-name>Test', '<part-name><![CDATA[Lead\u00a0& Bass]]>')
  const container = { name: 'META-INF/container.xml',
    text: '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>' +
      '<rootfile full-path="folder/part.musicxml"/></rootfiles></container>' }
  const entry = { name: 'folder/part.musicxml', text: score }
  for (const [name, bytes] of [['source.xml', Buffer.from(score)], ['copy.mxl', zip([entry, container])]]) {
    const data = bytes.toString('base64')
    const { id } = await studioCommand(root, { op: 'import', name, data })
    const reopened = await studioCommand(root, { op: 'open', id })
    assert.equal(reopened.title, title)
    assert.equal(reopened.tracks[0].name, part)
    assert.equal((await studioCommand(root, { op: 'list' })).projects.find(item => item.id === id).title, title)
    assert.deepEqual(reopened.source, { name, data })
  }
  for (const entries of [[container], [entry, container, entry], [{ ...entry, checksum: 1 }, container]]) {
    await assert.rejects(studioCommand(root, { op: 'import', name: 'broken.mxl', data: zip(entries).toString('base64') }))
  }
  assert.equal((await studioCommand(root, { op: 'list' })).projects.length, 2)
})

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
