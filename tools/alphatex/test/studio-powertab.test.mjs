import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { playScore } from '../score-midi.mjs'
import { studioCommand } from '../studio-command.mjs'
import { stringsFor } from '../studio-sheet.mjs'
import { powerTabFixture } from './powertab-fixture.mjs'

async function workspace(t) {
  const root = await mkdtemp(join(tmpdir(), 'studio-powertab-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  return request => studioCommand(root, request)
}

const encode = bytes => Buffer.from(bytes).toString('base64')
const decode = file => Buffer.from(file.data, 'base64')
const timings = midi => midiSourcePattern(midi).notes.map(n => [n.start, n.pitch, n.duration])
// Same pitch on the second and first strings. Only the notation retains
// the choice of string, so MIDI alone cannot reconstruct this passage.
const original = () => ({
  name: '연습 v1.PTB',
  data: encode(powerTabFixture({ title: 'Study', guitar: { capo: 2,
    systems: [{ upper: [{ at: 0, duration: 4, notes: [{ packed: 0x25 }] }] }, {}],
  } })),
})

for (const [firstBar, next] of [['pickup', 960], ['full', 3840]]) {
  test('keeps the PTB and its ' + firstBar + ' decision across Studio edits, copies and exports', async t => {
    const run = await workspace(t), file = original()
    const imported = await run({ op: 'import', ...file, firstBar })
    const { id, revision } = imported
    const expected = [[0, 66, 960], [next, 66, 960]]
    const check = project => {
      assert.equal(project.kind, 'gp')
      assert.deepEqual(project.source, file)
      assert.equal(project.firstBar, firstBar)
      assert.equal(project.gpSource.name, '연습 v1.gp')
      assert.ok(project.warnings.some(w => w.includes('PowerTab')))
      assert.deepEqual(project.bars.map(b => b.tick), [0, next])
      assert.deepEqual(timings(project.midi), expected)
      const { midi, score } = playScore(decode(project.gpSource))
      assert.equal(score.title, 'Study')
      assert.equal(score.masterBars[0].isAnacrusis, firstBar === 'pickup')
      assert.deepEqual(timings(midi), expected)
      const [staff] = score.tracks[0].staves
      assert.equal(staff.capo, 2)
      assert.deepEqual(staff.bars.map(bar => bar.voices[0].beats[0].notes[0].string), [5, 6])
    }
    check(imported)
    check(await run({ op: 'open', id }))
    const stored = await run({ op: 'save', id, revision, parts: [] })
    check(stored)
    const copy = await run({ op: 'save-as', id, revision: stored.revision, title: 'Second' })
    assert.notEqual(copy.id, id)
    check(await run({ op: 'open', id: copy.id }))
    assert.deepEqual(await run({ op: 'export', id: copy.id, format: 'original' }), file)
    const gp = await run({ op: 'export', id, format: 'gp' })
    assert.equal(gp.name, '연습 v1.gp')
    const independent = await run({ op: 'import', ...gp, gpCopy: true })
    assert.notEqual(independent.id, id)
    assert.deepEqual(independent.source, gp)
    assert.equal(independent.gpSource, undefined)
    assert.equal(independent.firstBar, undefined)
    assert.deepEqual(timings(independent.midi), expected)
    const midi = await run({ op: 'export', id, format: 'midi' })
    assert.deepEqual(timings(importMidiSource(decode(midi))), expected)

    const editable = await run({ op: 'save-as', id, revision: stored.revision, format: 'midi', title: 'Editable' })
    assert.equal(editable.kind, 'midi')
    assert.equal(editable.source.name, '연습 v1.mid')
    assert.equal(editable.gpSource, undefined)
    assert.deepEqual(editable.warnings, imported.warnings)
    const track = editable.tracks.find(t => t.notes.length)
    const positions = stringsFor(editable.sheet, track)
    assert.deepEqual(track.notes.map(n => positions.get(n.id)), [2, 1])
    const changed = await run({ op: 'save', id: editable.id, revision: editable.revision,
      edits: [{ kind: 'change', id: track.notes[0].id, pitch: 67 }] })
    assert.deepEqual(changed.tracks.flatMap(t => t.notes.map(n => n.pitch)), [67, 66])
    assert.deepEqual(await run({ op: 'export', id, format: 'original' }), file)
    check(await run({ op: 'open', id }))
  })
}

test('requires a decision before publishing and never treats a damaged PTB as a different score', async t => {
  const run = await workspace(t), file = original()
  await assert.rejects(run({ op: 'import', ...file }), {
    code: 'PTB_FIRST_BAR', usedTicks: 960, fullTicks: 3840, studioSaveDisposition: 'rejected',
  })
  for (const fields of [
    { firstBar: 'guess' }, { firstBar: null }, { firstBar: 'full', gpCopy: true },
    { data: encode(decode(file).subarray(0, -1)) }, { data: encode(':1 0.1') },
    { name: 'Instead.gp', gpCopy: true }, { name: 'Instead.atex', data: encode(':1 0.1'), firstBar: 'pickup' },
    { name: 'Instead.pt2' }, { name: 'Instead.tef' },
  ]) await assert.rejects(run({ op: 'import', ...file, ...fields }), { studioSaveDisposition: 'rejected' })
  assert.deepEqual((await run({ op: 'list' })).projects, [])
})

test('refuses stale pickup decisions before publishing full or empty first measures', async t => {
  const run = await workspace(t)
  const short = [{ at: 0, duration: 4, notes: [{ packed: 0 }] }]
  for (const source of [
    { guitar: { systems: [{ upper: [] }, {}] } },
    { guitar: { systems: [{ upper: short }] }, bass: true },
    { guitar: { decorations: true }, bass: true },
  ]) {
    const data = encode(powerTabFixture(source))
    for (const firstBar of ['full', 'pickup']) {
      await assert.rejects(run({ op: 'import', name: 'Study.ptb', data, firstBar }), {
        message: /첫 마디가 비었거나 이미 차/, studioSaveDisposition: 'rejected',
      })
    }
  }
  assert.deepEqual((await run({ op: 'list' })).projects, [])
})

test('does not silently drop added parts or override the first bar on a later revision', async t => {
  const run = await workspace(t)
  const file = { name: 'Both.ptb', data: encode(powerTabFixture({ bass: true, guitar: { decorations: true } })) }
  const project = await run({ op: 'import', ...file })
  const { id, revision } = project
  assert.equal(project.firstBar, undefined)
  assert.deepEqual(project.tracks.map(t => t.name), ['Guitar', 'Bass'])
  assert.ok(project.warnings.some(w => w.includes('셈여림')))
  const parts = [{ id: 'new', channel: 4, name: 'Extra', notes: [{ tick: 0, duration: 960, pitch: 60, velocity: 96 }] }]
  const saved = await run({ op: 'save', id, revision, parts })
  assert.deepEqual(saved.source, file)
  assert.deepEqual(saved.parts, parts)
  await assert.rejects(run({ op: 'export', id, format: 'gp' }), /MIDI/)
  await assert.rejects(run({ op: 'save', id, revision: saved.revision, firstBar: 'pickup' }), { studioSaveDisposition: 'rejected' })
  assert.deepEqual(await run({ op: 'export', id, format: 'original' }), file)
  assert.equal((await run({ op: 'open', id })).revision, saved.revision)
})
