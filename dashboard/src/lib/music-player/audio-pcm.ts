// Private interchange between the Studio renderer and its encoders.
// Only the fixed PCM header emitted here is accepted, not arbitrary WAV.
export const RATE = 44_100
export const CHANNELS = 2
export const FRAME_BYTES = CHANNELS * Int16Array.BYTES_PER_ELEMENT
export const HEADER_BYTES = 44
const BLOCK_BYTES = 16_384 * FRAME_BYTES
const AIFF_HEADER = 54
const UINT32_MAX = 0xffff_ffff

export function header(frames: number) {
  const bytes = new Uint8Array(HEADER_BYTES)
  const fields = new DataView(bytes.buffer)
  const text = new TextEncoder()
  bytes.set(text.encode('RIFF'))
  fields.setUint32(4, HEADER_BYTES - 8 + frames * FRAME_BYTES, true)
  bytes.set(text.encode('WAVEfmt '), 8)
  fields.setUint32(16, 16, true)
  fields.setUint16(20, 1, true) // linear PCM
  fields.setUint16(22, CHANNELS, true)
  fields.setUint32(24, RATE, true)
  fields.setUint32(28, RATE * FRAME_BYTES, true)
  fields.setUint16(32, FRAME_BYTES, true)
  fields.setUint16(34, 16, true)
  bytes.set(text.encode('data'), 36)
  fields.setUint32(40, frames * FRAME_BYTES, true)
  return bytes
}

export async function pcmOf(wave: Blob) {
  const bytes = wave.size - HEADER_BYTES
  if (wave.size > UINT32_MAX + 8 || bytes <= 0 || bytes % FRAME_BYTES !== 0)
    throw new Error('내보낸 WAV의 길이가 올바르지 않습니다.')
  const frames = bytes / FRAME_BYTES
  const actual = new Uint8Array(await wave.slice(0, HEADER_BYTES).arrayBuffer())
  if (!header(frames).every((value, index) => value === actual[index]))
    throw new Error('44.1 kHz 스테레오 WAV의 형식을 확인하세요.')
  async function blocks(accept: (block: DataView<ArrayBuffer>) => void, progress: (ratio: number) => void) {
    for (let start = HEADER_BYTES; start < wave.size; start += BLOCK_BYTES) {
      const end = Math.min(wave.size, start + BLOCK_BYTES)
      const data = await wave.slice(start, end).arrayBuffer()
      if (data.byteLength !== end - start) throw new Error('WAV 표본을 끝까지 읽지 못했습니다.')
      accept(new DataView(data))
      if (end < wave.size) progress((end - HEADER_BYTES) / bytes)
    }
  }
  return { bytes, frames, blocks }
}

// Signed 16-bit integer samples map exactly to [-1, 1) in Float32.
// Keep left and right apart until the compressor chooses its channel mode.
export function channelsOf(data: DataView) {
  const frames = data.byteLength / FRAME_BYTES
  const left = new Float32Array(frames)
  const right = new Float32Array(frames)
  const divisor = 2 ** 15
  for (let i = 0; i < frames; i++) {
    left[i] = data.getInt16(i * FRAME_BYTES, true) / divisor
    right[i] = data.getInt16(i * FRAME_BYTES + 2, true) / divisor
  }
  return [left, right]
}

export async function writeAiff(pcm: Awaited<ReturnType<typeof pcmOf>>, progress: (ratio: number) => void) {
  const formSize = pcm.bytes + AIFF_HEADER - 8
  if (formSize > UINT32_MAX) throw new Error('AIFF 파일이 너무 큽니다. 더 짧은 구간을 고르세요.')
  const start = new Uint8Array(AIFF_HEADER)
  const view = new DataView(start.buffer)
  const text = new TextEncoder()
  start.set(text.encode('FORM'))
  view.setUint32(4, formSize)
  start.set(text.encode('AIFFCOMM'), 8)
  view.setUint32(16, 18)
  view.setUint16(20, CHANNELS)
  view.setUint32(22, pcm.frames)
  view.setUint16(26, 16)
  // Extended 80-bit float. The 44,100 Hz integer has 16 significant bits.
  view.setUint16(28, 0x3fff + 15)
  view.setUint16(30, RATE)
  start.set(text.encode('SSND'), 38)
  view.setUint32(42, pcm.bytes + 8)
  // SSND offset and block alignment are both zero.
  const parts: BlobPart[] = [start]
  await pcm.blocks(block => {
    for (let i = 0; i < block.byteLength; i += 2) block.setInt16(i, block.getInt16(i, true))
    parts.push(new Blob([block.buffer]))
  }, progress)
  return new Blob(parts, { type: 'audio/aiff' })
}
