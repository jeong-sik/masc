/**
 * A browser recording, re-encoded as the WAV every STT endpoint kind reads.
 *
 * `MediaRecorder` records a compressed container the browser picks — WebM in
 * Chromium. whisper-cli, the STT kind that runs without a server, does not
 * read WebM, MP4 or Ogg Opus: the server refuses those before running it. WAV
 * is read by whisper-cli and by the HTTP kinds alike, so the recording is
 * decoded here and uploaded as 16 kHz mono 16-bit PCM, the format whisper.cpp
 * transcribes and the TUI records.
 */

/** The rate whisper.cpp transcribes at and the TUI records at. */
const TRANSCRIBE_SAMPLE_RATE = 16_000

const BITS_PER_SAMPLE = 16
const BYTES_PER_SAMPLE = BITS_PER_SAMPLE / 8
const WAV_HEADER_BYTES = 44
const RIFF_CHUNK_OVERHEAD_BYTES = 36
const FMT_CHUNK_BYTES = 16
const PCM_FORMAT = 1
const MONO = 1
const INT16_NEGATIVE_FULL_SCALE = 0x8000
const INT16_POSITIVE_FULL_SCALE = 0x7fff
// Default for MASC_MAX_BODY_BYTES in lib/http_server_eio.ml.
const DEFAULT_REQUEST_BODY_BYTES = 20 * 1024 * 1024
const MAX_RECORDING_SAMPLES = Math.floor((DEFAULT_REQUEST_BODY_BYTES - WAV_HEADER_BYTES) / BYTES_PER_SAMPLE)
export const MAX_RECORDING_MS = Math.floor(MAX_RECORDING_SAMPLES / TRANSCRIBE_SAMPLE_RATE) * 1000
export const LONG_RECORDING_MESSAGE = '녹음이 너무 깁니다. 짧게 나누어 녹음해 주세요.'

/** The average of every channel, frame by frame. One channel is returned as is. */
export function mixToMono(channels: readonly Float32Array[]): Float32Array {
  const [first, ...rest] = channels
  if (first === undefined) return new Float32Array(0)
  if (rest.length === 0) return first
  const frames = Math.min(first.length, ...rest.map((channel) => channel.length))
  const mixed = new Float32Array(frames)
  for (const channel of channels) {
    for (let frame = 0; frame < frames; frame++) {
      mixed[frame] = (mixed[frame] ?? 0) + (channel[frame] ?? 0) / channels.length
    }
  }
  return mixed
}

function writeAscii(view: DataView, offset: number, text: string): void {
  for (let index = 0; index < text.length; index++) {
    view.setUint8(offset + index, text.charCodeAt(index))
  }
}

/**
 * Mono samples in [-1, 1] as a 16-bit PCM WAV file. Samples outside the range
 * are clipped to full scale rather than wrapped.
 */
export function encodeWav16(samples: Float32Array, sampleRate: number): ArrayBuffer {
  const dataBytes = samples.length * BYTES_PER_SAMPLE
  const buffer = new ArrayBuffer(WAV_HEADER_BYTES + dataBytes)
  const view = new DataView(buffer)
  writeAscii(view, 0, 'RIFF')
  view.setUint32(4, RIFF_CHUNK_OVERHEAD_BYTES + dataBytes, true)
  writeAscii(view, 8, 'WAVE')
  writeAscii(view, 12, 'fmt ')
  view.setUint32(16, FMT_CHUNK_BYTES, true)
  view.setUint16(20, PCM_FORMAT, true)
  view.setUint16(22, MONO, true)
  view.setUint32(24, sampleRate, true)
  view.setUint32(28, sampleRate * MONO * BYTES_PER_SAMPLE, true)
  view.setUint16(32, MONO * BYTES_PER_SAMPLE, true)
  view.setUint16(34, BITS_PER_SAMPLE, true)
  writeAscii(view, 36, 'data')
  view.setUint32(40, dataBytes, true)
  samples.forEach((sample, index) => {
    const clipped = Math.max(-1, Math.min(1, sample))
    const scaled =
      clipped < 0 ? clipped * INT16_NEGATIVE_FULL_SCALE : clipped * INT16_POSITIVE_FULL_SCALE
    view.setInt16(WAV_HEADER_BYTES + index * BYTES_PER_SAMPLE, Math.round(scaled), true)
  })
  return buffer
}

/** A recording as a 16 kHz mono WAV blob. Rejects when the browser cannot decode it. */
export async function recordingToWav(recording: Blob): Promise<Blob> {
  // decodeAudioData resamples to the context rate. No rendering is needed.
  const context = new OfflineAudioContext(MONO, 1, TRANSCRIBE_SAMPLE_RATE)
  const decoded = await context.decodeAudioData(await recording.arrayBuffer())
  if (decoded.length > MAX_RECORDING_SAMPLES) throw new Error(LONG_RECORDING_MESSAGE)
  const channels = Array.from({ length: decoded.numberOfChannels }, (_, channel) =>
    decoded.getChannelData(channel),
  )
  return new Blob([encodeWav16(mixToMono(channels), decoded.sampleRate)], {
    type: 'audio/wav',
  })
}
