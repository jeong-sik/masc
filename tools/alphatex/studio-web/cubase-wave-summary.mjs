// A kept waveform summary of one audio file: for every 1024 frames, the
// lowest and highest sample across channels, their RMS, and where in the
// block the largest sample lies. The host makes it
// from the files a library Cubase project's clips name, or Studio from a
// picked folder; Studio draws from it and Keepers read levels from it. The
// audio itself is not kept.
//
// Layout, little-endian: "MSWV", u32 version, f64 rate, f64 frames, u32
// channels, u32 frames per block, f64 file size and f64 modification time of
// the file it was made from, then per block i16 lowest, i16 highest, u16 RMS,
// u16 frame of the largest sample within the block. 16 bits keep levels down
// to about -90 dB, where 8 would end at -42 dB. The frame is the middle of the
// 128-frame piece holding that sample, so a click is placed to about 3 ms
// rather than to the block's 21 ms.
import { blockFrames, coarser } from './cubase-audio.mjs'

export class SummaryError extends Error {}
const refuse = message => { throw new SummaryError(message) }
export const summaryFrames = 1024
const magic = [0x4d, 0x53, 0x57, 0x56]
const version = 1
const headerBytes = 48
const blockBytes = 8
// 2^31 frames: twelve hours of 48 kHz audio, a 16.8 MB summary.
const maxBlocks = 2 ** 21
const sampleScale = 32767
const levelScale = 65535

// Joins the finest blocks of filePeaks into summary blocks.
export function peaksSummary({ rate, frames, channels, levels: [finest], squares }) {
  const join = summaryFrames / blockFrames, blocks = Math.ceil(frames / summaryFrames)
  const min = new Float32Array(blocks), max = new Float32Array(blocks), rms = new Float32Array(blocks), peakAt = new Uint16Array(blocks)
  for (let b = 0; b < blocks; b++) {
    let low = Infinity, high = -Infinity, sum = 0, largest = -1
    for (let i = b * join; i < Math.min(finest.min.length, (b + 1) * join); i++) {
      if (finest.min[i] < low) low = finest.min[i]
      if (finest.max[i] > high) high = finest.max[i]
      const size = Math.max(-finest.min[i], finest.max[i])
      if (size > largest) {
        largest = size
        peakAt[b] = Math.min((i - b * join) * blockFrames + blockFrames / 2, frames - b * summaryFrames - 1)
      }
      sum += squares[i]
    }
    const samples = (Math.min(frames, (b + 1) * summaryFrames) - b * summaryFrames) * channels
    // A block with no finite sample is kept as silence.
    min[b] = low <= high ? low : 0
    max[b] = low <= high ? high : 0
    rms[b] = Math.sqrt(sum / samples)
  }
  return { rate, frames, channels, min, max, rms, peakAt }
}

// Whether a file of this many frames fits a summary; checked before reading.
export const summaryFits = frames => Math.ceil(frames / summaryFrames) <= maxBlocks

// Float files may hold samples past full scale; they are kept at full scale.
const sample = v => Math.round(Math.max(-1, Math.min(1, v)) * sampleScale)

// `file` is the size and modification time of the audio file it was made
// from, so a later reader can tell whether the file changed.
export function encodeSummary({ rate, frames, channels, min, max, rms, peakAt }, file) {
  if (min.length > maxBlocks) refuse('Audio file too long to summarize')
  const view = new DataView(new ArrayBuffer(headerBytes + min.length * blockBytes))
  magic.forEach((byte, i) => view.setUint8(i, byte))
  view.setUint32(4, version, true)
  view.setFloat64(8, rate, true)
  view.setFloat64(16, frames, true)
  view.setUint32(24, channels, true)
  view.setUint32(28, summaryFrames, true)
  view.setFloat64(32, file.bytes, true)
  view.setFloat64(40, file.modified, true)
  for (let b = 0, at = headerBytes; b < min.length; b++, at += blockBytes) {
    view.setInt16(at, sample(min[b]), true)
    view.setInt16(at + 2, sample(max[b]), true)
    view.setUint16(at + 4, Math.round(Math.min(1, rms[b]) * levelScale), true)
    view.setUint16(at + 6, peakAt[b], true)
  }
  return new Uint8Array(view.buffer)
}

export function decodeSummary(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
  if (bytes.byteLength < headerBytes || magic.some((byte, i) => view.getUint8(i) !== byte)) refuse('Not a waveform summary')
  if (view.getUint32(4, true) !== version) refuse('Unknown waveform summary version')
  const rate = view.getFloat64(8, true), frames = view.getFloat64(16, true), channels = view.getUint32(24, true)
  if (!(rate > 0 && Number.isFinite(rate))) refuse('Invalid waveform summary rate')
  if (channels < 1) refuse('Invalid waveform summary channels')
  if (!Number.isSafeInteger(frames) || frames < 0) refuse('Invalid waveform summary length')
  if (view.getUint32(28, true) !== summaryFrames) refuse('Unknown waveform summary block')
  const blocks = Math.ceil(frames / summaryFrames)
  if (blocks > maxBlocks || bytes.byteLength !== headerBytes + blocks * blockBytes) refuse('Waveform summary does not hold its frames')
  const min = new Float32Array(blocks), max = new Float32Array(blocks), rms = new Float32Array(blocks), peakAt = new Uint16Array(blocks)
  for (let b = 0, at = headerBytes; b < blocks; b++, at += blockBytes) {
    min[b] = view.getInt16(at, true) / sampleScale
    max[b] = view.getInt16(at + 2, true) / sampleScale
    rms[b] = view.getUint16(at + 4, true) / levelScale
    peakAt[b] = view.getUint16(at + 6, true)
    if (min[b] > max[b] || b * summaryFrames + peakAt[b] >= frames || peakAt[b] >= summaryFrames) refuse('Invalid waveform summary block')
  }
  return { rate, frames, channels, file: { bytes: view.getFloat64(32, true), modified: view.getFloat64(40, true) }, min, max, rms, peakAt }
}

// What the arrange view draws from: the summary blocks as the finest level.
export function summaryPeaks({ rate, frames, channels, min, max }) {
  return { rate, frames, channels, levels: coarser({ frames: summaryFrames, min, max }) }
}
