// @vitest-environment node
import { expect, it } from 'vitest'
import { encodeRenderedAudio, type AudioTarget } from './audio-codec'
import { channelsOf, header } from './audio-pcm'

const frames = 44_101
function signal() {
  const pcm = new DataView(new ArrayBuffer(frames * 4))
  for (let frame = 0; frame < frames; frame++) {
    pcm.setInt16(frame * 4, Math.round(Math.sin(frame / 12) * 16384), true)
    pcm.setInt16(frame * 4 + 2, Math.round(Math.cos(frame / 8) * 8192), true)
  }
  pcm.setInt16(0, -32768, true)
  pcm.setInt16(2, 32767, true)
  const wave = new Blob([header(frames), pcm.buffer], { type: 'audio/wav' })
  return { wave, pcm }
}

it('writes every signed sample in big endian in an AIFF, including a partial block and both channels', async () => {
  const { wave, pcm } = signal()
  const onProgress: number[] = []
  const aiff = await encodeRenderedAudio({ wave, format: { kind: 'aiff' } }, ratio => onProgress.push(ratio))
  expect(aiff.type).toBe('audio/aiff')
  expect(aiff.size).toBe(frames * 4 + 54)
  const bytes = Buffer.from(await aiff.arrayBuffer())
  expect(bytes.toString('ascii', 0, 4)).toBe('FORM')
  expect(bytes.readUInt32BE(4)).toBe(bytes.length - 8)
  expect(bytes.toString('ascii', 8, 16)).toBe('AIFFCOMM')
  expect(bytes.readUInt32BE(16)).toBe(18)
  expect(bytes.readUInt16BE(20)).toBe(2)
  expect(bytes.readUInt32BE(22)).toBe(frames)
  expect(bytes.readUInt16BE(26)).toBe(16)
  const exponent = bytes.readUInt16BE(28) - 16383
  expect(Number(bytes.readBigUInt64BE(30)) * 2 ** (exponent - 63)).toBe(44100)
  expect(bytes.toString('ascii', 38, 42)).toBe('SSND')
  expect(bytes.readUInt32BE(42)).toBe(pcm.byteLength + 8)
  expect(bytes.readBigUInt64BE(46)).toBe(0n)
  expect(bytes.subarray(54).swap16().equals(Buffer.from(pcm.buffer))).toBe(true)
  expect(Buffer.from(await wave.slice(44).arrayBuffer()).equals(Buffer.from(pcm.buffer))).toBe(true)
  expect(onProgress.length).toBeGreaterThan(0)
  expect(onProgress.every((p, i) => p < 1 && p > (onProgress[i - 1] ?? 0))).toBe(true)
})

it('deinterleaves the full 16-bit range without clipping or swapping stereo channels', () => {
  const { pcm } = signal()
  const [left, right] = channelsOf(pcm)
  expect(left?.[0]).toBe(-1)
  expect(right?.[0]).toBe(32767 / 32768)
  expect(left?.every((n, i) => n * 32768 === pcm.getInt16(i * 4, true))).toBe(true)
  expect(right?.every((n, i) => n * 32768 === pcm.getInt16(i * 4 + 2, true))).toBe(true)
})

it('finishes libFLAC with stream information for the exact number of stereo samples', async () => {
  const { wave } = signal()
  const file = await encodeRenderedAudio({ wave, format: { kind: 'flac', compression: 5 } }, () => {})
  const bytes = Buffer.from(await file.arrayBuffer())
  expect(file.type).toBe('audio/flac')
  expect(bytes.toString('ascii', 0, 4)).toBe('fLaC')
  const format = bytes.readBigUInt64BE(18)
  expect(format >> 44n).toBe(44100n)
  expect(((format >> 41n) & 7n) + 1n).toBe(2n)
  expect(((format >> 36n) & 31n) + 1n).toBe(16n)
  expect(Number(format & 0xfffffffffn)).toBe(frames)
  expect(file.size).toBeLessThan(wave.size)
})

it('writes Vorbis identification and stereo sample rate followed by a complete Ogg stream', async () => {
  const { wave } = signal()
  const file = await encodeRenderedAudio({ wave, format: { kind: 'ogg', quality: 4 } }, () => {})
  const bytes = Buffer.from(await file.arrayBuffer())
  expect(file.type).toBe('audio/ogg')
  const start = 27 + bytes.readUInt8(26)
  expect(bytes.toString('ascii', start + 1, start + 7)).toBe('vorbis')
  expect(bytes.readUInt8(start + 11)).toBe(2)
  expect(bytes.readUInt32LE(start + 12)).toBe(44100)
  let offset = 0, last = 0
  while (offset < bytes.length) {
    expect(bytes.toString('ascii', offset, offset + 4)).toBe('OggS')
    last = offset
    const table = offset + 27, end = table + bytes.readUInt8(offset + 26)
    offset = end + bytes.subarray(table, end).reduce((n, size) => n + size, 0)
  }
  expect(offset).toBe(bytes.length)
  expect(bytes.readUInt8(last + 5) & 4).toBe(4)
  expect(bytes.readBigUInt64LE(last + 6)).toBe(BigInt(frames))
})

it('writes distinct LAME CBR and VBR streams with patched frame and byte counts', async () => {
  const { wave } = signal()
  const encode = (format: AudioTarget) => encodeRenderedAudio({ wave, format }, () => {})
  const fixed = await encode({ kind: 'mp3', rateControl: { mode: 'cbr', kbps: 192 } })
  const variable = await encode({ kind: 'mp3', rateControl: { mode: 'vbr', quality: 3 } })
  for (const [file, tag] of [[fixed, 'Info'], [variable, 'Xing']] as const) {
    expect(file.type).toBe('audio/mpeg')
    const bytes = Buffer.from(await file.arrayBuffer())
    const index = bytes.indexOf(tag)
    expect(index).toBeGreaterThan(0)
    expect(bytes.readUInt32BE(index + 4) & 3).toBe(3)
    expect(bytes.readUInt32BE(index + 8)).toBeGreaterThan(0)
    expect(bytes.readUInt32BE(index + 12)).toBe(bytes.length)
  }
  expect(fixed.size).not.toBe(variable.size)
})

it('rejects wrong lengths, unsupported input and out-of-range settings before loading a compressor', async () => {
  const { wave } = signal()
  for (const broken of [wave.slice(1), wave.slice(0, 44), wave.slice(0, -4), new Blob([new Uint8Array(wave.size)])])
    await expect(encodeRenderedAudio({ wave: broken, format: { kind: 'aiff' } }, () => {})).rejects.toThrow()
  const invalid: AudioTarget[] = [
    { kind: 'ogg', quality: -2 }, { kind: 'flac', compression: 9 },
    { kind: 'mp3', rateControl: { mode: 'vbr', quality: 10 } },
  ]
  for (const format of invalid) await expect(encodeRenderedAudio({ wave, format }, () => {})).rejects.toThrow()
})
