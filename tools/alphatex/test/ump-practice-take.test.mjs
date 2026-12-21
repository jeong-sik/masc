import test from 'node:test'
import assert from 'node:assert/strict'
import { Worker } from 'node:worker_threads'
import { once } from 'node:events'
import { mkdir, readFile, stat } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import { practiceSourceFixture } from './helpers/practice-source-fixture.mjs'
import { phraseBacking } from '../phrase-backing.mjs'
import { nominalMidiFrame } from '../render-midi-clock.mjs'
import { newArrangement } from '../arrangement.mjs'
import { arrangementEditor, arrangementCommand, arrangementImported } from '../arrangement-editor.mjs'
import {
  importArrangementPractice, saveArrangement, loadArrangement,
  prepareArrangementPractice, importPracticeMidi, evaluateArrangementPractice,
} from '../arrangement-files.mjs'
import { preparePracticeSound } from '../practice-sound.mjs'
import { newUmpEditor, umpEditorCommand } from '../ump-editor.mjs'
import { midiSourcePattern } from '../midi-source.mjs'

const cmd = (editor, line) => umpEditorCommand(editor, line).editor
const midi2NoteOn = (pitch7_9, index, vel = 0x8000) => {
  const attr = pitch7_9 === index * 512 ? 0 : 3
  return [(0x40900000 | (index << 8) | attr) >>> 0, ((vel << 16) | (attr === 3 ? pitch7_9 : 0)) >>> 0]
}
const midi2NoteOff = index => [(0x40800000 | (index << 8)) >>> 0, 0]

test('raw practice take supports native UMP edits, variant save/reopen, MIDI/eval/sound preparation and private 0o400 export', () => practiceSourceFixture(async data => {
  const { root, input, context, arm, rows, receipt, publish, files } = data
  context.project.tempo = 120
  context.project.loop = { start: 0, end: 1920 }
  context.project.tracks[0].notes = [
    { id: 'n1', pitch: 60, start: 0, duration: 480, velocity: 100 },
    { id: 'n2', pitch: 64, start: 960, duration: 480, velocity: 100 },
  ]
  context.backing = phraseBacking(context.project, context.track, true)
  const anchor = 10000000000000000000n
  Object.assign(arm.renderClock, { sampleRate: 48000, anchor: { frame: '0', hostTime: String(anchor) } })
  receipt.monitorFinal.pcm.format.sampleRate = 48000
  Object.assign(receipt.monitorFinal.pcm.final, { renderedFrames: '48000', admittedFrames: '49024' })
  receipt.monitorFinal.pcm.sentFrames = '49024'
  receipt.monitorFinal.channel = context.backing.channel

  // Play key 61 (wrong pitch) at beat 0 (+0ms) and key 64 at beat 1 (500ms = 12,000,000 ticks).
  const events = [
    [0n, midi2NoteOn(61 * 512, 61)],
    [6000000n, midi2NoteOff(61)],
    [12000000n, midi2NoteOn(64 * 512, 64)],
    [18000000n, midi2NoteOff(64)],
  ]
  rows.length = 0
  events.forEach(([delta, words], i) => {
    const packet = { kind: 'midi', protocol: 2, source: '10', ordinal: String(i), hostTime: String(anchor + delta), timestampOrigin: 'packet', words }
    rows.push({ packet, nominalFrame: nominalMidiFrame(packet.hostTime, arm.input.clock, arm.renderClock) })
  })
  receipt.packets = '4'; receipt.inputFinal.admittedPackets = '4'; receipt.inputFinal.acknowledgedPackets = '4'
  await publish()

  const originalEventsBytes = await readFile(files.events)
  const projectPath = join(root, 'project/song.json')
  const imported = await importArrangementPractice(newArrangement({ tempo: 120 }), input, { projectPath })
  assert.equal(arrangementCommand(arrangementEditor(imported.project), 'edit-ump asset-1').effect.kind, 'edit-ump')

  const directory = join(root, 'scratch'); await mkdir(directory)
  const worker = new Worker(new URL('../arrangement-worker.mjs', import.meta.url)); let id = 0
  const options = { sourceRoot: dirname(projectPath), directory }
  const request = async job => {
    const response = once(worker, 'message'); worker.postMessage({ ...job, id: ++id })
    const [message] = await response; assert.equal(message.ok, true, message.error); return message.result
  }
  try {
    const source = await request({ kind: 'prepare-ump', project: imported.project, asset: imported.asset, ...options })
    let editor = newUmpEditor(source.asset, source.packets, { tempo: 120 })
    // Remove wrong note 61 voice and insert exact note 60 voice at beat 0.
    editor = cmd(editor, 'remove-voice 0:0')
    editor = cmd(editor, `insert-note-ticks 10 1 1 60 60 40000 ${anchor} 6000000`)
    // Also shift note 64 voice by +240,000 ticks (+10 ms).
    editor = cmd(cmd(editor, 'select 2:0'), 'voice-shift-ticks 240000')
    // Wrong source ID on practice asset must be refused on validation.
    const badUmp = structuredClone(editor.asset.ump)
    badUmp.inserted[0].source = 'wrong-source'
    await assert.rejects(request({ kind: 'import-ump', project: imported.project, asset: imported.asset, ump: badUmp, ...options }), /recorded input source/)

    const variant = await request({ kind: 'import-ump', project: imported.project, asset: imported.asset, ump: editor.asset.ump, ...options })
    const parent = arrangementImported(arrangementEditor(imported.project), variant)
    await saveArrangement(projectPath, parent.project)
    const reopened = await loadArrangement(projectPath)
    assert.deepEqual(reopened.project.assets[1].ump, editor.asset.ump)
    assert.deepEqual(await readFile(join(dirname(projectPath), reopened.project.assets[0].parts.events.file)), originalEventsBytes)

    // Materialized preparation keeps original 0o400 files intact.
    const prepared = await prepareArrangementPractice(reopened.project, variant.asset, { sourceRoot: dirname(projectPath), directory })
    assert.equal((await stat(join(prepared.directory, 'events.jsonl'))).mode & 0o777, 0o400)
    assert.equal((await stat(join(prepared.directory, 'original-events.jsonl'))).mode & 0o777, 0o400)

    // Evaluation reflects the edited UMP variant (2/2 exact pitch, +10 ms on note 64).
    const evalResult = await evaluateArrangementPractice(reopened.project, variant.asset, { sourceRoot: dirname(projectPath), directory })
    assert.deepEqual(evalResult.counts, { expected: 2, matched: 2, exactPitch: 2, intonationOffset: 0, wrongPitch: 0, missed: 0, unreached: 0, extra: 0 })
    assert.ok(Math.abs(evalResult.passes[0].notes[1].onsetDeltaMs - 10) < 1e-6)

    // importPracticeMidi reflects the edited pitch 60 instead of original 61.
    const derived = await importPracticeMidi(reopened.project, variant.asset, { sourceRoot: dirname(projectPath), directory })
    const perf = midiSourcePattern(derived.project.assets.at(-1).source)
    assert.deepEqual(perf.notes.map(note => note.pitch), [60, 64])

    // preparePracticeSound reads edited events while verifying original-events hash.
    const soundPlan = await preparePracticeSound(reopened.project, reopened.project.assets[1], { sourceRoot: dirname(projectPath), directory })
    const timeline = JSON.parse(await readFile(soundPlan.timelinePath, 'utf8'))
    assert.deepEqual(timeline.events.filter(ev => (ev.bytes[0] & 0xf0) === 0x90).map(ev => ev.bytes[1]), [60, 64])

    // Private 0o400 export bundle.
    const exportDir = join(root, 'practice-export')
    await request({ kind: 'export-ump', project: reopened.project, asset: variant.asset, path: exportDir, ...options })
    const meta = JSON.parse(await readFile(join(exportDir, 'ump-source.json'), 'utf8'))
    assert.equal(meta.kind, 'practice-ump-variant')
    assert.equal((await stat(join(exportDir, 'events.jsonl'))).mode & 0o777, 0o400)
    assert.equal((await stat(join(exportDir, 'original-events.jsonl'))).mode & 0o777, 0o400)
    assert.equal((await stat(join(exportDir, 'ump-source.json'))).mode & 0o777, 0o400)
    assert.deepEqual(await readFile(files.events), originalEventsBytes)
  } finally { await worker.terminate() }
}))
