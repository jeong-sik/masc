import { applyPatches, loadCodec as loadMp3, type EncodedBytes, type EncoderSession, type Mp3RateControl } from '@cp949/wasm-media-encoders/mp3'
import { loadCodec as loadFlac } from '@cp949/wasm-media-encoders/flac'
import { loadCodec as loadVorbis } from '@cp949/wasm-media-encoders/vorbis'
import { CHANNELS, RATE, channelsOf, pcmOf, writeAiff } from './audio-pcm'

type Compressed =
  | { readonly kind: 'mp3'; readonly rateControl: Mp3RateControl }
  | { readonly kind: 'ogg'; readonly quality: number }
  | { readonly kind: 'flac'; readonly compression: number }

export type AudioTarget = Compressed | { readonly kind: 'aiff' }
export interface EncodeJob {
  readonly wave: Blob
  readonly format: AudioTarget
}
export type EncodeReply =
  | { readonly kind: 'progress'; readonly ratio: number }
  | { readonly kind: 'complete'; readonly blob: Blob }
  | { readonly kind: 'failed'; readonly message: string }

const common = { sampleRate: RATE, channels: CHANNELS, patchable: true } as const

// Each entry resolves its own bundled WebAssembly module. The worker only
// loads the selected codec, and the AIFF path needs no WebAssembly at all.
async function compressor(format: Compressed): Promise<EncoderSession> {
  switch (format.kind) {
    case 'flac': {
      if (!Number.isInteger(format.compression) || format.compression < 0 || format.compression > 8)
        throw new Error('FLAC 압축 수준은 0~8 중에서 고르세요.')
      const codec = await loadFlac()
      return codec.createSession({ ...common, bitDepth: 16, compressionLevel: format.compression })
    }
    case 'ogg': {
      if (!Number.isInteger(format.quality) || format.quality < -1 || format.quality > 10)
        throw new Error('Ogg Vorbis 음질은 −1~10 중에서 고르세요.')
      const codec = await loadVorbis()
      return codec.createSession({ ...common, vbrQuality: format.quality })
    }
    case 'mp3': {
      const control = format.rateControl
      if (!control || !(control.mode === 'cbr' && [96, 128, 160, 192, 224, 256, 320].includes(control.kbps)
        || control.mode === 'vbr' && Number.isInteger(control.quality) && control.quality >= 0 && control.quality <= 9))
        throw new Error('MP3 비트율과 음질을 확인하세요.')
      const codec = await loadMp3()
      return codec.createSession({ ...common, rateControl: control, outputSampleRate: RATE })
    }
    default:
      format satisfies never
      throw new Error('오디오 파일 형식을 확인하세요.')
  }
}

export async function encodeRenderedAudio({ wave, format }: EncodeJob, progress: (ratio: number) => void): Promise<Blob> {
  const pcm = await pcmOf(wave)
  if (format.kind === 'aiff') return writeAiff(pcm, progress)
  const encoder = await compressor(format)
  try {
    const chunks: EncodedBytes[] = []
    await pcm.blocks(block => {
      const bytes = encoder.encode(channelsOf(block))
      if (bytes.byteLength) chunks.push(bytes)
    }, progress)
    const { tail, patches } = encoder.finish()
    if (tail.byteLength) chunks.push(tail)
    if (!chunks.length) throw new Error('오디오 파일에 저장할 데이터가 없습니다.')
    // FLAC sample count and MP3 seek data are known only after the tail.
    applyPatches(chunks, patches)
    return new Blob(chunks, { type: encoder.mimeType })
  } finally { encoder.dispose() }
}
