import test from 'node:test'
import assert from 'node:assert/strict'
import { basename, join } from 'node:path'
import { readFile, writeFile, rm, mkdtemp } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { studioCommand } from '../studio-command.mjs'
import { loadSubstituted } from './helpers/substituted-module.mjs'
import { cubaseProject, uint } from './cubase-fixture.mjs'

async function tuiCommandsWithUnavailableLog() {
  const events = []
  const commands = await loadSubstituted(new URL('../studio-tui-commands.mjs', import.meta.url), {
    basename, readFile, recordStudioDiagnostic: async (...event) => {
      await new Promise(resolve => setImmediate(resolve))
      events.push(event)
      throw new Error('Diagnostic store is unavailable')
    },
  })
  return { ...commands, events }
}

test('a TUI CPR attempt keeps its read or parse error, and omits cancelled reads from Lane events', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-cpr-diagnostics-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const path = join(root, 'private.cpr')
  const { readStudioCpr, events } = await tuiCommandsWithUnavailableLog()
  await assert.rejects(readStudioCpr(root, path), { code: 'ENOENT' })
  assert.deepEqual(events, [[root, 'tui', 'cpr_open', 'error', 'read_failed']])
  await writeFile(path, 'bad file')
  await assert.rejects(readStudioCpr(root, path), { code: 'invalid_container' })
  await assert.rejects(readStudioCpr(root, path, AbortSignal.abort()), { name: 'AbortError' })
  assert.deepEqual(events, [
    [root, 'tui', 'cpr_open', 'error', 'read_failed'],
    [root, 'tui', 'cpr_open', 'error', 'invalid_container'],
  ])
})

test('a TUI CPR open reports a whole project, unread events and unread tracks apart', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-cpr-outcomes-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const { readStudioCpr, events } = await tuiCommandsWithUnavailableLog()
  const projects = {
    whole: w => { w.a.put(uint(1)); w.track('MMarkerTrackEvent', 'Markers', [() => w.marker('MMarkerEvent', 'Verse', 1, 0, 0)]) },
    // Chord events are not read yet.
    chords: w => { w.a.put(uint(1)); w.track('MChordTrackEvent', 'Chords', [() => w.a.object('MChordEvent', () => w.place(0, 1920))], 'MChordTrackNode') },
    // A track named twice ends the track list.
    tracks: w => { w.a.put(uint(2)); w.a.ref(w.track('MMarkerTrackEvent', 'Markers', [])) },
  }
  for (const [name, tracks] of Object.entries(projects)) {
    const path = join(root, name + '.cpr')
    await writeFile(path, cubaseProject(4, {}, tracks))
    await readStudioCpr(root, path)
  }
  assert.deepEqual(events.map(e => e.slice(2)), [
    ['cpr_open', 'ok', 'inspected'],
    ['cpr_open', 'partial', 'partial_timeline'],
    ['cpr_open', 'partial', 'partial_tracks'],
  ])
})

test('TUI save, stale save and save-as retain the writer result when diagnostics fail', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-save-diagnostics-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const project = await studioCommand(root, { op: 'new', title: 'Private title' })
  const { saveStudioFromTui, events } = await tuiCommandsWithUnavailableLog()
  const request = { op: 'save', id: project.id, revision: project.revision, parts: project.parts }
  const saved = await saveStudioFromTui(root, request)
  assert.equal((await studioCommand(root, { op: 'open', id: project.id })).revision, saved.revision)
  await assert.rejects(saveStudioFromTui(root, request), { studioCode: 'conflict' })
  await assert.rejects(saveStudioFromTui(root, { ...request, revision: saved.revision, parts: 17 }))
  const fork = await saveStudioFromTui(root, { ...request, op: 'save-as', title: 'Private copy' })
  assert.notEqual(fork.id, project.id)
  assert.deepEqual(events, [
    [root, 'tui', 'project_save', 'ok', 'saved'],
    [root, 'tui', 'project_save', 'error', 'conflict'],
    [root, 'tui', 'project_save', 'error', 'save_rejected'],
    [root, 'tui', 'project_save', 'ok', 'saved'],
  ])
})
