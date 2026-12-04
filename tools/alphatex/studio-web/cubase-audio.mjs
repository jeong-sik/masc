// Waveforms for the audio events of a Cubase project, read from the files the
// user picks on their own machine. Nothing is uploaded. A file is read in
// slices, so a long recording never sits in memory whole; what remains is the
// lowest and highest sample of every block of frames.

export class AudioFileError extends Error {}
const refuse = message => { throw new AudioFileError(message) }

// Frames per peak at the finest level. Each coarser level joins four blocks.
export const blockFrames = 128
const levelFactor = 4
const sliceBytes = 4 << 20

// Every header read checks that the file holds the bytes it asks for.
async function bytesAt(file, start, length) {
  const view = new DataView(await file.slice(start, start + length).arrayBuffer())
  if (view.byteLength < length) refuse('Audio file ended early')
  return view
}
const fourcc = (view, at) => String.fromCharCode(view.getUint8(at), view.getUint8(at + 1), view.getUint8(at + 2), view.getUint8(at + 3))

// An 80-bit IEEE extended float, as AIFF stores its sample rate.
function extended(view, at) {
  const exponent = view.getUint16(at) & 0x7fff
  const mantissa = Number(view.getBigUint64(at + 2))
  return exponent === 0 && mantissa === 0 ? 0 : mantissa * 2 ** (exponent - 16383 - 63)
}

const sampleFormats = new Set(['int8u', 'int8', 'int16', 'int24', 'int32', 'float32', 'float64'])

function format(encoding, { channels, rate, bits, littleEndian, dataStart, dataBytes }) {
  const kind = encoding === 'float' ? 'float' + bits : encoding === 'uint' ? 'int' + bits + 'u' : 'int' + bits
  if (!sampleFormats.has(kind)) refuse('Unsupported sample format ' + encoding + ' ' + bits)
  if (!(channels >= 1) || !(rate > 0) || !Number.isFinite(rate) || !(dataBytes >= 0)) refuse('Invalid audio format')
  const frameBytes = channels * bits / 8
  return { kind, channels, rate, bits, littleEndian, frameBytes, dataStart, frames: Math.floor(dataBytes / frameBytes) }
}

// WAV, RF64 and BW64: little-endian chunks after a 12-byte header. RF64 keeps
// sizes over 4 GiB in its ds64 chunk and writes 0xffffffff in their place.
async function waveFormat(file) {
  let pos = 12, fmt = null, large = null
  while (pos + 8 <= file.size) {
    const head = await bytesAt(file, pos, 8)
    const id = fourcc(head, 0)
    let size = head.getUint32(4, true)
    if (id === 'ds64') {
      if (size < 24) refuse('Short RF64 size chunk')
      const ds = await bytesAt(file, pos + 8, 24)
      large = Number(ds.getBigUint64(8, true))
    } else if (id === 'fmt ') {
      if (size < 16) refuse('Short WAV format chunk')
      const f = await bytesAt(file, pos + 8, Math.min(size, 40))
      let tag = f.getUint16(0, true)
      // WAVE_FORMAT_EXTENSIBLE names the real format in its sub-format GUID.
      if (tag === 0xfffe && size >= 26) tag = f.getUint16(24, true)
      fmt = { tag, channels: f.getUint16(2, true), rate: f.getUint32(4, true), bits: f.getUint16(14, true) }
    } else if (id === 'data') {
      if (!fmt) refuse('WAV data before its format')
      if (size === 0xffffffff && large !== null) size = large
      const dataBytes = Math.min(size, file.size - pos - 8)
      // Eight-bit WAV samples are unsigned; wider ones are signed.
      const encoding = fmt.tag === 1 ? (fmt.bits === 8 ? 'uint' : 'int') : fmt.tag === 3 ? 'float' : refuse('Compressed WAV is not supported')
      return format(encoding, { ...fmt, littleEndian: true, dataStart: pos + 8, dataBytes })
    }
    pos += 8 + size + (size & 1)
  }
  refuse('WAV without data')
}

// AIFF and AIFC: big-endian chunks. AIFC names its encoding; 'sowt' is
// little-endian integer PCM.
async function aiffFormat(file, compressed) {
  let pos = 12, comm = null
  while (pos + 8 <= file.size) {
    const head = await bytesAt(file, pos, 8)
    const id = fourcc(head, 0), size = head.getUint32(4)
    if (id === 'COMM') {
      if (size < 18) refuse('Short AIFF format chunk')
      const c = await bytesAt(file, pos + 8, Math.min(size, 22))
      const code = compressed && size >= 22 ? fourcc(c, 18) : 'NONE'
      const encoding = { NONE: ['int', false], twos: ['int', false], sowt: ['int', true], fl32: ['float', false], FL32: ['float', false], fl64: ['float', false], FL64: ['float', false] }[code]
      if (!encoding) refuse('Compressed AIFF is not supported')
      comm = { channels: c.getInt16(0), bits: c.getInt16(6), rate: extended(c, 8), encoding }
    } else if (id === 'SSND') {
      if (!comm) refuse('AIFF sound before its format')
      const offset = (await bytesAt(file, pos + 8, 4)).getUint32(0)
      const dataStart = pos + 16 + offset
      const [encoding, littleEndian] = comm.encoding
      return format(encoding, { ...comm, littleEndian, dataStart, dataBytes: Math.min(size - 8 - offset, file.size - dataStart) })
    }
    pos += 8 + size + (size & 1)
  }
  refuse('AIFF without sound')
}

export async function audioFormat(file) {
  if (file.size < 12) refuse('Not an audio file')
  const view = await bytesAt(file, 0, 12)
  const riff = fourcc(view, 0), form = fourcc(view, 8)
  if (['RIFF', 'RF64', 'BW64'].includes(riff) && form === 'WAVE') return waveFormat(file)
  if (riff === 'FORM' && (form === 'AIFF' || form === 'AIFC')) return aiffFormat(file, form === 'AIFC')
  refuse('Not a WAV or AIFF file')
}

// Reads every sample once and keeps, for each block, its lowest and highest
// value across channels on a -1..1 scale. Coarser levels join four blocks
// each, so a zoomed-out view reads a few values per pixel.
export async function filePeaks(file, { signal } = {}) {
  const f = await audioFormat(file)
  const blocks = Math.ceil(f.frames / blockFrames)
  const min = new Float32Array(blocks).fill(Infinity), max = new Float32Array(blocks).fill(-Infinity)
  // Whole blocks per slice, so a block never spans two slices.
  const framesPerSlice = Math.max(1, Math.floor(sliceBytes / f.frameBytes / blockFrames)) * blockFrames
  for (let frame = 0; frame < f.frames; frame += framesPerSlice) {
    signal?.throwIfAborted()
    const count = Math.min(framesPerSlice, f.frames - frame), bytes = count * f.frameBytes
    const buffer = await file.slice(f.dataStart + frame * f.frameBytes, f.dataStart + frame * f.frameBytes + bytes).arrayBuffer()
    if (buffer.byteLength < bytes) refuse('Audio file ended early')
    const samples = decode(f, buffer), width = blockFrames * f.channels
    for (let start = 0, block = frame / blockFrames; start < samples.length; start += width, block++) {
      let low = Infinity, high = -Infinity
      for (let i = start, end = Math.min(samples.length, start + width); i < end; i++) {
        const v = samples[i]
        if (v < low) low = v
        if (v > high) high = v
      }
      min[block] = low
      max[block] = high
    }
  }
  const levels = [{ frames: blockFrames, min, max }]
  while (levels.at(-1).min.length > 1) {
    const below = levels.at(-1), size = Math.ceil(below.min.length / levelFactor)
    const lo = new Float32Array(size), hi = new Float32Array(size)
    for (let i = 0; i < size; i++) {
      let low = Infinity, high = -Infinity
      for (let j = i * levelFactor; j < Math.min(below.min.length, (i + 1) * levelFactor); j++) {
        if (below.min[j] < low) low = below.min[j]
        if (below.max[j] > high) high = below.max[j]
      }
      lo[i] = low
      hi[i] = high
    }
    levels.push({ frames: below.frames * levelFactor, min: lo, max: hi })
  }
  return { rate: f.rate, frames: f.frames, channels: f.channels, levels }
}

const hostIsLittleEndian = new Uint8Array(new Uint16Array([1]).buffer)[0] === 1

// Interleaved samples of one slice on a -1..1 scale. Typed arrays read the
// common little-endian formats directly; other formats go through DataView.
function decode({ kind, littleEndian }, buffer) {
  const native = littleEndian === hostIsLittleEndian
  if (kind === 'float32' && native) return new Float32Array(buffer)
  if (kind === 'int16' && native) {
    const raw = new Int16Array(buffer), out = new Float32Array(raw.length)
    for (let i = 0; i < raw.length; i++) out[i] = raw[i] / 32768
    return out
  }
  if (kind === 'int24') {
    const raw = new Uint8Array(buffer), out = new Float32Array(raw.length / 3)
    const [lo, hi] = littleEndian ? [0, 2] : [2, 0]
    for (let i = 0, j = 0; i < out.length; i++, j += 3) {
      out[i] = ((raw[j + lo] | raw[j + 1] << 8 | raw[j + hi] << 16) << 8 >> 8) / 8388608
    }
    return out
  }
  const view = new DataView(buffer), size = Number(kind.match(/\d+/)[0]) / 8, out = new Float32Array(buffer.byteLength / size)
  const read = sampleReader(kind, littleEndian)
  for (let i = 0; i < out.length; i++) out[i] = read(view, i * size)
  return out
}

function sampleReader(kind, le) {
  switch (kind) {
    case 'int8u': return (v, at) => (v.getUint8(at) - 128) / 128
    case 'int8': return (v, at) => v.getInt8(at) / 128
    case 'int16': return (v, at) => v.getInt16(at, le) / 32768
    case 'int32': return (v, at) => v.getInt32(at, le) / 2147483648
    case 'float32': return (v, at) => v.getFloat32(at, le)
    case 'float64': return (v, at) => v.getFloat64(at, le)
  }
}

// The lowest and highest sample between two frames, from the coarsest level
// that still gives a few blocks for the span. Returns null outside the file.
export function peakBetween(peaks, from, to) {
  if (to <= 0 || from >= peaks.frames || !(to > from)) return null
  from = Math.max(0, from)
  to = Math.min(peaks.frames, to)
  let level = peaks.levels[0]
  for (const next of peaks.levels) if ((to - from) / next.frames >= 2) level = next
  let low = Infinity, high = -Infinity
  for (let i = Math.floor(from / level.frames); i < Math.ceil(to / level.frames); i++) {
    if (level.min[i] < low) low = level.min[i]
    if (level.max[i] > high) high = level.max[i]
  }
  return low <= high ? { low, high } : null
}

// Finds a clip's file among the files the user picked. The name must match;
// among files of that name the one whose folders end like the folder Cubase
// stored wins. Two equally good matches are not guessed between. Names are
// compared in one Unicode form, as macOS may hand back Hangul decomposed.
const same = text => text.normalize('NFC')
export function matchClipFile(clip, files) {
  const named = files.filter(f => same(f.name) === same(clip.file))
  if (named.length <= 1) return named[0] ?? null
  const stored = same(clip.folder).split(/[/\\]/).filter(Boolean).reverse()
  const score = f => {
    const folders = same(f.webkitRelativePath || f.name).split('/').slice(0, -1).reverse()
    let n = 0
    while (n < folders.length && n < stored.length && folders[n] === stored[n]) n++
    return n
  }
  const scored = named.map(f => ({ f, n: score(f) })).sort((a, b) => b.n - a.n)
  return scored[0].n > scored[1].n ? scored[0].f : null
}
