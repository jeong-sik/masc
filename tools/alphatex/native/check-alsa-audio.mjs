// The installed audio programs on an ALSA loopback card:
// check-alsa-audio.mjs DIRECTORY, where native-programs.mjs installed them.
// What a program plays on device 0 of the card is recorded from device 1,
// sample for sample. Needs snd-aloop, arecord and leave to unplug the card.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { openPcmOutput } from '../pcm-output.mjs'
import { giveUpAfter, killPrograms, startProgram } from '../test/helpers/line-program.mjs'

const [installed] = process.argv.slice(2)
assert.ok(installed, 'usage: check-alsa-audio.mjs DIRECTORY')
giveUpAfter(180)
const output = 'plughw:CARD=Loopback,DEV=0', input = 'hw:CARD=Loopback,DEV=1'
const unplug = '/sys/bus/platform/drivers/snd_aloop/unbind', rate = 48_000
const root = await mkdtemp(join(tmpdir(), 'masc-alsa-audio-'))
let files = 0

// Source frame n is a value of its own, exact in Float32 and never silent.
const steps = 65_536, value = frame => (frame + 1) / steps, frameOf = sample => Math.round(sample * steps) - 1
async function wave(frames, sampleRate, channels, sample) {
  const data = Buffer.alloc(44 + frames * channels * 4)
  data.write('RIFF'); data.writeUInt32LE(data.length - 8, 4); data.write('WAVEfmt ', 8); data.writeUInt32LE(16, 16)
  data.writeUInt16LE(3, 20); data.writeUInt16LE(channels, 22); data.writeUInt32LE(sampleRate, 24); data.writeUInt32LE(sampleRate * channels * 4, 28)
  data.writeUInt16LE(channels * 4, 32); data.writeUInt16LE(32, 34); data.write('data', 36); data.writeUInt32LE(frames * channels * 4, 40)
  for (let frame = 0; frame < frames; frame++) {
    for (let channel = 0; channel < channels; channel++) data.writeFloatLE(sample(frame, channel), 44 + (frame * channels + channel) * 4)
  }
  const path = join(root, `${files++}.wav`)
  await writeFile(path, data)
  return { path, sha256: createHash('sha256').update(data).digest('hex'), sampleRate, channels, frames }
}
const ramp = (frames, sampleRate = rate) => wave(frames, sampleRate, 2, (frame, channel) => channel ? -value(frame) : value(frame))

// Records from before `run` starts until after it ends.
async function record(run) {
  const path = join(root, `${files++}.raw`)
  const recorder = startProgram('arecord', ['-q', '-D', input, '-f', 'FLOAT_LE', '-r', String(rate), '-c', '2', '-t', 'raw', path])
  const grown = async bytes => {
    const from = await stat(path).then(({ size }) => size, () => 0), deadline = Date.now() + 10_000
    while (await stat(path).then(({ size }) => size, () => 0) < from + bytes) {
      assert.ok(Date.now() < deadline, `arecord wrote nothing\n${recorder.text()}`)
      await delay(10)
    }
  }
  await grown(1)
  const result = await run()
  await grown(rate * 8 / 4)
  recorder.child.kill('SIGINT'); await recorder.ended
  const bytes = await readFile(path), samples = new Float32Array(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.length - bytes.length % 8))
  return { result, left: samples.filter((_, index) => index % 2 === 0), right: samples.filter((_, index) => index % 2 === 1) }
}
// The stretches of sound between stretches of silence, as [start, end).
function sounds(samples) {
  const found = []
  for (let at = 0; at < samples.length; at++) {
    if (samples[at] === 0) continue
    const start = at
    while (at < samples.length && samples[at] !== 0) at++
    found.push([start, at])
  }
  return found
}
// The source frames of one stretch; both channels must agree on them.
function sourceFrames({ left, right }, [start, end]) {
  return Array.from({ length: end - start }, (_, index) => {
    const frame = frameOf(left[start + index])
    assert.equal(left[start + index], value(frame)); assert.equal(right[start + index], -value(frame))
    return frame
  })
}
// Where a stretch does not go on with the next source frame of a loop.
const breaks = (frames, period) => frames.flatMap((frame, index) => index && frame !== (frames[index - 1] + 1) % period ? [index] : [])
const transport = (...args) => startProgram(join(installed, 'music-transport'), ['play', '--output', output, ...args])
const playing = program => program.until(() => program.lines.some(line => JSON.parse(line).kind === 'playing'), 'playing')
async function finished(program) {
  assert.equal(await program.ended, 0, program.text())
  const last = program.json().at(-1)
  assert.deepEqual([last.kind, last.success], ['stopped', true], program.text())
  return last
}

try {
  const missing = spawnSync(join(installed, 'music-transport'), ['play', '--output', 'plughw:CARD=Nothing,DEV=0', '--file', (await ramp(10)).path], { encoding: 'utf8' })
  assert.equal(missing.status, 1)
  assert.equal(JSON.parse(missing.stdout.trim().split('\n').at(-1)).kind, 'error')
  console.log('PASS refused an output that is not there')

  {
    const file = await ramp(24_000)
    const heard = await record(async () => finished(transport('--file', file.path)))
    assert.equal(heard.result.reason, 'finished')
    assert.deepEqual(heard.result.device, { id: output, name: heard.result.device.name, outputs: 2 })
    const found = sounds(heard.left)
    assert.equal(found.length, 1, JSON.stringify(found))
    const frames = sourceFrames(heard, found[0])
    assert.deepEqual([frames[0], frames.at(-1), breaks(frames, Infinity).length], [0, 23_999, 0])
    console.log('PASS played every sample of a file once')
  }
  {
    const period = 1000, file = await ramp(period)
    const heard = await record(async () => {
      const program = transport('--loop', '--file', file.path)
      await playing(program); await delay(400)
      program.tell({ kind: 'pause' }); await program.until(() => program.json().at(-1).kind === 'paused', 'paused'); await delay(200)
      program.tell({ kind: 'resume' }); await program.until(() => program.json().at(-1).kind === 'playing', 'playing'); await delay(400)
      program.tell({ kind: 'stop' })
      return finished(program)
    })
    const found = sounds(heard.left)
    assert.equal(found.length, 2, JSON.stringify(found))
    const [before, after] = found.map(part => sourceFrames(heard, part))
    assert.equal(before[0], 0)
    assert.deepEqual([breaks(before, period), breaks(after, period)], [[], []])
    assert.equal(after[0], (before.at(-1) + 1) % period, 'the loop goes on where it was paused')
    assert.ok(before.length > period * 10 && after.length > period * 10)
    console.log(`PASS looped ${Math.floor((before.length + after.length) / period)} times without a gap, across a pause`)
  }
  {
    const file = await ramp(48_000)
    const heard = await record(async () => {
      const program = transport('--file', file.path)
      await playing(program); await delay(200)
      program.tell({ kind: 'seek', seconds: 0.75 })
      return finished(program)
    })
    const frames = sounds(heard.left).flatMap(part => sourceFrames(heard, part)), jumps = breaks(frames, Infinity)
    assert.equal(jumps.length, 1, JSON.stringify(jumps))
    assert.deepEqual([frames[jumps[0]], frames.at(-1)], [36_000, 47_999])
    console.log('PASS sought to an exact frame')
  }
  {
    // Held up for longer than its queue lasts, the program runs dry.
    const file = await ramp(60_000), dry = 2, position = 1024
    const heard = await record(async () => {
      const program = transport('--file', file.path)
      await playing(program)
      for (let count = 0; count < dry; count++) {
        await delay(250); program.child.kill('SIGSTOP'); await delay(100); program.child.kill('SIGCONT')
      }
      return finished(program)
    })
    const parts = sounds(heard.left).map(part => ({ start: part[0], frames: sourceFrames(heard, part) }))
    assert.equal(parts.length, dry + 1, JSON.stringify(parts.map(({ start, frames }) => [start, frames.length])))
    for (const { start, frames } of parts) {
      assert.deepEqual(breaks(frames, Infinity).map(at => [frames[at - 1], frames[at]]), [])
      // The driver knows its position to within a block.
      const early = (start - parts[0].start) - (frames[0] - parts[0].frames[0])
      assert.ok(Math.abs(early) <= position, `the file went on ${early} frames off its time`)
    }
    assert.equal(parts.at(-1).frames.at(-1), 59_999)
    console.log(`PASS went on at the right time after the output ran dry ${dry} times`)
  }
  {
    const from = 44_100, tone = await wave(from / 2, from, 1, frame => Math.sin(2 * Math.PI * 1000 * frame / from) / 2)
    const heard = await record(async () => finished(transport('--file', tone.path)))
    const loud = heard.left.findIndex(sample => Math.abs(sample) > 1e-3)
    const errors = Array.from({ length: 9 }, (_, shift) => {
      let worst = 0
      for (let frame = 1000; frame < rate / 2 - 1000; frame++) {
        const expected = Math.sin(2 * Math.PI * 1000 * frame / rate) / 2, at = loud - 4 + shift + frame
        worst = Math.max(worst, Math.abs(heard.left[at] - expected), Math.abs(heard.right[at] - expected))
      }
      return worst
    })
    assert.ok(Math.min(...errors) < 1e-3, `off by ${Math.min(...errors)}`)
    console.log(`PASS converted 44100 Hz mono to the ${rate} Hz stereo output, off by at most ${Math.min(...errors).toExponential(1)}`)
  }
  {
    const heard = await record(async () => {
      let sent = 0
      const live = openPcmOutput({ output, executable: join(installed, 'music-pcm-output'), provideBlock({ frames }) {
        const block = Buffer.alloc(frames * 8)
        for (let frame = 0; frame < frames; frame++, sent++) {
          block.writeFloatLE(value(sent % 60_000), frame * 8); block.writeFloatLE(-value(sent % 60_000), frame * 8 + 4)
        }
        return block
      } })
      const info = await live.ready, clock = await live.clock
      await delay(1000); live.stop()
      return { info, clock, final: await live.completion }
    })
    const found = sounds(heard.left)
    assert.equal(found.length, 1, JSON.stringify(found))
    const frames = sourceFrames(heard, found[0])
    assert.equal(frames[0], 0); assert.deepEqual(breaks(frames, 60_000), [])
    assert.ok(frames.length > rate / 2)
    assert.equal(heard.result.final.underrunFrames, '0')
    console.log(`PASS played ${frames.length} live samples in blocks of ${heard.result.info.blockFrames} without an underrun`)
  }
  {
    // One second and a half: a 48 kHz region at 0, a 44.1 kHz one at 0.5 and
    // the first one again at 1.25 seconds.
    const first = await ramp(4800), second = await wave(4410, 44_100, 2, () => 0.25)
    const starts = [0, 0.5, 1.25], fileRate = 44_100
    const plan = { schemaVersion: 1, kind: 'wave-arrangement', duration: 1.25 + 4800 / rate,
      assets: [{ id: 'a', ...first }, { id: 'b', ...second }],
      regions: starts.map((startSeconds, index) => ({ id: `r${index}`, asset: index === 1 ? 'b' : 'a', startSeconds, offsetFrames: 0,
        frameCount: index === 1 ? 4410 : 4800, repeat: 1, exportStartFrame: startSeconds * fileRate })) }
    const path = join(root, 'plan.json'), rendered = join(root, 'rendered.wav')
    await writeFile(path, JSON.stringify(plan))
    const arrangement = join(installed, 'music-arrangement')
    const heard = await record(async () => finished(startProgram(arrangement, ['play', '--file', path, '--output', output])))
    // The converted region begins with the short rise of its filter.
    const begins = [heard.left.indexOf(value(0)), 0, heard.left.lastIndexOf(value(0))]
    begins[1] = heard.left.findIndex((sample, at) => at > begins[0] + 4800 + 100 && sample > 0.125)
    const placed = begins.map(at => (at - begins[0]) / rate)
    placed.forEach((seconds, index) => assert.ok(Math.abs(seconds - starts[index]) <= 2 / rate, `region ${index} began at ${seconds} s`))
    for (const at of [begins[0], begins[2]]) assert.deepEqual(breaks(sourceFrames(heard, [at, at + 4800]), Infinity), [])
    const render = spawnSync(arrangement, ['render', '--file', path, '--output', rendered], { encoding: 'utf8' })
    assert.equal(render.status, 0, render.stdout + render.stderr)
    const bytes = await readFile(rendered), exported = JSON.parse(render.stdout.trim().split('\n').at(-1))
    // A rendered file is always 44.1 kHz. That region is copied into it; the
    // others are converted, which keeps the slope of their ramp.
    const [firstStart, secondStart, lastStart] = starts.map(seconds => seconds * fileRate), sample = frame => bytes.readFloatLE(44 + frame * 8)
    assert.deepEqual([exported.kind, exported.sampleRate, exported.channels, exported.frames], ['rendered', fileRate, 2, lastStart + 4410])
    for (let frame = 0; frame < 4410; frame++) assert.equal(sample(secondStart + frame), 0.25, `rendered frame ${secondStart + frame}`)
    for (const start of [firstStart, lastStart]) {
      for (let frame = 200; frame < 4410 - 200; frame++) {
        assert.ok(Math.abs(sample(start + frame) - value(frame * rate / fileRate)) < 1e-5, `rendered frame ${start + frame}`)
      }
    }
    assert.equal(sample(10_000), 0)
    console.log(`PASS arranged regions at ${placed.map(seconds => seconds.toFixed(5)).join(', ')} s and rendered them to a file`)
  }
  {
    const program = transport('--loop', '--file', (await ramp(1000)).path)
    await playing(program)
    // The write returns only when the program has let go of the card.
    const pulled = startProgram('sh', ['-c', `echo snd_aloop.0 > ${unplug}`])
    assert.equal(await program.ended, 1, program.text())
    assert.ok(program.json().some(event => event.kind === 'error'), program.text())
    assert.equal(await pulled.ended, 0, pulled.text())
    console.log('PASS stopped with an error when the card was unplugged')
  }
} finally {
  killPrograms()
  await rm(root, { recursive: true, force: true })
}
