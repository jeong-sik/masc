// The installed recorder on two ALSA loopback cards:
// check-alsa-recorder.mjs DIRECTORY, where native-programs.mjs installed it.
// Needs snd-aloop cards named Loopback and Second, amixer, a "Midi Through"
// port and leave to unplug a card.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readFile, rm, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { recordingReceipt } from '../capture-receipt.mjs'
import { giveUpAfter, killPrograms, startProgram } from '../test/helpers/line-program.mjs'
import { breaks, captureEnd, playbackEnd, ramp, rate, record, root, sounds, value, wave } from '../test/helpers/loopback-card.mjs'

const [installed] = process.argv.slice(2)
assert.ok(installed, 'usage: check-alsa-recorder.mjs DIRECTORY')
giveUpAfter(120)
const unplug = '/sys/bus/platform/drivers/snd_aloop/unbind', period = 1000
const native = (...args) => startProgram(join(installed, 'music-native'), args)
const has = (program, kind) => () => program.lines.some(line => JSON.parse(line).kind === kind)
const rows = async path => (await readFile(path, 'utf8')).trim().split('\n').map(line => JSON.parse(line))
// Plays a file over and over until `run` ends.
async function whilePlaying(file, run) {
  const program = startProgram(join(installed, 'music-transport'), ['play', '--loop', '--output', playbackEnd('Loopback'), '--file', file.path])
  await program.until(has(program, 'playing'), 'playing')
  try { return await run() } finally { program.tell({ kind: 'stop' }); await program.ended }
}
async function recorded(directory) {
  const bytes = await readFile(join(directory, 'audio.wav'))
  assert.equal(bytes.readUInt32LE(40), bytes.length - 44, 'the file describes the samples it holds')
  assert.equal(bytes.readUInt16LE(22), 2)
  return Array.from({ length: (bytes.length - 44) / 8 }, (_, frame) => [bytes.readFloatLE(44 + frame * 8), bytes.readFloatLE(48 + frame * 8)])
}

try {
  await whilePlaying(await ramp(period), async () => {
    const devices = spawnSync(join(installed, 'music-native'), ['devices'], { encoding: 'utf8' })
    assert.equal(devices.status, 0, devices.stdout + devices.stderr)
    const { audio, midi } = JSON.parse(devices.stdout), found = audio.find(device => device.id === captureEnd('Loopback'))
    assert.equal(found?.inputs, 2, devices.stdout + devices.stderr)
    const through = midi.find(source => source.name === 'Midi Through Port-0')
    assert.ok(through, devices.stdout)
    console.log(`PASS listed ${audio.length} audio devices and ${midi.length} MIDI sources`)

    const directory = join(root, 'take')
    const take = native('record', '--input', found.id, '--directory', directory, '--midi', through.id)
    await take.until(has(take, 'recording'), 'recording')
    const started = take.json().find(event => event.kind === 'recording').clock
    assert.deepEqual([started.kind, started.numer, started.denom], ['linux-monotonic', 1, 1])
    const [destination] = JSON.parse(spawnSync(join(installed, 'music-midi'), ['destinations'], { encoding: 'utf8' }).stdout).destinations
      .filter(entry => entry.name === 'Midi Through Port-0')
    const timeline = join(root, 'phrase.json')
    await writeFile(timeline, JSON.stringify({ schemaVersion: 1, duration: 0.5, events: [
      { kind: 'on', seconds: 0, channel: 1, pitch: 60, velocity: 100 }, { kind: 'off', seconds: 0.25, channel: 1, pitch: 60 }] }))
    const phrase = startProgram(join(installed, 'music-midi'), ['play', '--file', timeline, '--destination', destination.id])
    assert.equal(await phrase.ended, 0, phrase.text())
    // Half a block after the last one came, so that the rest of a block is
    // waiting when the recording stops.
    const heardBlocks = () => take.json().filter(event => event.kind === 'audio').length, before = heardBlocks()
    await take.until(() => heardBlocks() > before + 3, 'more blocks')
    await delay(50)
    const stopped = process.hrtime.bigint()
    take.child.stdin.write('stop\n')
    assert.equal(await take.ended, 0, take.text())
    const session = JSON.parse(await readFile(join(directory, 'session.json'), 'utf8'))
    assert.deepEqual([session.state, session.failure, session.sampleRate, session.channels], ['recorded', null, rate, 2])

    assert.deepEqual([session.clock.kind, session.clock.numer, session.clock.denom, session.clock.requestedStart],
      [started.kind, started.numer, started.denom, started.requestedStart])
    const samples = await recorded(directory)
    assert.equal(String(samples.length), session.audioFrames)
    assert.ok(samples.length > rate / 2)
    const frames = samples.map(([left, right]) => { assert.equal(right, -left); return Math.round(left * 65_536) - 1 })
    frames.forEach((frame, index) => assert.equal(samples[index][0], value(frame)))
    assert.deepEqual(breaks(frames, period), [])
    // Each block says when its first frame was recorded; the times advance
    // with the frames, and the notes fall inside the recording.
    const blocks = await rows(join(directory, 'audio-blocks.jsonl')), notes = (await rows(join(directory, 'midi.ump.jsonl'))).filter(row => row.words[0] >>> 20 === 0x409 || row.words[0] >>> 20 === 0x408)
    const [first, last] = [blocks[0], blocks.at(-1)]
    // Host time is the clock of `hrtime`. The card gives its sound in periods
    // of about 5 ms, and only the one under way may be missing at the end.
    const missing = Number(stopped - BigInt(first.hostTime)) / 1e9 - samples.length / rate
    assert.ok(missing < 0.02, `the last ${missing} s before the stop are not recorded`)
    const elapsed = Number(BigInt(last.hostTime) - BigInt(first.hostTime)) / 1e9, played = Number(last.frameOffset) / rate
    assert.ok(Math.abs(elapsed - played) < 0.02, `${elapsed} s for ${played} s of frames`)
    assert.equal(notes.length, 2)
    const [on, off] = notes.map(row => Number(BigInt(row.hostTime) - BigInt(first.hostTime)) / 1e9)
    assert.ok(on > 0 && off < elapsed + 0.2 && Math.abs(off - on - 0.25) < 0.05, `notes at ${on} and ${off} s`)
    const events = take.json()
    const receipt = recordingReceipt(events[0], { directory, input: found.id, midi: through.id })
    for (const event of events.slice(1, -1)) receipt.observe(event)
    const final = events.at(-1)
    assert.equal(final.kind, 'stopped')
    receipt.stopped(final)
    const saved = await receipt.saved(final.session)
    assert.equal(saved.frames, BigInt(samples.length))
    assert.equal(saved.packets, BigInt(session.midiPacketCount))
    console.log(`PASS checked the live recording against ${saved.audio.length} saved blocks and ${saved.packets} MIDI packets`)
    console.log(`PASS recorded ${samples.length} samples without a gap, with a note on their clock`)
  })

  // The cards run 0.2 % apart; a queue between them that is not kept in step
  // runs dry or over within a few seconds. What is played on device 0 of a
  // card has its rate in the control of device 1.
  const shift = 0.002
  const shifted = spawnSync('amixer', ['-c', 'Second', 'cset', 'iface=PCM,name=PCM Rate Shift 100000,device=1', String(100_000 * (1 + shift))], { encoding: 'utf8' })
  assert.equal(shifted.status, 0, shifted.stdout + shifted.stderr)
  const hertz = 441, tone = await wave(rate, rate, 2, frame => Math.sin(2 * Math.PI * hertz * frame / rate) / 2)
  await whilePlaying(tone, async () => {
    const heard = await record(async () => {
      const monitor = native('monitor', '--input', captureEnd('Loopback'), '--monitor-output', playbackEnd('Second'))
      await monitor.until(has(monitor, 'monitoring'), 'monitoring')
      await delay(8000)
      monitor.child.stdin.write('stop\n')
      assert.equal(await monitor.ended, 0, monitor.text())
      return monitor.json().find(event => event.kind === 'monitoring').monitoring
    }, 'Second')
    const [start, end] = sounds(heard.left.map(sample => Math.abs(sample) < 1e-6 ? 0 : sample)).reduce(([from], part) => [Math.min(from, part[0]), part[1]], [Infinity, 0])
    assert.ok(end - start > 7 * rate, `heard ${(end - start) / rate} s`)
    // A gap or a jump is a step that a tone of this pitch cannot make.
    const greatest = 1.05 * Math.PI * hertz / rate
    const steps = []
    for (let at = start + rate / 10; at < end - rate / 10; at++) if (Math.abs(heard.left[at] - heard.left[at - 1]) > greatest) steps.push(at)
    let run = 0, silent = 0
    for (let at = start + rate / 10; at < end - rate / 10; at++) { run = heard.left[at] === 0 ? run + 1 : 0; silent = Math.max(silent, run) }
    assert.deepEqual([steps, silent < 8], [[], true], `${steps.length} jumps, ${silent} silent samples`)
    // The tone in frames of the second card shows that the cards did drift,
    // once the monitor follows them.
    const rises = []
    for (let at = start + 3 * rate; at < end - rate / 10; at++) {
      const [before, after] = [heard.left[at - 1], heard.left[at]]
      if (before < 0 && after >= 0) rises.push(at - after / (after - before))
    }
    const drift = Math.abs((rises.length - 1) / (rises.at(-1) - rises[0]) * rate / hertz - 1)
    assert.ok(Math.abs(drift - shift) < shift / 4, `the tone moved by ${drift}`)
    const { buffers, sampleRate, latency } = heard.result
    assert.equal(latency, undefined)
    assert.equal(buffers.kind, 'alsa')
    assert.equal(sampleRate, rate)
    assert.equal(buffers.outputSampleRate, rate)
    assert.ok(Number.isSafeInteger(buffers.inputPeriodFrames) && buffers.inputPeriodFrames > 0)
    assert.ok(Number.isSafeInteger(buffers.outputBufferFrames) && buffers.outputBufferFrames > 0)
    console.log(`PASS monitored ${((end - start) / rate).toFixed(1)} s across drifting cards with a ${buffers.inputPeriodFrames}-frame input period and a ${buffers.outputBufferFrames}-frame output buffer`)
  })

  {
    const directory = join(root, 'cut')
    const player = startProgram(join(installed, 'music-transport'), ['play', '--loop', '--output', playbackEnd('Loopback'), '--file', (await ramp(period)).path])
    await player.until(has(player, 'playing'), 'playing')
    const take = native('record', '--input', captureEnd('Loopback'), '--directory', directory, '--midi', 'none')
    await take.until(has(take, 'audio'), 'audio')
    const pulled = startProgram('sh', ['-c', `echo snd_aloop.0 > ${unplug}`])
    assert.equal(await take.ended, 1, take.text())
    const session = JSON.parse(await readFile(join(directory, 'session.json'), 'utf8'))
    assert.equal(session.state, 'failed'); assert.ok(session.failure)
    assert.ok((await recorded(directory)).length > 0)
    assert.equal(await player.ended, 1); assert.equal(await pulled.ended, 0, pulled.text())
    console.log('PASS kept a failed recording when the card was unplugged')
  }
} finally {
  killPrograms()
  await rm(root, { recursive: true, force: true })
}
