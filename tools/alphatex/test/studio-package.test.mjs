import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { once } from 'node:events'
import { mkdtemp, mkdir, readFile, readdir, realpath, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { Worker } from 'node:worker_threads'
import * as alphaTab from '@coderline/alphatab'
import { readScore } from '../score-reader.mjs'
import { importMidiSource, midiSourceFromTracks, midiSourcePattern } from '../midi-source.mjs'
import { playbackBytes } from '../studio-web/playback.mjs'
import { powerTabFixture } from './powertab-fixture.mjs'

const bundler = fileURLToPath(new URL('../bundle-studio-package.mjs', import.meta.url))

// The package where no npm package is installed, and an empty project folder.
async function packaged(t) {
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'studio-package-')))
  t.after(() => rm(folder, { recursive: true, force: true }))
  const studio = join(folder, 'studio'), projects = join(folder, 'projects')
  await mkdir(projects)
  bundle(studio)
  const node = (program, args, input, options = []) => {
    const { stdout, stderr } = spawnSync(process.execPath, [...options, join(studio, program), ...args], { cwd: folder, input, encoding: 'utf8' })
    assert.equal(stderr, '')
    return JSON.parse(stdout)
  }
  const command = request => node('studio-command.mjs', ['--project-root', projects], JSON.stringify(request))
  return { studio, projects, node, command }
}

function bundle(studio) {
  const { status, stderr } = spawnSync(process.execPath, [bundler, studio], { encoding: 'utf8' })
  assert.equal(status, 0, stderr)
}

const value = answer => (assert.equal(answer.ok, true, answer.error), answer.value)

test('the packaged command opens Guitar Pro and PowerTab scores without node_modules', async t => {
  const { command } = await packaged(t)
  const { score } = readScore(String.raw`\title "Band" \track "Bass" :4 3.3 r r r | 5.3 r r r`)
  const data = Buffer.from(new alphaTab.exporter.Gp7Exporter().export(score)).toString('base64')
  const song = value(command({ op: 'import', data, name: 'bass.gp' }))
  assert.deepEqual(song.tracks.map(track => track.name), ['Bass'])
  assert.equal(song.tracks[0].notes.length, 2)
  assert.equal(value(command({ op: 'export', id: song.id, format: 'original' })).data, data)

  const ptb = powerTabFixture({ guitar: { systems: [{ upper: [{ at: 0, duration: 4, notes: [{ packed: 0 }] }] }, {}] } })
  const file = { name: 'Study.PTB', data: Buffer.from(ptb).toString('base64') }
  const question = command({ op: 'import', ...file })
  assert.deepEqual([question.ok, question.code, question.save_disposition], [false, 'PTB_FIRST_BAR', 'rejected'])
  const imported = value(command({ op: 'import', ...file, firstBar: 'pickup' }))
  const project = value(command({ op: 'open', id: imported.id }))
  assert.deepEqual(project.source, file)
  assert.equal(project.gpSource.name, 'Study.gp')
  assert.equal(project.bars[1].tick, 960)
  assert.equal(readScore(Buffer.from(project.gpSource.data, 'base64')).score.masterBars[0].isAnacrusis, true)
  assert.equal(value(command({ op: 'list' })).projects.length, 2)
})

test('the packaged command answers a request it refuses', async t => {
  const { command } = await packaged(t)
  assert.equal(command({ op: 'no-such-command' }).ok, false)
  assert.equal(command({ op: 'new', instrument: 'unknown', title: 'Not created' }).ok, false)
  assert.deepEqual(value(command({ op: 'list' })).projects, [])
})

test('Studio without node_modules exports a draft, opens it as GP and keeps the source separate', async t => {
  const { command } = await packaged(t)
  const first = value(command({ op: 'new', title: '기타 / 1', instrument: 'guitar' }))
  const note = { id: 'a', pitch: 64, tick: 0, duration: first.ppq, velocity: 80 }
  const parts = [{ ...first.parts[0], notes: [note] }]
  const file = value(command({ op: 'export', id: first.id, revision: first.revision, format: 'gp', parts }))
  assert.equal(file.name, '기타 - 1.gp')
  const copy = value(command({ op: 'import', ...file }))
  assert.equal(copy.kind, 'gp')
  assert.deepEqual(copy.tracks.flatMap(track => track.notes.map(n => [n.pitch, n.tick, n.duration])), [[64, 0, copy.ppq]])
  assert.equal(value(command({ op: 'export', id: copy.id, format: 'original' })).data, file.data)
  const saved = value(command({ op: 'open', id: first.id }))
  assert.equal(saved.revision, first.revision)
  assert.deepEqual(saved.parts[0].notes, [])
})

test("the packaged worker's program reads the songs that the command wrote", async t => {
  const { command, node, projects } = await packaged(t)
  const song = value(command({ op: 'new', title: 'Practice' }))
  const sizes = { rows_per_page: 20, notes_per_page: 100, name_characters: 192, max_reply_bytes: 262144 }
  const answer = node('studio-action.mjs', [projects, JSON.stringify(sizes)], JSON.stringify({ kind: 'inspect', project_id: song.id }) + '\n')
  assert.equal(answer.status, 'confirmed', answer.message)
})

test('the packaged programs name the version when Node.js is too old', async t => {
  const { node, projects } = await packaged(t)
  const old = ['--import', "data:text/javascript,Object.defineProperty(process,'versions',{value:{...process.versions,node:'18.20.8'}})"]
  const command = node('studio-command.mjs', ['--project-root', projects], JSON.stringify({ op: 'new', title: 'Practice' }), old)
  assert.deepEqual([command.ok, command.code, command.save_disposition], [false, 'unavailable', 'rejected'])
  assert.match(command.error, /18\.20\.8/)
  const action = node('studio-action.mjs', [projects, '{}'], JSON.stringify({ kind: 'list' }) + '\n', old)
  assert.deepEqual([action.status, action.result.code], ['failed_before_effect', 'unavailable'])
  assert.match(action.result.message, /18\.20\.8/)
  assert.deepEqual(await readdir(projects), [])
})

test('the packaged page and its MIDI worker run without neighbouring modules', async t => {
  const { studio } = await packaged(t)
  // A data URL has no neighbours to import from.
  const page = await import('data:text/javascript;base64,' + (await readFile(join(studio, 'studio.mjs'))).toString('base64'))
  assert.equal(typeof page.mountStudio, 'function')
  const adapter = `
    import { parentPort, workerData } from 'node:worker_threads'
    globalThis.self = { postMessage: (answer, transfer) => parentPort.postMessage(answer, transfer) }
    await import(workerData)
    parentPort.on('message', data => self.onmessage({ data }))
  `
  const worker = new Worker(new URL('data:text/javascript,' + encodeURIComponent(adapter)), {
    workerData: pathToFileURL(join(studio, 'playback-worker.mjs')).href,
  })
  t.after(() => worker.terminate())
  const source = midiSourceFromTracks([[
    { kind: 'channel', tick: 0, bytes: [0x90, 60, 90] },
    { kind: 'channel', tick: 480, bytes: [0x80, 60, 9] },
    { kind: 'meta', tick: 1920, type: 0x2f, data: [] },
  ]], { ppq: 480 })
  const edit = { kind: 'change', id: midiSourcePattern(source).notes[0].id, tick: 240, pitch: 62 }
  const request = { doc: { kind: 'midi' }, source, edits: [edit], parts: [], lasts: 3840 }
  worker.postMessage({ id: 1, request: { ...request, edits: [{ ...edit, pitch: 128 }] } })
  const [bad] = await once(worker, 'message')
  assert.equal(bad.id, 1)
  assert.ok(bad.error && !bad.bytes)
  worker.postMessage({ id: 2, request })
  const [good] = await once(worker, 'message')
  assert.equal(good.id, 2)
  assert.deepEqual(good.bytes, await playbackBytes(request))
  const pattern = midiSourcePattern(importMidiSource(good.bytes))
  assert.equal(pattern.ticks, 3840)
  assert.deepEqual(pattern.notes.map(n => [n.pitch, n.start, n.duration]), [[62, 240, 480]])
})

test('the package brings the notices of the code in it', async t => {
  const { studio } = await packaged(t)
  const notice = await readFile(new URL('../node_modules/@coderline/alphatab/LICENSE', import.meta.url), 'utf8')
  assert.ok((await readFile(join(studio, 'LICENSES.txt'), 'utf8')).includes(notice.trim()))
})

test('a new package leaves nothing of the one before', async t => {
  const { studio } = await packaged(t)
  const files = await readdir(studio)
  await writeFile(join(studio, 'part-OLD.mjs'), '')
  bundle(studio)
  assert.deepEqual((await readdir(studio)).sort(), files.sort())
})
