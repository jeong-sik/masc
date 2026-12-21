import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdir } from 'node:fs/promises'
import { join, dirname } from 'node:path'
import { once } from 'node:events'
import { Worker } from 'node:worker_threads'
import JZZ from 'jzz'
import { practiceSourceFixture } from './helpers/practice-source-fixture.mjs'
import { phraseBacking } from '../phrase-backing.mjs'
import { nominalMidiFrame } from '../render-midi-clock.mjs'
import { newArrangement } from '../arrangement.mjs'
import { arrangementEditor, arrangementCommand } from '../arrangement-editor.mjs'
import { importArrangementPractice } from '../arrangement-files.mjs'
import { evaluatePracticeTake, parseEvaluationWindowBeats } from '../practice-evaluation.mjs'

const midi2NoteOn = (pitch7_9, index, vel = 0x8000) => {
  const attribute = pitch7_9 === index * 512 ? 0 : 3
  return [(0x40900000 | (index << 8) | attribute) >>> 0, ((vel << 16) | (attribute === 3 ? pitch7_9 : 0)) >>> 0]
}
const midi2NoteOff = (index, vel = 0) => [(0x40800000 | (index << 8)) >>> 0, (vel << 16) >>> 0]

test('parseEvaluationWindowBeats accepts positive decimals and fractions and rejects invalid inputs', () => {
  assert.deepEqual(parseEvaluationWindowBeats('1/2'), { numerator: '1', denominator: '2' })
  assert.deepEqual(parseEvaluationWindowBeats('0.25'), { numerator: '1', denominator: '4' })
  assert.deepEqual(parseEvaluationWindowBeats('1'), { numerator: '1', denominator: '1' })
  for (const bad of ['0', '-1/2', '1/0', 'abc', '']) assert.throws(() => parseEvaluationWindowBeats(bad))
})

test('evaluatePracticeTake matches exact, intonation offset, early cross-boundary downbeat, wrong pitch, missed and extra notes', () => practiceSourceFixture(async data => {
  const { root, input, context, arm, rows, receipt, publish } = data
  // 120 BPM, 960 PPQ -> 1 beat = 500 ms = 24,000 frames @ 48 kHz = 12,000,000 host ticks (125/3 ns each).
  // Sub-range loop [960, 2880) -> 2 beats per pass (1920 ticks = 1000 ms = 48,000 frames = 24,000,000 host ticks).
  context.project.tempo = 120
  context.project.loop = { start: 960, end: 2880 }
  context.project.tracks[0].notes = [
    { id: 'n1', pitch: 60, start: 960, duration: 480, velocity: 100 },   // local 0
    { id: 'n2', pitch: 64, start: 1920, duration: 480, velocity: 100 },  // local 960
  ]
  context.backing = phraseBacking(context.project, context.track, true)
  const anchor = 10000000000000000000n
  Object.assign(arm.renderClock, { sampleRate: 48000, anchor: { frame: '0', hostTime: String(anchor) } })
  receipt.monitorFinal.pcm.format.sampleRate = 48000
  const frames = 96000n // exactly 2 passes
  Object.assign(receipt.monitorFinal.pcm.final, { renderedFrames: String(frames), admittedFrames: String(frames + 1024n) })
  receipt.monitorFinal.pcm.sentFrames = String(frames + 1024n)
  receipt.monitorFinal.channel = context.backing.channel

  // 1 ms @ 125/3 ns/tick = 24,000 ticks.
  const ms = value => BigInt(value) * 24000n
  const events = [
    // Pass 1 n1 (exact pitch 60, +10 ms late)
    [ms(10), midi2NoteOn(60 * 512, 60)],
    [ms(260), midi2NoteOff(60)],
    // Pass 1 n2 (Pitch7.9 +1/4 semitone = +25 cents intonation offset, -5 ms early)
    [ms(495), midi2NoteOn(64 * 512 + 128, 64)],
    [ms(745), midi2NoteOff(64)],
    // Pass 1 extra note at 810 ms (MIDI1 packet to cover MIDI1 decoding path too)
    [ms(810), [0x20904860]],
    [ms(830), [0x20804800]],
    // Pass 2 n1 played 40 ms EARLY (at 960 ms in Pass 1!) — must match Pass 2 n1 with -40 ms, NOT Pass 1 extra!
    [ms(960), midi2NoteOn(60 * 512, 60)],
    [ms(1210), midi2NoteOff(60)],
    // Pass 2 n2 wrong pitch (65 instead of 64, +20 ms late)
    [ms(1520), midi2NoteOn(65 * 512, 65)],
    [ms(1770), midi2NoteOff(65)],
  ]
  rows.length = 0
  events.forEach(([delta, words], i) => {
    const packet = { kind: 'midi', protocol: 2, source: '10', ordinal: String(i), hostTime: String(anchor + delta), timestampOrigin: 'packet', words }
    rows.push({ packet, nominalFrame: nominalMidiFrame(packet.hostTime, arm.input.clock, arm.renderClock) })
  })
  receipt.packets = String(rows.length)
  receipt.inputFinal.admittedPackets = String(rows.length)
  receipt.inputFinal.acknowledgedPackets = String(rows.length)
  await publish()

  const path = join(root, 'project/song.json')
  const imported = await importArrangementPractice(newArrangement(), input, { projectPath: path })
  const asset = imported.project.assets[0]
  const evalResult = evaluatePracticeTake(asset, context, rows.map(row => row.packet), { windowBeats: '1/4' })
  assert.equal(evalResult.passes.length, 2)
  assert.deepEqual(evalResult.counts, { expected: 4, matched: 3, exactPitch: 2, intonationOffset: 1, wrongPitch: 1, missed: 0, unreached: 0, extra: 1 })
  assert.ok(Math.abs(evalResult.passes[0].notes[0].onsetDeltaMs - 10) < 1e-6)
  assert.equal(evalResult.passes[0].notes[1].pitchMatch, 'intonation-offset')
  assert.equal(evalResult.passes[0].notes[1].centsOffset, 25)
  assert.ok(Math.abs(evalResult.passes[0].notes[1].onsetDeltaMs + 5) < 1e-6)
  assert.equal(evalResult.passes[0].notes[2].status, 'extra')
  assert.equal(evalResult.passes[0].notes[2].playedPitch, 72)
  assert.ok(Math.abs(evalResult.passes[1].notes[0].onsetDeltaMs + 40) < 1e-6)
  assert.equal(evalResult.passes[1].notes[1].status, 'wrong-pitch')
  assert.equal(evalResult.passes[1].notes[1].semitoneDelta, 1)
  assert.ok(Math.abs(evalResult.passes[1].notes[1].onsetDeltaMs - 20) < 1e-6)
  assert.ok(Math.abs(evalResult.timing.meanSignedOnsetMs - (-15 / 4)) < 1e-6)
  assert.ok(Math.abs(evalResult.timing.maxAbsOnsetMs - 40) < 1e-6)

  // Worker round-trip for :practice-evaluate 2 asset-1 1/4
  const directory = join(root, 'scratch'); await mkdir(directory)
  const worker = new Worker(new URL('../arrangement-worker.mjs', import.meta.url))
  try {
    const editor = arrangementEditor(imported.project)
    const cmd = arrangementCommand(editor, 'practice-evaluate 2 asset-1 1/4').effect
    const replyPromise = once(worker, 'message')
    worker.postMessage({ ...cmd, project: editor.project, sourceRoot: dirname(path), directory, id: 1 })
    const [reply] = await replyPromise
    assert.equal(reply.ok, true, reply.error)
    assert.equal(reply.result.passes.length, 1)
    assert.equal(reply.result.passes[0].pass, '2')
    assert.equal(reply.result.counts.wrongPitch, 1)
    assert.equal(reply.result.counts.extra, 0)
  } finally { await worker.terminate() }

  // Missing note case (remove Pass 2 n2 events)
  const withMissed = evaluatePracticeTake(asset, context, rows.slice(0, -2).map(row => row.packet), { windowBeats: '1/4' })
  assert.equal(withMissed.counts.missed, 1)

  // Validation error for pass 0.
  assert.throws(() => arrangementCommand(arrangementEditor(imported.project), 'practice-evaluate 0'), /positive/)

  // Overlapping attacks and opaque MIDI2 note attributes fail closed.
  const overlapPackets = [
    { ...rows[0].packet, hostTime: String(anchor), words: midi2NoteOn(60 * 512, 60) },
    { ...rows[0].packet, hostTime: String(anchor + ms(10)), words: midi2NoteOn(60 * 512, 60) },
  ]
  assert.throws(() => evaluatePracticeTake(asset, context, overlapPackets), /overlapping/)
  const opaquePackets = [{ ...rows[0].packet, hostTime: String(anchor), words: [(0x40903c01) >>> 0, (0x80000000) >>> 0] }]
  assert.throws(() => evaluatePracticeTake(asset, context, opaquePackets), /opaque/)

  // Unclosed note is marked unclosed and clipped to renderedFrames.
  const unclosedPackets = [{ ...rows[0].packet, hostTime: String(anchor), words: midi2NoteOn(60 * 512, 60) }]
  const unclosedEval = evaluatePracticeTake(asset, context, unclosedPackets, { pass: '1', windowBeats: '1/4' })
  assert.equal(unclosedEval.passes[0].notes[0].unclosed, true)

  // Partial pass marks out-of-window reference notes as unreached rather than missed.
  const partialAsset = structuredClone(asset)
  partialAsset.metadata.renderedFrames = '57600' // 1200ms -> Pass 2 n2 @1500ms is unreached
  const partialEval = evaluatePracticeTake(partialAsset, context, rows.slice(0, -2).map(row => row.packet), { pass: '2', windowBeats: '1/4' })
  assert.equal(partialEval.passes[0].full, false)
  assert.equal(partialEval.counts.unreached, 1)
  assert.equal(partialEval.counts.missed, 0)
  assert.equal(partialEval.counts.expected, 1)

  // loop = false phrase context evaluates full project length.
  const linearContext = { ...context, backing: phraseBacking(context.project, context.track, false) }
  const linearAsset = structuredClone(asset)
  linearAsset.metadata.renderedFrames = '384000' // 8s = full 16 beats @ 120 BPM
  const linearEval = evaluatePracticeTake(linearAsset, linearContext, [{ ...rows[0].packet, hostTime: String(anchor + ms(500)), words: midi2NoteOn(60 * 512, 60) },
    { ...rows[0].packet, hostTime: String(anchor + ms(700)), words: midi2NoteOff(60) }], { pass: '1', windowBeats: '1/4' })
  assert.equal(linearEval.counts.matched, 1)

  // Single-pass evaluation on a 2,000,000-pass take stays constant-time.
  const hugeAsset = structuredClone(asset)
  hugeAsset.metadata.renderedFrames = String(2000000n * 48000n)
  const started = Date.now()
  const hugeEval = evaluatePracticeTake(hugeAsset, context, rows.map(row => row.packet), { pass: '2', windowBeats: '1/4' })
  assert.equal(hugeEval.passes[0].pass, '2')
  assert.equal(hugeEval.counts.wrongPitch, 1)
  assert.ok(Date.now() - started < 1000)
}))
