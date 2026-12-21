import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, writeFile, readFile, rm, mkdir } from 'node:fs/promises'
import { createHash } from 'node:crypto'
import { join, dirname } from 'node:path'
import { tmpdir } from 'node:os'
import { Worker } from 'node:worker_threads'
import { once } from 'node:events'
import { newArrangement, editArrangement, laneGain, parseLaneGain } from '../arrangement.mjs'
import { arrangementEditor, arrangementCommand, arrangementImported } from '../arrangement-editor.mjs'
import { importArrangementWave, importArrangementCapture, saveArrangement, loadArrangement } from '../arrangement-files.mjs'
import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { prepareArrangementWave, prepareArrangementMidi, prepareArrangementAudio, prepareArrangementMixed, prepareArrangementCaptureRegions } from '../arrangement-playback.mjs'
import { prepareSoundSources } from '../arrangement-sound.mjs'
import { prepareArrangementVst } from '../arrangement-vst.mjs'
import { importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { sourceAudioClock, sourceAudioFrames } from '../source-audio-clock.mjs'

const hash = bytes => createHash('sha256').update(bytes).digest('hex')
const preset = Buffer.from('frozen preset')
const vstSound = {
  kind: 'vst',
  selection: { plugin_path: '/fixture.vst3', plugin_name: null, preset_path: null, name: 'Fixture' },
  preset: { data: preset.toString('base64'), sha256: hash(preset) },
  instrument: { identifier: 'FixtureID', version: '1' },
}
function wave(frames = 4800, rate = 48000, channels = 1, value = 8192) {
  const bytes = Buffer.alloc(44 + frames * channels * 2)
  bytes.write('RIFF'); bytes.writeUInt32LE(bytes.length - 8, 4); bytes.write('WAVEfmt ', 8)
  bytes.writeUInt32LE(16, 16); bytes.writeUInt16LE(1, 20); bytes.writeUInt16LE(channels, 22)
  bytes.writeUInt32LE(rate, 24); bytes.writeUInt32LE(rate * channels * 2, 28)
  bytes.writeUInt16LE(channels * 2, 32); bytes.writeUInt16LE(16, 34)
  bytes.write('data', 36); bytes.writeUInt32LE(frames * channels * 2, 40)
  for (let i = 0; i < frames * channels; i++) bytes.writeInt16LE(value, 44 + i * 2)
  return bytes
}
const midiBytes = () => Buffer.from('4d546864000000060000000101e04d54726b0000000d00903c648360803c0000ff2f00', 'hex')

test('lane gain parsing supports linear and dB values, omits unity, and persists across save/reopen', async () => {
  assert.equal(parseLaneGain('0'), 0)
  assert.equal(parseLaneGain('0.5'), 0.5)
  assert.equal(parseLaneGain('2.5'), 2.5)
  assert.equal(parseLaneGain('4'), 4)
  assert.equal(parseLaneGain('0dB'), 1)
  assert.ok(Math.abs(parseLaneGain('-6dB') - 10 ** (-6 / 20)) < 1e-12)
  assert.ok(Math.abs(parseLaneGain('+6dB') - 10 ** (6 / 20)) < 1e-12)
  for (const bad of ['-0.1', '4.1', '+15dB', 'NaN', 'inf', '', 'abc']) {
    assert.throws(() => parseLaneGain(bad), /gain/i)
  }

  const root = await mkdtemp(join(tmpdir(), 'masc-lane-gain-'))
  try {
    const wavPath = join(root, 'tone.wav'), projectPath = join(root, 'song.json')
    await writeFile(wavPath, wave())
    const imported = await importArrangementWave(newArrangement(), wavPath, { projectPath })
    let editor = arrangementImported(arrangementEditor(imported.project), imported)
    editor = arrangementCommand(editor, 'place asset-1 0').editor
    assert.equal('gain' in editor.project.lanes[0], false)
    assert.equal(laneGain(editor.project.lanes[0]), 1)

    editor = arrangementCommand(editor, 'lane-gain 0.5').editor
    assert.equal(editor.project.lanes[0].gain, 0.5)
    await saveArrangement(projectPath, editor.project)
    const reopened = await loadArrangement(projectPath)
    assert.equal(reopened.project.lanes[0].gain, 0.5)

    const prepared = await prepareArrangementWave(reopened.project, { sourceRoot: root, directory: root })
    const plan = JSON.parse(await readFile(prepared.path, 'utf8'))
    assert.equal(plan.regions[0].gain, 0.5)

    editor = arrangementCommand(editor, 'lane-gain 1 0dB').editor
    assert.equal('gain' in editor.project.lanes[0], false)
    const unityPrepared = await prepareArrangementWave(editor.project, { sourceRoot: root, directory: root })
    const unityPlan = JSON.parse(await readFile(unityPrepared.path, 'utf8'))
    assert.equal('gain' in unityPlan.regions[0], false)
  } finally { await rm(root, { recursive: true, force: true }) }
})

test('external wire MIDI/UMP refuses non-unity lane gain while split audio and local sounds propagate gain', async () => {
  const root = await mkdtemp(join(tmpdir(), 'masc-lane-gain-routes-'))
  try {
    const source = importMidiSource(midiBytes(), { sound: vstSound })
    let project = editArrangement(newArrangement({ tempo: 120 }), { kind: 'asset-add', asset: { id: 'm1', name: 'Keys', kind: 'midi', source } })
    project = editArrangement(project, { kind: 'lane-add', sourceKind: 'midi', name: 'Keys' })
    project = editArrangement(project, { kind: 'region-add', name: 'Clip', asset: 'm1', lane: 'lane-1', position: 0, offset: 0, extent: 480, repeat: 1 })
    project = editArrangement(project, { kind: 'lane-gain', id: 'lane-1', gain: 0.25 })

    await assert.rejects(prepareArrangementMidi(project, { directory: root, midiOutput: '1' }), /Lane gain/)

    const soundPrep = await prepareSoundSources(project, { route: { kind: 'audio', output: 'AudioUID' }, sourceRoot: root, directory: root })
    assert.equal(soundPrep.regions[0].gain, 0.25)

    // Verify prepareArrangementVst propagates part.gain to mix and allows gain 0 without false silence error.
    let mixedParts
    const run = job => {
      if (job.operation === 'render') {
        return { cancel() {}, promise: (async () => {
          // Compute exact expected frame count matching arrangement-vst pcmFrame
          const first = Math.floor(job.origin_seconds * 44100)
          const total = Math.ceil((job.origin_seconds + job.timeline_duration + job.tail_seconds) * 44100) - first
          const out = wave(total, 44100, 2, 1000)
          await writeFile(job.output_path, out, { flag: 'wx' })
          return { output_path: job.output_path, sample_rate: 44100, frame_origin: first, frames: total,
            timeline_sha256: job.timeline_sha256, timeline_event_count: job.timeline_event_count,
            preset_sha256: vstSound.preset.sha256, instrument: vstSound.instrument,
            peak: 1000 / 32768, wav_sha256: hash(out) }
        })() }
      }
      if (job.operation === 'mix') {
        mixedParts = job.parts
        return { cancel() {}, promise: (async () => {
          const out = wave(job.frames, 44100, 2, 0)
          await writeFile(job.output_path, out, { flag: 'wx' })
          const peak = job.parts.some(part => (part.gain ?? 1) > 0) ? 0.5 : 0
          return { output_path: job.output_path, sample_rate: 44100, frames: job.frames, instances: job.parts.length, peak, wav_sha256: hash(out) }
        })() }
      }
      throw new Error(`Unexpected VST job ${job.operation}`)
    }
    const midiTransport = join(root, 'fake-midi-transport.mjs')
    await writeFile(midiTransport, `#!/usr/bin/env node
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { createHash } from 'node:crypto'
const args = process.argv.slice(2)
const plan = JSON.parse(readFileSync(args[args.indexOf('--file') + 1], 'utf8'))
const out = args[args.indexOf('--output') + 1]
mkdirSync(out, { recursive: true })
const row = JSON.stringify({ schemaVersion: 1, kind: 'vst-midi-part', duration: plan.regions[0].sourceEnd - plan.regions[0].sourceStart }) + '\\n'
const ev = JSON.stringify({ seconds: 0, bytes: [0x90, 60, 100] }) + '\\n'
const body = row + ev
writeFileSync(join(out, 'part-0.jsonl'), body)
const manifest = { schemaVersion: 1, kind: 'vst-render-parts', duration: plan.duration, parts: [{
  id: 0, region: plan.regions[0].id, source: plan.regions[0].source, port: 0, path: join(out, 'part-0.jsonl'),
  startSeconds: plan.regions[0].startSeconds, duration: plan.regions[0].sourceEnd - plan.regions[0].sourceStart,
  eventCount: 1, sha256: createHash('sha256').update(body).digest('hex'),
}] }
writeFileSync(join(out, 'manifest.json'), JSON.stringify(manifest))
`, { mode: 0o755 })
    await prepareArrangementVst(project, { directory: root, executable: midiTransport, run })
    assert.equal(mixedParts[0].gain, 0.25)

    const zeroGain = editArrangement(project, { kind: 'lane-gain', id: 'lane-1', gain: 0 })
    await prepareArrangementVst(zeroGain, { directory: root, executable: midiTransport, run })
    assert.equal(mixedParts[0].gain, 0)

    // Unity-gain silent VST mix MUST still fail rather than silently admitting zero PCM.
    const unityProject = editArrangement(project, { kind: 'lane-gain', id: 'lane-1', gain: 1 })
    const silentRun = job => {
      if (job.operation === 'render') {
        return { cancel() {}, promise: (async () => {
          const first = Math.floor(job.origin_seconds * 44100)
          const total = Math.ceil((job.origin_seconds + job.timeline_duration + job.tail_seconds) * 44100) - first
          const out = wave(total, 44100, 2, 0)
          await writeFile(job.output_path, out, { flag: 'wx' })
          return { output_path: job.output_path, sample_rate: 44100, frame_origin: first, frames: total,
            timeline_sha256: job.timeline_sha256, timeline_event_count: job.timeline_event_count,
            preset_sha256: vstSound.preset.sha256, instrument: vstSound.instrument,
            peak: 0, wav_sha256: hash(out) }
        })() }
      }
      return { cancel() {}, promise: (async () => {
        const out = wave(job.frames, 44100, 2, 0)
        await writeFile(job.output_path, out, { flag: 'wx' })
        return { output_path: job.output_path, sample_rate: 44100, frames: job.frames, instances: job.parts.length, peak: 0, wav_sha256: hash(out) }
      })() }
    }
    await assert.rejects(prepareArrangementVst(unityProject, { directory: root, executable: midiTransport, run: silentRun }), /produced silence/)

    // prepareArrangementMixed: refuses non-unity MIDI lane gain, keeps WAV lane gain when MIDI is unity.
    const wavInput = join(root, 'mixed-backing.wav')
    await writeFile(wavInput, wave(4800, 48000, 1, 4096))
    const withWav = await importArrangementWave(unityProject, wavInput, { projectPath: join(root, 'mixed.json') })
    let mixedProj = editArrangement(withWav.project, { kind: 'lane-add', sourceKind: 'wave', name: 'Backing' })
    mixedProj = editArrangement(mixedProj, { kind: 'region-add', name: 'Wav', asset: withWav.asset, lane: 'lane-2', position: 0, offset: 0, extent: 4800, repeat: 1 })
    mixedProj = editArrangement(mixedProj, { kind: 'lane-gain', id: 'lane-2', gain: 0.5 })
    const mixedPrepared = await prepareArrangementMixed(mixedProj, { sourceRoot: root, directory: root, midiOutput: '1' })
    assert.equal(JSON.parse(await readFile(mixedPrepared.path, 'utf8')).regions[0].gain, 0.5)
    const badMixed = editArrangement(mixedProj, { kind: 'lane-gain', id: 'lane-1', gain: 0.5 })
    await assert.rejects(prepareArrangementMixed(badMixed, { sourceRoot: root, directory: root, midiOutput: '1' }), /Lane gain/)

    // Real tools/vst/host.py mix subprocess check (0.5x, 2.0x, and huge int overflow -> ValueError).
    const hostPy = fileURLToPath(new URL('../../vst/host.py', import.meta.url))
    const hasDeps = spawnSync('python3', ['-c', 'import numpy, pedalboard'], { encoding: 'utf8' }).status === 0
    if (hasDeps) {
      const partA = join(root, 'part-a.wav'), partB = join(root, 'part-b.wav'), mixedOut = join(root, 'host-mix.wav')
      const bytesA = wave(16, 44100, 2, 4096), bytesB = wave(16, 44100, 2, 2048)
      await writeFile(partA, bytesA); await writeFile(partB, bytesB)
      const mixReq = {
        operation: 'mix', output_path: mixedOut, sample_rate: 44100, frames: 16,
        parts: [
          { output_path: partA, wav_sha256: hash(bytesA), frame_origin: 0, frames: 16, gain: 0.5 },
          { output_path: partB, wav_sha256: hash(bytesB), frame_origin: 0, frames: 16, gain: 2.0 },
        ],
      }
      const res = spawnSync('python3', [hostPy], { input: JSON.stringify(mixReq), encoding: 'utf8' })
      assert.equal(res.status, 0, res.stderr)
      const reply = JSON.parse(res.stdout)
      assert.equal(reply.ok, true, reply.error)
      assert.ok(Math.abs(reply.result.peak - (2048 + 4096) / 32768) < 1e-5)
      const badReq = `{"operation":"mix","output_path":${JSON.stringify(join(root, 'bad-mix.wav'))},"sample_rate":44100,"frames":16,"parts":[{"output_path":${JSON.stringify(partA)},"wav_sha256":${JSON.stringify(hash(bytesA))},"frame_origin":0,"frames":16,"gain":${'9'.repeat(400)}}]}`
      const badRes = spawnSync('python3', [hostPy], { input: badReq, encoding: 'utf8' })
      const badReply = JSON.parse(badRes.stdout)
      assert.equal(badReply.ok, false)
      assert.match(badReply.error, /ValueError: invalid rendered instance gain/)
    }

    // Captured paired UMP refuses non-unity gain; split audio retains gain while new MIDI lane starts at unity.
    const capDir = join(root, 'capture'); await mkdir(capDir)
    const origin = '1000000000'
    const manifest = { schemaVersion: 1, state: 'recorded', failure: null,
      audio: 'audio.wav', audioBlocks: 'audio-blocks.jsonl', midi: 'midi.ump.jsonl', sampleRate: 48000, channels: 1,
      audioFrames: '4800', midiPacketCount: '2', input: { id: 'mic', name: 'Mic' }, midiSources: [{ id: 'keys', name: 'Keys' }],
      clock: { kind: 'mach-host-time', numer: 125, denom: 3, requestedStart: origin, firstAudioHostTime: origin } }
    const packets = [
      { kind: 'midi', protocol: 2, source: 'keys', hostTime: origin, timestampOrigin: 'packet', words: [0x20903c64] },
      { kind: 'midi', protocol: 2, source: 'keys', hostTime: '1001920000', timestampOrigin: 'packet', words: [0x20803c00] },
    ]
    await writeFile(join(capDir, 'session.json'), JSON.stringify(manifest))
    await writeFile(join(capDir, 'audio.wav'), wave(4800, 48000, 1))
    await writeFile(join(capDir, 'audio-blocks.jsonl'), JSON.stringify({ kind: 'audio', hostTime: origin,
      deviceSampleTime: '0', frameOffset: '0', frameCount: 4800, peaks: [[0, 0.25]] }) + '\n')
    await writeFile(join(capDir, 'midi.ump.jsonl'), packets.map(packet => JSON.stringify(packet)).join('\n') + '\n')
    const importedCap = await importArrangementCapture(newArrangement(), capDir, { projectPath: join(root, 'cap.json') })
    let capProject = editArrangement(importedCap.project, { kind: 'lane-add', sourceKind: 'capture', name: 'Take' })
    capProject = editArrangement(capProject, { kind: 'region-add', name: 'Paired', asset: importedCap.asset, lane: 'lane-1', position: 0, offset: '0', extent: '2400000', repeat: 1 })
    capProject = editArrangement(capProject, { kind: 'lane-gain', id: 'lane-1', gain: 0.5 })
    await assert.rejects(prepareArrangementCaptureRegions(capProject, { sourceRoot: root, directory: root, midiOutput: '42' }), /Lane gain.*split-take/)

    capProject = editArrangement(capProject, { kind: 'capture-split', id: 'region-1' })
    assert.equal(capProject.lanes[0].gain, 0.5)
    assert.equal('gain' in capProject.lanes[1], false)
    const audioOnly = await prepareArrangementAudio(capProject, { sourceRoot: root, directory: root })
    const audioPlan = JSON.parse(await readFile(audioOnly.path, 'utf8'))
    assert.equal(audioPlan.regions[0].gain, 0.5)
    const splitCapture = await prepareArrangementCaptureRegions(capProject, { sourceRoot: root, directory: root, midiOutput: '42' })
    const splitPlan = JSON.parse(await readFile(splitCapture.path, 'utf8'))
    assert.equal(splitPlan.regions[0].gain, 0.5)

    // WAV-only capture (0 MIDI packets) allows non-unity gain on prepareArrangementCaptureRegions.
    const wavCapDir = join(root, 'capture-wav'); await mkdir(wavCapDir)
    await writeFile(join(wavCapDir, 'session.json'), JSON.stringify({ ...manifest, midiPacketCount: '0', midiSources: [] }))
    await writeFile(join(wavCapDir, 'audio.wav'), wave(4800, 48000, 1))
    await writeFile(join(wavCapDir, 'audio-blocks.jsonl'), JSON.stringify({ kind: 'audio', hostTime: origin,
      deviceSampleTime: '0', frameOffset: '0', frameCount: 4800, peaks: [[0, 0.25]] }) + '\n')
    await writeFile(join(wavCapDir, 'midi.ump.jsonl'), '')
    const importedWavCap = await importArrangementCapture(newArrangement(), wavCapDir, { projectPath: join(root, 'wavcap.json') })
    let wavCapProject = editArrangement(importedWavCap.project, { kind: 'lane-add', sourceKind: 'capture', name: 'MicOnly' })
    wavCapProject = editArrangement(wavCapProject, { kind: 'region-add', name: 'Audio', asset: importedWavCap.asset, lane: 'lane-1', position: 0, offset: '0', extent: '2400000', repeat: 1 })
    wavCapProject = editArrangement(wavCapProject, { kind: 'lane-gain', id: 'lane-1', gain: 0.5 })
    const wavCapPrepared = await prepareArrangementCaptureRegions(wavCapProject, { sourceRoot: root, directory: root, midiOutput: '42' })
    assert.equal(JSON.parse(await readFile(wavCapPrepared.path, 'utf8')).regions[0].gain, 0.5)
  } finally { await rm(root, { recursive: true, force: true }) }
})
