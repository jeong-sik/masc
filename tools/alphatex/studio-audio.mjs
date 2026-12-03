import { inspectWaveBuffer, waveBytesAt, waveHandleMetadata } from './wave-file.mjs'

// One min/max pair per column of the whole-file overview. A short source gets
// one pair per frame; editing and exporting always use original frame indices.
const overviewColumns = 1024
const importOptions = { allowUnpaddedFinalData: true }
const editKeys = ['startFrame', 'endFrame', 'gainDb', 'fadeInFrames', 'fadeOutFrames']
function invalid(message) { throw Object.assign(new Error(message), { studioCode: 'invalid' }) }

async function sourceFormat(bytes) {
  const { metadata, formatOffset, formatBytes } = await inspectWaveBuffer(bytes, importOptions)
  const { encoding, bitsPerSample, validBits } = metadata
  if (metadata.frames === 0n) invalid('Choose a WAV file with audio frames')
  if (encoding === 'pcm' && ![8, 16, 24, 32].includes(bitsPerSample)) invalid('Use 8, 16, 24 or 32-bit PCM WAV')
  if (encoding === 'float' && validBits !== bitsPerSample) invalid('Invalid floating-point WAV precision')
  return { ...metadata, frames: Number(metadata.frames), formatOffset, formatBytes }
}

function sampleCodec({ encoding, bitsPerSample, validBits }) {
  const width = bitsPerSample / 8
  if (encoding === 'float') {
    return {
      width,
      read: width === 4 ? (b, pos) => b.readFloatLE(pos) : (b, pos) => b.readDoubleLE(pos),
      write(b, pos, sample) {
        const result = width === 4 ? Math.fround(sample) : sample
        if (!Number.isFinite(result)) invalid('Gain exceeds the floating-point range of this WAV')
        if (width === 4) b.writeFloatLE(result, pos)
        else b.writeDoubleLE(result, pos)
      },
    }
  }
  // Extensible PCM keeps valid bits at the most significant end of a sample.
  // Eight-bit WAV is offset binary, wider PCM is signed little-endian.
  const padding = 2 ** (bitsPerSample - validBits)
  const scale = 2 ** (validBits - 1)
  return {
    width,
    read(b, pos) {
      const sample = width === 1 ? b[pos] - 128 : b.readIntLE(pos, width)
      return Math.floor(sample / padding) / scale
    },
    write(b, pos, sample) {
      const value = Math.max(-scale, Math.min(scale - 1, Math.round(sample * scale))) * padding
      if (width === 1) b[pos] = value + 128
      else b.writeIntLE(value, pos, width)
    },
  }
}

function sourcePeaks(bytes, source, frames, startOffset) {
  const { blockAlign } = source
  const { width, read } = sampleCodec(source)
  const bins = Math.min(frames, overviewColumns)
  const peaks = []
  let pos = startOffset
  for (let bin = 0; bin < bins; bin++) {
    const end = startOffset + Math.floor((bin + 1) * frames / bins) * blockAlign
    let min = Infinity, max = -Infinity
    for (; pos < end; pos += width) {
      const value = read(bytes, pos)
      if (!Number.isFinite(value)) invalid('WAV contains a non-finite sample')
      min = Math.min(min, value)
      max = Math.max(max, value)
    }
    peaks.push([min, max])
  }
  return peaks
}

export async function importStudioAudio(bytes) {
  const source = await sourceFormat(bytes)
  const { sampleRate, channels, frames, dataOffset } = source
  return { sampleRate, channels, frames, peaks: sourcePeaks(bytes, source, frames, dataOffset) }
}

export async function zoomStudioAudio(file, startFrame, endFrame, waveform) {
  const source = await waveHandleMetadata(file, waveform, importOptions)
  if (!Number.isSafeInteger(startFrame) || !Number.isSafeInteger(endFrame) ||
      startFrame < 0 || startFrame >= endFrame || endFrame > waveform.frames) invalid('Choose a source frame range inside the WAV')
  const frames = endFrame - startFrame
  const samples = await waveBytesAt(file, source.dataOffset + startFrame * source.blockAlign, frames * source.blockAlign)
  return { startFrame, endFrame, peaks: sourcePeaks(samples, source, frames, 0) }
}

export function fullAudioEdit(frames) {
  return { startFrame: 0, endFrame: frames, gainDb: 0, fadeInFrames: 0, fadeOutFrames: 0 }
}

export function checkedAudioEdit(value, frames) {
  if (!value || typeof value !== 'object' || Array.isArray(value) ||
      Object.keys(value).length !== editKeys.length || !editKeys.every(key => Object.hasOwn(value, key))) {
    invalid('Specify startFrame, endFrame, gainDb, fadeInFrames and fadeOutFrames')
  }
  const { startFrame, endFrame, gainDb, fadeInFrames, fadeOutFrames } = value
  if (![startFrame, endFrame, fadeInFrames, fadeOutFrames].every(Number.isSafeInteger) ||
      startFrame < 0 || endFrame > frames || startFrame >= endFrame) invalid('Choose a nonempty source frame range inside the WAV')
  if (!Number.isFinite(gainDb) || !Number.isFinite(10 ** (gainDb / 20))) invalid('Choose a finite gain in decibels')
  const length = endFrame - startFrame
  if (fadeInFrames < 0 || fadeOutFrames < 0 || fadeInFrames > length || fadeOutFrames > length) {
    invalid('Each fade must fit in the selected frame range')
  }
  return { startFrame, endFrame, gainDb, fadeInFrames, fadeOutFrames }
}

function fade(position, frames) {
  if (position >= frames) return 1
  return frames === 1 ? 0 : position / (frames - 1)
}

function chunk(name, data) {
  const header = Buffer.alloc(8)
  header.write(name)
  header.writeUInt32LE(data.length, 4)
  return [header, data, ...(data.length % 2 ? [Buffer.alloc(1)] : [])]
}

export async function renderStudioAudio(original, edit) {
  const source = await sourceFormat(original)
  const { startFrame, endFrame, gainDb, fadeInFrames, fadeOutFrames } = checkedAudioEdit(edit, source.frames)
  const { dataOffset, blockAlign, formatOffset, formatBytes } = source
  const samples = original.subarray(dataOffset + startFrame * blockAlign, dataOffset + endFrame * blockAlign)
  const frames = endFrame - startFrame
  let rendered = samples
  if (gainDb !== 0 || fadeInFrames !== 0 || fadeOutFrames !== 0) {
    rendered = Buffer.allocUnsafe(samples.length)
    const { width, read, write } = sampleCodec(source)
    const gain = 10 ** (gainDb / 20)
    for (let frame = 0; frame < frames; frame++) {
      const level = gain * fade(frame, fadeInFrames) * fade(frames - frame - 1, fadeOutFrames)
      const end = (frame + 1) * blockAlign
      for (let pos = frame * blockAlign; pos < end; pos += width) write(rendered, pos, read(samples, pos) * level)
    }
  }
  // Trim invalidates source cues/loops. Keep the format (including channel
  // mask) and issue the new sample count for non-PCM. Original export retains
  // every ancillary chunk byte-for-byte.
  const chunks = chunk('fmt ', original.subarray(formatOffset, formatOffset + formatBytes))
  if (source.encoding === 'float') {
    const fact = Buffer.alloc(4)
    fact.writeUInt32LE(frames)
    chunks.push(...chunk('fact', fact))
  }
  chunks.push(...chunk('data', rendered))
  const header = Buffer.from('RIFF\0\0\0\0WAVE', 'latin1')
  header.writeUInt32LE(4 + chunks.reduce((size, part) => size + part.length, 0), 4)
  return Buffer.concat([header, ...chunks])
}
