import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { exporter } from '@coderline/alphatab'
import { midiSourcePattern } from '../midi-source.mjs'
import { withScoreFiles } from '../score-archive.mjs'
import { expressionPath } from '../score-expression.mjs'
import { mixPath } from '../score-mix.mjs'
import { readScore } from '../score-reader.mjs'
import { studioCommand } from '../studio-command.mjs'
import { stringsFor } from '../studio-sheet.mjs'
import { zip } from './zip-fixture.mjs'

const point = { staff: 0, bar: 0, voice: 0, beat: 1, note: 0, offset: -120, duration: 50, db: -6 }

async function workspace(t) {
  const root = await mkdtemp(join(tmpdir(), 'masc-gp-sound-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const { score } = readScore(':4 r 7.3 r r')
  const file = Buffer.from(new exporter.Gp7Exporter().export(score))
  const name = 'Content/score.gpif'
  const text = await withScoreFiles(file, read => read(name))
  const mix = [{ track: 0, bar: 0, position: 0.5, value: 31, linear: false, kind: 'pan' }]
  const payload = expression => zip([
    { name, text }, { name: mixPath, text: JSON.stringify(mix), store: true },
    { name: expressionPath, text: JSON.stringify(expression), store: true },
    { name: 'Content/Other', text: 'unchanged', store: true },
  ]).toString('base64')
  const run = request => studioCommand(root, request)
  return { run, payload, create: data => run({ op: 'import', name: 'Sound.GP', gpCopy: true, data }) }
}

test('import, reopen and make a MIDI copy at the actual attack with the chosen TAB string', async t => {
  const { run, create, payload } = await workspace(t)
  const data = payload({ notes: [point], drums: [] })
  const { id, revision } = await create(data)
  const heard = midiSourcePattern((await run({ op: 'open', id })).midi)
  assert.deepEqual(heard.notes.map(n => [n.start, n.duration]), [[840, 480]])
  assert.ok(heard.events.some(e => e.kind === 'channel' && e.tick === 1920 &&
    (e.bytes[0] & 0xf0) === 0xb0 && e.bytes[1] === 10 && e.bytes[2] === 31))
  const fork = await run({ op: 'save-as', id, revision, format: 'midi', title: 'MIDI' })
  const editable = await run({ op: 'open', id: fork.id })
  const track = editable.tracks.find(part => part.notes.length)
  assert.deepEqual(track.notes.map(n => [n.tick, n.duration]), [[840, 480]])
  assert.equal(stringsFor(editable.sheet, track).get(track.notes[0].id), 3)
  assert.equal((await run({ op: 'export', id, format: 'original' })).data, data)
})

test('reject duplicate, missing, invalid and unplayable positions before creating a library entry', async t => {
  const { create, payload } = await workspace(t)
  for (const notes of [[point, point], ...[
    { offset: -961 }, { db: 16 }, { duration: 0 }, { duration: '80' }, { note: 1 }, { voice: -1 },
    { staff: 1 }, { bar: 1 }, { beat: 0 },
  ].map(edit => [{ ...point, ...edit }])]) {
    await assert.rejects(create(payload({ notes, drums: [] })))
  }
  await assert.rejects(create(payload({ notes: [], drums: [{ track: 0, mono: true, rows: [] }] })))
  await assert.rejects(create(payload(null)))
})
