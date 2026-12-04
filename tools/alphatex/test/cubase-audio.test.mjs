import test from 'node:test'
import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { AudioFileError, audioFormat, blockFrames, filePeaks, indexFiles, matchClipFile, peakBetween } from '../studio-web/cubase-audio.mjs'
import { chunk, pcm, wave } from './cubase-fixture.mjs'

// 48000 Hz as an 80-bit extended float.
const rate48k = Buffer.from([0x40, 0x0e, 0xbb, 0x80, 0, 0, 0, 0, 0, 0])

function aiff(samples, { channels, bits, compression = null, float = false, le = false }) {
  const comm = Buffer.alloc(compression ? 23 : 18)
  comm.writeInt16BE(channels, 0)
  comm.writeUInt32BE(samples.length / channels, 2)
  comm.writeInt16BE(bits, 6)
  rate48k.copy(comm, 8)
  if (compression) comm.write(compression, 18, 'latin1')
  const ssnd = Buffer.concat([Buffer.alloc(8), pcm(samples, { bits, float, le })])
  const body = Buffer.concat([Buffer.from(compression ? 'AIFC' : 'AIFF'), chunk('COMM', comm, false), chunk('SSND', ssnd, false)])
  const head = Buffer.alloc(8)
  head.write('FORM', 0, 'latin1')
  head.writeUInt32BE(body.length, 4)
  return new File([Buffer.concat([head, body])], 'take.aif')
}

// Two channels over 300 frames: the left channel peaks in the first block,
// the right channel dips in the third.
const frames = 300
const stereo = Array.from({ length: frames * 2 }, (_, i) => {
  const frame = i >> 1
  if (i % 2 === 0) return frame === 5 ? 0.75 : 0
  return frame === 2 * blockFrames + 3 ? -0.5 : 0.25
})
const mono = stereo.filter((_, i) => i % 2 === 0)

test('reads the format of WAV, RF64, AIFF and AIFC files', async () => {
  const cases = [
    [wave(stereo, { channels: 2, bits: 16 }), { kind: 'int16', channels: 2, frames, littleEndian: true }],
    [wave(mono, { channels: 1, bits: 24, extra: [chunk('bext', Buffer.alloc(603))] }), { kind: 'int24', channels: 1, frames }],
    [wave(stereo, { channels: 2, bits: 32, float: true, extensible: true }), { kind: 'float32', channels: 2, frames }],
    [wave(mono, { channels: 1, bits: 8 }), { kind: 'int8u', channels: 1, frames }],
    [wave(stereo, { channels: 2, bits: 24, rf64: true }), { kind: 'int24', channels: 2, frames }],
    [aiff(stereo, { channels: 2, bits: 16 }), { kind: 'int16', channels: 2, frames, littleEndian: false, rate: 48000 }],
    [aiff(mono, { channels: 1, bits: 16, compression: 'sowt', le: true }), { kind: 'int16', channels: 1, frames, littleEndian: true }],
    [aiff(stereo, { channels: 2, bits: 32, compression: 'fl32', float: true }), { kind: 'float32', channels: 2, frames, littleEndian: false }],
  ]
  for (const [file, expected] of cases) {
    const f = await audioFormat(file)
    for (const [key, value] of Object.entries(expected)) assert.equal(f[key], value, `${key} of ${JSON.stringify(expected)}`)
  }
  await assert.rejects(audioFormat(new File([Buffer.from('ID3\u0003\u0000\u0000\u0000\u0000\u0000\u0000\u0000\u0000')], 'a.mp3')), /Not a WAV or AIFF/)
  await assert.rejects(audioFormat(new File([], 'empty.wav')), /Not an audio file/)
})

test('keeps the lowest and highest sample of each block across channels', async () => {
  for (const file of [
    wave(stereo, { channels: 2, bits: 16 }),
    wave(stereo, { channels: 2, bits: 24 }),
    wave(stereo, { channels: 2, bits: 32, float: true }),
    aiff(stereo, { channels: 2, bits: 16 }),
    aiff(stereo, { channels: 2, bits: 24 }),
  ]) {
    const peaks = await filePeaks(file)
    const [finest] = peaks.levels
    const near = (a, b) => Math.abs(a - b) < 1e-3
    assert.equal(finest.min.length, Math.ceil(frames / blockFrames))
    assert.ok(near(finest.max[0], 0.75) && near(finest.min[0], 0), 'first block')
    assert.ok(near(finest.max[1], 0.25) && near(finest.min[1], 0), 'second block')
    assert.ok(near(finest.min[2], -0.5) && near(finest.max[2], 0.25), 'third block')
    assert.ok(near(peaks.levels.at(-1).max[0], 0.75) && near(peaks.levels.at(-1).min[0], -0.5), 'whole file')
    assert.deepEqual(peakBetween(peaks, blockFrames, 2 * blockFrames), { low: finest.min[1], high: finest.max[1] })
    assert.equal(peakBetween(peaks, frames, frames + 10), null)
  }
})

test('reads a span from coarse blocks without the audio beside it', async () => {
  // 2,000 frames at ±0.25, with a 0.75 spike at frame 5 and -0.5 at frame 1500.
  const samples = Array.from({ length: 2000 }, (_, i) => (i === 5 ? 0.75 : i === 1500 ? -0.5 : i % 2 ? 0.25 : -0.25))
  const peaks = await filePeaks(wave(samples, { channels: 1, bits: 32, float: true }))
  assert.ok(peaks.levels.length >= 3)
  assert.deepEqual(peakBetween(peaks, 200, 1300), { low: -0.25, high: 0.25 })
  assert.deepEqual(peakBetween(peaks, 0, 2000), { low: -0.5, high: 0.75 })
  // Inside one finest block the whole block counts.
  assert.deepEqual(peakBetween(peaks, 6, 7), { low: -0.25, high: 0.75 })
})

// Counts the reads a parser makes and can abort after the first one.
class CountingFile extends File {
  slices = 0
  onSlice = () => {}
  slice(...args) {
    this.slices++
    this.onSlice(this.slices)
    return super.slice(...args)
  }
}
const counted = (file, name) => new CountingFile([file], name)

test('walks many header chunks in few reads and refuses too many', async () => {
  const junk = n => Array.from({ length: n }, () => chunk('junk', Buffer.alloc(0)))
  const few = counted(wave(mono, { channels: 1, bits: 16, extra: junk(4000) }), 'few.wav')
  assert.equal((await audioFormat(few)).frames, frames)
  assert.ok(few.slices <= 3, `${few.slices} reads`)
  await assert.rejects(audioFormat(wave(mono, { channels: 1, bits: 16, extra: junk(5000) })), /Too many audio file chunks/)
  // An abort between header reads stops the walk.
  const controller = new AbortController()
  const long = counted(wave(mono, { channels: 1, bits: 16, extra: Array.from({ length: 3000 }, () => chunk('junk', Buffer.alloc(64))) }), 'long.wav')
  long.onSlice = () => controller.abort()
  await assert.rejects(filePeaks(long, { signal: controller.signal }), { name: 'AbortError' })
  assert.equal(long.slices, 1)
})

test('refuses malformed headers as audio file errors', async () => {
  const good = Buffer.from(await wave(stereo, { channels: 2, bits: 16 }).arrayBuffer())
  // A format chunk cut to eight bytes.
  const shortFormat = Buffer.concat([good.subarray(0, 12), chunk('fmt ', Buffer.alloc(8))])
  // An AIFF sound chunk whose offset runs past its own end.
  const aif = Buffer.from(await aiff(stereo, { channels: 2, bits: 16 }).arrayBuffer())
  const offsetAt = aif.indexOf('SSND') + 8
  aif.writeUInt32BE(0x7fffffff, offsetAt)
  for (const bytes of [good.subarray(0, 30), shortFormat, aif]) {
    await assert.rejects(filePeaks(new File([bytes], 'bad.wav')), AudioFileError)
  }
})

test('stops reading when the view no longer wants the peaks', async () => {
  const controller = new AbortController()
  controller.abort()
  await assert.rejects(filePeaks(wave(stereo, { channels: 2, bits: 16 }), { signal: controller.signal }), { name: 'AbortError' })
})

test('finds a clip file by name and by the folder Cubase stored', () => {
  const at = path => ({ name: path.split('/').at(-1), webkitRelativePath: path })
  const picked = [at('Song/Audio/kick.wav'), at('Song/Old/Audio/kick.wav'), at('Song/Audio/snare.wav'), at('Song/Edits/snare.wav')]
  const files = indexFiles(picked)
  const clip = (file, folder) => ({ name: file, file, folder, secondsPerSample: 1 / 48000 })
  assert.equal(matchClipFile(clip('kick.wav', '/Volumes/Studio/Song/Audio/'), files), picked[0])
  assert.equal(matchClipFile(clip('snare.wav', '/Volumes/Studio/Song/Edits/'), files), picked[3])
  // Equally good matches are not guessed between.
  assert.equal(matchClipFile(clip('snare.wav', '/Volumes/Studio/Other/'), files), null)
  assert.equal(matchClipFile(clip('tom.wav', '/Song/Audio/'), files), null)
  // A decomposed Hangul name still matches the composed name Cubase stored.
  const decomposed = at('Song/Audio/' + '베이스.wav'.normalize('NFD'))
  assert.equal(matchClipFile(clip('베이스.wav', '/Song/Audio/'), indexFiles([decomposed])), decomposed)
})
