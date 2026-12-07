/**
 * Shared Web Audio peak waveform decoder & interactive seek bar for workspace
 * audio attachments and Markdown audio embeds (Chat, Wiki, Artifacts, Tool Inspector).
 *
 * Keeps `board-typed-media.ts` untouched (owned by `task-4163`).
 */

import { html } from '../../lib/html'
import type {
  RefObject,
  MouseEvent as ReactMouseEvent,
  KeyboardEvent as ReactKeyboardEvent,
} from 'react'

// Cap PCM decode memory by both compressed file size and decoded duration.
export const WAVEFORM_MAX_FILE_BYTES = 20 * 1024 * 1024
export const WAVEFORM_MAX_SECONDS = 15 * 60
export const WAVEFORM_BAR_COUNT = 72
const SEEK_KEYBOARD_STEP_SEC = 5
const MIN_BAR_HEIGHT_PCT = 8

/** Loudest absolute sample per bar, clamped to `[0, 1]`. NaN samples stay silent. */
export function computeWaveformPeaks(
  channels: readonly Float32Array[],
  barCount = WAVEFORM_BAR_COUNT,
): readonly number[] {
  const count = Math.max(1, Math.trunc(barCount))
  const peaks = new Array<number>(count).fill(0)
  for (const data of channels) {
    if (data.length === 0) continue
    const step = data.length / count
    for (let bar = 0; bar < count; bar += 1) {
      const start = Math.floor(bar * step)
      const end = Math.min(data.length, Math.max(start + 1, Math.floor((bar + 1) * step)))
      let peak = 0
      for (let i = start; i < end; i += 1) {
        const sample = Math.abs(data[i] ?? 0)
        if (sample > peak) peak = sample
      }
      if (peak > (peaks[bar] ?? 0)) peaks[bar] = peak
    }
  }
  return peaks.map((peak) =>
    !Number.isFinite(peak)
      ? (peak > 0 ? 1 : 0)
      : Math.min(1, Math.max(0, peak)),
  )
}

type OfflineAudioCtor = new (
  numberOfChannels: number,
  length: number,
  sampleRate: number,
) => OfflineAudioContext

function resolveOfflineAudioContextCtor(): OfflineAudioCtor | null {
  if (typeof window === 'undefined') return null
  const w = window as unknown as {
    OfflineAudioContext?: OfflineAudioCtor
    webkitOfflineAudioContext?: OfflineAudioCtor
  }
  return w.OfflineAudioContext ?? w.webkitOfflineAudioContext ?? null
}

/**
 * Decodes PCM peaks using a throwaway `OfflineAudioContext` (needs no user
 * gesture). Never rejects: returns `null` when unsupported, too long, or unreadable.
 */
export async function decodeAudioWaveformPeaks(
  buffer: ArrayBuffer,
  barCount = WAVEFORM_BAR_COUNT,
): Promise<readonly number[] | null> {
  if (buffer.byteLength === 0 || buffer.byteLength > WAVEFORM_MAX_FILE_BYTES) {
    return null
  }
  const Ctor = resolveOfflineAudioContextCtor()
  if (!Ctor) return null
  try {
    const context = new Ctor(1, 1, 44100)
    const audio = await context.decodeAudioData(buffer)
    if (!(audio.duration > 0) || !(audio.duration <= WAVEFORM_MAX_SECONDS)) {
      return null
    }
    const channels: Float32Array[] = []
    for (let ch = 0; ch < audio.numberOfChannels; ch += 1) {
      channels.push(audio.getChannelData(ch))
    }
    return computeWaveformPeaks(channels, barCount)
  } catch {
    return null
  }
}

export function formatAudioTime(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds < 0) return '0:00'
  const minutes = Math.floor(seconds / 60)
  const rest = Math.floor(seconds % 60)
  return `${minutes}:${String(rest).padStart(2, '0')}`
}

export interface AudioWaveformProps {
  readonly audioRef: RefObject<HTMLAudioElement>
  readonly peaks: readonly number[]
  readonly currentTime: number
  readonly duration: number
  readonly testId?: string
}

export function AudioWaveform({
  audioRef,
  peaks,
  currentTime,
  duration,
  testId = 'attachment-audio-waveform',
}: AudioWaveformProps) {
  if (peaks.length === 0) return null
  const safeDuration = Number.isFinite(duration) && duration > 0 ? duration : 0
  const safeCurrent = Number.isFinite(currentTime) && currentTime > 0 ? Math.min(currentTime, safeDuration || currentTime) : 0
  const seekable = safeDuration > 0
  const progress = seekable ? safeCurrent / safeDuration : 0

  const seekToRatio = (ratio: number) => {
    const audio = audioRef.current
    if (!audio || !Number.isFinite(ratio) || !seekable) return
    audio.currentTime = Math.min(1, Math.max(0, ratio)) * safeDuration
  }

  const onClick = (event: ReactMouseEvent) => {
    const rect = (event.currentTarget as HTMLElement).getBoundingClientRect()
    seekToRatio(rect.width > 0 ? (event.clientX - rect.left) / rect.width : Number.NaN)
  }

  const onKeyDown = (event: ReactKeyboardEvent) => {
    const audio = audioRef.current
    if (!audio || !seekable) return
    const jump = event.key === 'Home' ? 0 : event.key === 'End' ? safeDuration : null
    const delta = event.key === 'ArrowLeft'
      ? -SEEK_KEYBOARD_STEP_SEC
      : event.key === 'ArrowRight'
        ? SEEK_KEYBOARD_STEP_SEC
        : null
    if (jump === null && delta === null) return
    event.preventDefault()
    const current = Number.isFinite(audio.currentTime) ? audio.currentTime : 0
    const target = jump !== null ? jump : current + (delta ?? 0)
    audio.currentTime = Math.min(safeDuration, Math.max(0, target))
  }

  return html`
    <div className="att-wave-wrap">
      <div
        className=${seekable ? 'att-wave' : 'att-wave is-inert'}
        role=${seekable ? 'slider' : 'img'}
        tabIndex=${seekable ? 0 : undefined}
        aria-label=${seekable ? '재생 파형' : '재생 파형 (길이를 알 수 없어 파형으로 이동할 수 없음)'}
        aria-valuemin=${seekable ? 0 : undefined}
        aria-valuemax=${seekable ? safeDuration : undefined}
        aria-valuenow=${seekable ? safeCurrent : undefined}
        aria-valuetext=${seekable ? `${formatAudioTime(safeCurrent)} / ${formatAudioTime(safeDuration)}` : undefined}
        data-testid=${testId}
        onClick=${seekable ? onClick : undefined}
        onKeyDown=${seekable ? onKeyDown : undefined}
      >
        ${peaks.map((peak, index) => html`<span
          key=${index}
          className=${(index + 0.5) / peaks.length <= progress ? 'att-wave-bar is-played' : 'att-wave-bar'}
          style=${{ height: `${Math.max(MIN_BAR_HEIGHT_PCT, Math.round(peak * 100))}%` }}
        />`)}
      </div>
      ${seekable && html`
        <div className="att-wave-time mono" data-testid=${`${testId}-time`}>
          ${formatAudioTime(safeCurrent)} / ${formatAudioTime(safeDuration)}
        </div>
      `}
    </div>
  `
}
