import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { studioCommand } from '../studio-command.mjs'
import { readWaveMetadata } from '../wave-file.mjs'

function chunk(id, data) {
  const out = Buffer.alloc(8 + data.length + (data.length % 2))
  out.write(id)
  out.writeUInt32LE(data.length, 4)
  data.copy(out, 8)
  return out
}

function recording(samples, { bits = 16, channels = 1, float = false, valid = bits, mask = null } = {}) {
  const width = bits / 8
  const data = Buffer.alloc(width * samples.length)
  for (const [index, sample] of samples.entries()) {
    const offset = index * width
    if (float && bits === 32) data.writeFloatLE(sample, offset)
    else if (float) data.writeDoubleLE(sample, offset)
    else if (bits === 8) data[offset] = sample + 128
    else data.writeIntLE(sample, offset, width)
  }
  const fmt = Buffer.alloc(mask === null ? 16 : 40)
  const tag = float ? 3 : 1
  fmt.writeUInt16LE(mask === null ? tag : 0xfffe)
  fmt.writeUInt16LE(channels, 2)
  fmt.writeUInt32LE(48000, 4)
  fmt.writeUInt32LE(48000 * width * channels, 8)
  fmt.writeUInt16LE(channels * width, 12)
  fmt.writeUInt16LE(bits, 14)
  if (mask !== null) {
    fmt.writeUInt16LE(22, 16)
    fmt.writeUInt16LE(valid, 18)
    fmt.writeUInt32LE(mask, 20)
    fmt.writeUInt32LE(tag, 24)
    Buffer.from('00001000800000aa00389b71', 'hex').copy(fmt, 28)
  }
  return chunk('RIFF', Buffer.concat([Buffer.from('WAVE'), chunk('fmt ', fmt), chunk('JUNK', Buffer.from('odd')), chunk('data', data)]))
}

function outputChunk(base64, name) {
  const bytes = Buffer.from(base64, 'base64')
  assert.equal(bytes.readUInt32LE(4), bytes.length - 8)
  for (let at = 12; at < bytes.length;) {
    const size = bytes.readUInt32LE(at + 4)
    if (bytes.toString('latin1', at, at + 4) === name) return bytes.subarray(at + 8, at + 8 + size)
    at += 8 + size + (size % 2)
  }
}

async function setup(t) {
  const root = await mkdtemp(join(tmpdir(), 'studio-recording-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const run = request => studioCommand(root, request)
  const load = bytes => run({ op: 'import', name: '합주.WAV', data: bytes.toString('base64') })
  return { root, run, load }
}

test('recording trim, gain and fades render both channels at the original frame boundaries and preserve original bytes', async t => {
  const { run, load } = await setup(t)
  const raw = recording([1,-1, 100,-100, 200,-200, 300,-300, 400,-400, 500,-500, 600,-600, 1,-1], { channels: 2 })
  const original = await load(raw)
  assert.equal(original.kind, 'audio')
  assert.deepEqual(original.source, { name: '합주.WAV' })
  assert.equal(original.audio.frames, 8)
  assert.equal(original.audio.sampleRate, 48000)
  assert.equal(original.audio.channels, 2)
  assert.deepEqual(original.audio.peaks[2], [-200 / 32768, 200 / 32768])
  const audioEdit = { startFrame: 1, endFrame: 7, gainDb: 20 * Math.log10(2), fadeInFrames: 3, fadeOutFrames: 3 }
  const cmd = { id: original.id, revision: original.revision, audioEdit }
  const preview = await run({ ...cmd, op: 'export', format: 'wav' })
  const untouched = await run({ op: 'open', id: original.id })
  assert.deepEqual(untouched.audio, original.audio)
  const save = await run({ ...cmd, op: 'save' })
  assert.deepEqual((await run({ op: 'open', id: original.id })).audio.edit, audioEdit)
  const rendered = await run({ op: 'export', format: 'wav', id: original.id, revision: save.revision })
  assert.deepEqual(rendered, preview)
  const pcm = outputChunk(rendered.data, 'data')
  const values = Array.from({ length: pcm.length / 2 }, (_, i) => pcm.readInt16LE(i * 2))
  assert.deepEqual(values, [0,0, 200,-200, 600,-600, 800,-800, 500,-500, 0,0])
  assert.equal(outputChunk(rendered.data, 'JUNK'), undefined)
  assert.equal((await run({ op: 'export', format: 'original', id: original.id })).data, raw.toString('base64'))
  await assert.rejects(run({ ...cmd, op: 'save' }), e => e.studioCode === 'conflict')
  const alternate = await run({ ...cmd, op: 'save-as', title: '테이크 B', audioEdit: original.audio.edit })
  assert.deepEqual(alternate.audio.edit, original.audio.edit)
  assert.notEqual(alternate.id, save.id)
  assert.equal((await run({ op: 'list' })).projects.length, 2)
  assert.equal((await run({ op: 'export', id: alternate.id, format: 'original' })).data, raw.toString('base64'))
})

test('WAV exports retain source encoding, channel mask and significant bits, including odd-byte trims', async t => {
  const { run, load } = await setup(t)
  for (const bits of [8, 16, 24, 32]) {
    const scale = 2 ** (bits - 1)
    const valid = bits === 32 ? 24 : bits
    const padding = 2 ** (bits - valid)
    const samples = [0, scale / 4, -scale / 4, scale - padding]
    const mask = bits === 32 ? 4 : null
    const bytes = recording(samples, { bits, valid, mask })
    const doc = await load(bytes)
    const edit = { ...doc.audio.edit, startFrame: 1, gainDb: 20 * Math.log10(2) }
    const out = await run({ op: 'export', id: doc.id, format: 'wav', audioEdit: edit })
    assert.deepEqual(outputChunk(out.data, 'fmt '), outputChunk(bytes.toString('base64'), 'fmt '))
    const data = outputChunk(out.data, 'data')
    assert.equal(data.length, 3 * bits / 8)
    const values = samples.slice(1).map((_, i) => bits === 8 ? data[i] - 128 : data.readIntLE(i * bits / 8, bits / 8))
    assert.deepEqual(values, [scale / 2, -scale / 2, scale - padding])
  }
  for (const bits of [32, 64]) {
    const bytes = recording([0.75, -0.25, 0], { bits, float: true })
    const doc = await load(bytes)
    const rendered = await run({ op: 'export', id: doc.id, format: 'wav', audioEdit: { ...doc.audio.edit, gainDb: 20 * Math.log10(2), endFrame: 2 } })
    const data = outputChunk(rendered.data, 'data')
    assert.equal(bits === 32 ? data.readFloatLE() : data.readDoubleLE(), 1.5)
    assert.equal(outputChunk(rendered.data, 'fact').readUInt32LE(), 2)
  }
})

test('Studio reads a complete odd final data chunk without a pad and exports a padded WAV', async t => {
  const { root, run, load } = await setup(t)
  for (const bits of [8, 24]) {
    const scale = 2 ** (bits - 1)
    const canonical = recording([0, scale / 2, -scale / 2], { bits })
    const raw = Buffer.from(canonical.subarray(0, -1))
    raw.writeUInt32LE(raw.length - 8, 4)
    const input = join(root, 'unpadded.wav')
    await writeFile(input, raw)
    await assert.rejects(readWaveMetadata(input), /exceeds RIFF bounds/)

    const doc = await load(raw)
    const id = doc.id
    assert.equal(doc.audio.frames, 3)
    const zoom = await run({ op: 'waveform', id, startFrame: 1, endFrame: 3 })
    assert.deepEqual(zoom.peaks, [[0.5, 0.5], [-0.5, -0.5]])
    assert.equal((await run({ op: 'export', id, format: 'original' })).data, raw.toString('base64'))
    const rendered = await run({ op: 'export', id, format: 'wav' })
    const packed = Buffer.from(rendered.data, 'base64')
    assert.deepEqual(outputChunk(rendered.data, 'data'), outputChunk(canonical.toString('base64'), 'data'))
    assert.equal(packed.length % 2, 0)
    assert.equal(packed.at(-1), 0)

    const missingSample = Buffer.from(raw.subarray(0, -1))
    missingSample.writeUInt32LE(missingSample.length - 8, 4)
    await assert.rejects(load(missingSample), /exceeds RIFF bounds/)
    const missingMiddlePad = Buffer.concat([raw, chunk('JUNK', Buffer.alloc(0))])
    missingMiddlePad.writeUInt32LE(missingMiddlePad.length - 8, 4)
    await assert.rejects(load(missingMiddlePad))
  }
})

test('invalid edits and malformed or empty WAV input leave the library and saved cut intact', async t => {
  const { run, load } = await setup(t)
  const bytes = recording([1,2,3,4])
  for (const bad of [bytes.subarray(0, -1), recording([]), recording([NaN], { bits: 32, float: true })]) await assert.rejects(load(bad))
  assert.deepEqual((await run({ op: 'list' })).projects, [])
  const doc = await load(bytes)
  for (const change of [{ startFrame: -1 }, { endFrame: 5 }, { startFrame: 4 }, { fadeOutFrames: 5 }, { gainDb: NaN }, { gainDb: 1e12 }, { endFrame: 1.5 }]) {
    await assert.rejects(run({ op: 'save', id: doc.id, revision: doc.revision, audioEdit: { ...doc.audio.edit, ...change } }), e => e.studioCode === 'invalid')
  }
  await assert.rejects(run({ op: 'save', id: doc.id, revision: doc.revision, parts: [] }), /Audio projects/)
  assert.equal((await run({ op: 'open', id: doc.id })).revision, doc.revision)
  const cut = endFrame => run({ op: 'save', id: doc.id, revision: doc.revision, audioEdit: { ...doc.audio.edit, endFrame } })
  const race = await Promise.allSettled([cut(2), cut(3)])
  assert.equal(race.filter(x => x.status === 'fulfilled').length, 1)
  assert.equal(race.find(x => x.status === 'rejected').reason.studioCode, 'conflict')
})

test('zoom reads only the selected source frames when a nearby impulse shares its overview bin', async t => {
  const { run, load } = await setup(t)
  const samples = Array(48000).fill(0)
  samples[30] = 32000
  const doc = await load(recording(samples))
  assert.ok(doc.audio.peaks[0][1] > 0.9)
  const request = { op: 'waveform', id: doc.id, revision: doc.revision, startFrame: 0, endFrame: 16 }
  assert.deepEqual((await run(request)).peaks, Array.from({length: 16}, () => [0, 0]))
  assert.deepEqual((await run({...request, startFrame: 30, endFrame: 31})).peaks, [[32000 / 32768, 32000 / 32768]])
  await assert.rejects(run({...request, endFrame: 48001}), /range/)
})
