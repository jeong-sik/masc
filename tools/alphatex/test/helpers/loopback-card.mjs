// Sound played into an ALSA loopback card and recorded from its other end,
// sample for sample.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdtemp, readFile, stat, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { startProgram } from './line-program.mjs'

export const rate = 48_000
export const root = await mkdtemp(join(tmpdir(), 'masc-alsa-audio-'))
// What is played on device 0 of a card is recorded on its device 1.
export const playbackEnd = card => `plughw:CARD=${card},DEV=0`, captureEnd = card => `plughw:CARD=${card},DEV=1`
let files = 0

// Source frame n is a value of its own, exact in Float32 and never silent.
const steps = 65_536
export const value = frame => (frame + 1) / steps
const frameOf = sample => Math.round(sample * steps) - 1
export async function wave(frames, sampleRate, channels, sample) {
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
export const ramp = (frames, sampleRate = rate) => wave(frames, sampleRate, 2, (frame, channel) => channel ? -value(frame) : value(frame))

// Records from before `run` starts until after it ends.
export async function record(run, card = 'Loopback') {
  const path = join(root, `${files++}.raw`)
  const recorder = startProgram('arecord', ['-q', '-D', `hw:CARD=${card},DEV=1`, '-f', 'FLOAT_LE', '-r', String(rate), '-c', '2', '-t', 'raw', path])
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
export function sounds(samples) {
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
export function sourceFrames({ left, right }, [start, end]) {
  return Array.from({ length: end - start }, (_, index) => {
    const frame = frameOf(left[start + index])
    assert.equal(left[start + index], value(frame)); assert.equal(right[start + index], -value(frame))
    return frame
  })
}
// Where a stretch does not go on with the next source frame of a loop.
export const breaks = (frames, period) => frames.flatMap((frame, index) => index && frame !== (frames[index - 1] + 1) % period ? [index] : [])
