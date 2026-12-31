/**
 * Reusable rich media attachment & embed cards shared across `<AttachmentGallery>`,
 * Markdown inline embeds (`markdown-embed-runtime.ts`), Chat, Board, Wiki, and
 * Published Artifacts.
 *
 * - `<AudioAttachmentCard>`: session playback + Web Audio `<AudioWaveform>`
 *   peak scrubber (with abort, size, and duration guards), duration readout,
 *   Download, Copy ID, and retry.
 * - `<VideoAttachmentCard>`: authenticated `<video controls playsInline>` with
 *   best-effort `?max_px=640&format=png` poster, duration + natural dims,
 *   playback rate toggle (`1x | 1.25x | 1.5x | 2x`), unified `<MediaLightbox>`,
 *   Download, Copy ID, and retry.
 * - `<MidiAttachmentCard>`: authenticated fetch -> `<MidiScorePlayer>` (Web Audio
 *   + lazy `sonivox.sf2` + optional inline notation), never `<audio controls>`.
 * - `<DocumentAttachmentCard>`: closed MIME -> badge dispatch ready for
 *   9-format Office/HWP/PDF previews (`docs-office` optional `renderPreview` hook).
 * - `<YoutubeEmbedCard>`: click-to-play card with ZERO third-party network
 *   requests before user click; activates sandboxed `youtube-nocookie.com` iframe.
 */

import { h, html } from '../../lib/html'
import {
  Suspense,
  type ReactNode,
  type RefObject,
  useCallback,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import {
  downloadAttachment,
  fetchAttachmentBlob,
  fetchAttachmentPlayback,
  type AttachmentRef,
} from '../../api/attachments'
import { MusicOpenButton } from '../common/music-open'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { CodeLoadError, createPreloadableLazy } from '../../lib/lazy-component'
import { formatPlaybackTime } from '../common/attachment-playback-timing'
import { ErrorBoundary } from '../common/error-boundary'
import { useCopyFeedback } from '../common/use-copy-feedback'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { previewTrigger } from '../primitives/chat-preview-modal'
import { usePinVirtualRow } from '../primitives/virtual-row-pin'
import { MediaLightbox } from '../common/media-lightbox'
import { useWorkspacePlayback } from '../common/use-workspace-playback'
import { isWorkspaceAttachmentPath } from '../../lib/keeper-media'
import {
  AudioWaveform,
  WAVEFORM_MAX_FILE_BYTES,
  decodeAudioWaveformPeaks,
} from './audio-waveform'
import { DocumentAttachmentCopyButtons, documentAttachmentMeta } from './document-attachment-controls'
import {
  audioFormatBadge,
  fileExtensionOf,
  formatAttachmentBytes,
  formatAttachmentOrigin,
  normalizeAttachmentMimeType,
  videoFormatBadge,
} from './validation'

const VIDEO_PLAYBACK_RATES = [1, 1.25, 1.5, 2] as const
const YOUTUBE_SANDBOX = 'allow-scripts allow-same-origin allow-presentation'
const YOUTUBE_ALLOW = 'autoplay; encrypted-media; picture-in-picture; fullscreen'

export function useInViewOnce<T extends HTMLElement>(rootMargin = '200px'): [RefObject<T | null>, boolean] {
  const ref = useRef<T>(null)
  const [inView, setInView] = useState(() => typeof IntersectionObserver === 'undefined')

  useEffect(() => {
    const el = ref.current
    if (!el || inView) return undefined
    if (typeof IntersectionObserver === 'undefined') {
      setInView(true)
      return undefined
    }
    const observer = new IntersectionObserver(
      ([entry]) => {
        if (entry?.isIntersecting) setInView(true)
      },
      { rootMargin },
    )
    observer.observe(el)
    return () => observer.disconnect()
  }, [inView, rootMargin])

  return [ref, inView]
}

function revokeUrlSafe(url: string | null): void {
  if (!url || !url.startsWith('blob:')) return
  try {
    URL.revokeObjectURL(url)
  } catch {
    // Ignore revoke errors on already-released object URLs.
  }
}

const DOCUMENT_BADGE_BY_MIME: Readonly<Record<string, string>> = {
  'application/pdf': 'PDF',
  'application/msword': 'DOC',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document': 'DOCX',
  'application/vnd.ms-excel': 'XLS',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': 'XLSX',
  'application/vnd.ms-powerpoint': 'PPT',
  'application/vnd.openxmlformats-officedocument.presentationml.presentation': 'PPTX',
  'application/x-hwp': 'HWP',
  'application/haansofthwp': 'HWP',
  'application/vnd.hancom.hwp': 'HWP',
  'application/hwpx': 'HWPX',
  'application/vnd.hancom.hwpx': 'HWPX',
  'text/plain': 'TXT',
  'text/markdown': 'MD',
  'text/csv': 'CSV',
  'application/json': 'JSON',
}

const DOCUMENT_BADGE_BY_EXT: Readonly<Record<string, string>> = {
  '.pdf': 'PDF',
  '.doc': 'DOC',
  '.docx': 'DOCX',
  '.xls': 'XLS',
  '.xlsx': 'XLSX',
  '.ppt': 'PPT',
  '.pptx': 'PPTX',
  '.hwp': 'HWP',
  '.hwpx': 'HWPX',
  '.txt': 'TXT',
  '.md': 'MD',
  '.csv': 'CSV',
  '.json': 'JSON',
}

export function documentFormatBadge(mimeType: string, filename?: string | null): string {
  const normalized = normalizeAttachmentMimeType(mimeType)
  const fromMime = DOCUMENT_BADGE_BY_MIME[normalized]
  if (fromMime) return fromMime
  if (filename) {
    const fromExt = DOCUMENT_BADGE_BY_EXT[fileExtensionOf(filename)]
    if (fromExt) return fromExt
  }
  return 'DOC'
}

export interface MidiAttachmentCardProps {
  readonly attachment: AttachmentRef
  readonly workspaceEpoch?: number
}

export function MidiAttachmentCard({
  attachment,
  workspaceEpoch = currentSessionEpoch(),
}: MidiAttachmentCardProps) {
  const epoch = sessionEpoch.value
  const currentWorkspace = workspaceEpoch === epoch
  const [hostRef, inView] = useInViewOnce<HTMLDivElement>()
  const [loaded, setLoaded] = useState<{ data: Uint8Array; url: string; epoch: number } | null>(null)
  const bytes = loaded?.url === attachment.url && loaded.epoch === epoch ? loaded.data : null
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [downloading, setDownloading] = useState(false)
  const { feedback: copyFeedback, copy: triggerCopy } = useCopyFeedback<'id'>()
  const copiedKey = copyFeedback?.ok ? copyFeedback.key : null
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    if (!currentWorkspace || !inView) return
    const ctrl = new AbortController()
    setLoading(true)
    setError(null)
    void fetchAttachmentBlob(attachment.url, { signal: ctrl.signal })
      .then(async (res) => {
        if (ctrl.signal.aborted) return
        if (!res.ok) {
          setError(res.error.message)
          return
        }
        const buf = await res.value.blob.arrayBuffer()
        if (ctrl.signal.aborted) return
        setLoaded({ data: new Uint8Array(buf), url: attachment.url, epoch })
      })
      .catch((err) => {
        if (ctrl.signal.aborted) return
        setError(err instanceof Error ? err.message : 'MIDI 데이터를 불러오지 못했습니다.')
      })
      .finally(() => {
        if (!ctrl.signal.aborted) setLoading(false)
      })
    return () => ctrl.abort()
  }, [attachment.url, currentWorkspace, inView, attempt, epoch])

  if (!currentWorkspace) return null

  const origin = formatAttachmentOrigin(attachment.origin)
  const meta = [attachment.mime_type, formatAttachmentBytes(attachment.bytes), origin].filter(Boolean).join(' · ')
  const title = attachment.filename || attachment.caption || attachment.attachment_id

  return html`
    <div
      ref=${hostRef}
      className="att-card att-audio-card att-midi-card"
      data-testid="attachment-midi-card"
      data-attachment-id=${attachment.attachment_id}
    >
      <div className="att-card-head">
        <span className="att-audio-badge">MIDI</span>
        <div className="att-card-info">
          <div className="att-card-title" title=${title}>${title}</div>
          <div className="att-card-meta mono">${meta}</div>
        </div>
        <div className="att-card-actions">
          ${bytes && html`<${MusicOpenButton} name=${title} bytes=${() => bytes} epoch=${epoch} fallbackExtension=".mid" />`}
          ${error && html`
            <button type="button" className="btn-ghost btn-compact" onClick=${() => setAttempt((n) => n + 1)}>
              다시 불러오기
            </button>
          `}
          <button
            type="button"
            className="btn-ghost btn-compact"
            disabled=${downloading}
            onClick=${async () => {
              setDownloading(true)
              setError(null)
              try {
                const res = await downloadAttachment(attachment)
                if (!res.ok) setError(res.error.message)
              } finally {
                setDownloading(false)
              }
            }}
          >
            ${downloading ? '다운로드 중…' : '다운로드'}
          </button>
          <button
            type="button"
            className="btn-ghost btn-compact"
            onClick=${() => void triggerCopy('id', attachment.attachment_id)}
          >
            ${copiedKey === 'id' ? 'ID 복사됨' : 'ID 복사'}
          </button>
        </div>
      </div>
      ${error && html`<div className="ap-error" role="alert">${error}</div>`}
      ${loading && !bytes && html`<div className="rich-code-loading">MIDI 불러오는 중…</div>`}
      ${bytes && html`
        <${ErrorBoundary}
          label="MIDI 플레이어"
          severity="recoverable"
          resetKey=${attachment.attachment_id}
          fallback=${(loadErr: Error, reset: () => void) => html`
            <div className="ap-error" role="alert" data-testid="midi-player-load-error">
              <span>${loadErr instanceof CodeLoadError ? 'MIDI 플레이어를 불러오지 못했습니다.' : loadErr.message}</span>
              <button type="button" className="btn-ghost btn-compact" onClick=${reset}>다시 시도</button>
            </div>
          `}
        >
          <${Suspense} fallback=${html`<div className="rich-code-loading" role="status">MIDI 플레이어를 불러오는 중…</div>`}>
            <${lazyMidiScorePlayer.Component} bytes=${bytes} title=${title} />
          <//>
        <//>
      `}
    </div>
  `
}

const lazyMidiScorePlayer = createPreloadableLazy(
  async () => (await import('../common/alphatab-score')).MidiScorePlayer,
)

interface PlaybackCardProps {
  readonly attachment: AttachmentRef
  readonly workspaceEpoch?: number
}

type PlaybackSource = { readonly attachment: AttachmentRef; readonly epoch: number }

// A URL can stay the same across logins. Give the player, poster, open
// lightbox and waveform one lifetime, including outside AttachmentGallery.
function playbackCard({ attachment, workspaceEpoch }: PlaybackCardProps, player: (props: PlaybackSource) => ReactNode) {
  const epoch = sessionEpoch.value
  if (workspaceEpoch !== undefined && workspaceEpoch !== epoch) return null
  return h(player, { key: JSON.stringify([epoch, attachment.url]), attachment, epoch })
}

// Own the object URL from creation, even if unmounted before React
// commits the state update. State updaters must have no side effects.
function usePlaybackUrl() {
  const active = useRef<string | null>(null)
  const [url, setUrl] = useState<string | null>(null)
  const replace = useCallback((source: Blob | string | null) => {
    const next = typeof source === 'string' ? source : source && URL.createObjectURL(source)
    revokeUrlSafe(active.current)
    active.current = next
    setUrl(next)
  }, [])
  useEffect(() => () => {
    revokeUrlSafe(active.current)
    active.current = null
  }, [])
  return [url, replace] as const
}

// Saving the file says nothing about the browser's ability to keep playing
// it. A successful download must not remove the player's retry action.
function usePlaybackDownload({ attachment, epoch }: PlaybackSource) {
  const [downloading, setDownloading] = useState(false)
  const [downloadError, setDownloadError] = useState<string | null>(null)
  const handleDownload = useCallback(async () => {
    if (downloading || !isEpochCurrent(epoch)) return
    setDownloading(true)
    setDownloadError(null)
    try {
      const res = await downloadAttachment(attachment)
      if (isEpochCurrent(epoch) && !res.ok) setDownloadError(res.error.message)
    } finally {
      setDownloading(false)
    }
  }, [attachment, downloading, epoch])
  return { downloading, downloadError, handleDownload }
}

export type AudioAttachmentCardProps = PlaybackCardProps

export function AudioAttachmentCard(props: AudioAttachmentCardProps) {
  return playbackCard(props, AudioPlayer)
}

type Waveform =
  | { readonly kind: 'available' | 'unavailable' }
  | { readonly kind: 'loading'; readonly source: Blob | string }
  | { readonly kind: 'ready'; readonly peaks: readonly number[] }

async function waveformPeaks(source: Blob | string, signal: AbortSignal) {
  const read = typeof source === 'string' ? await fetchAttachmentBlob(source, { signal }) : null
  const blob = typeof source === 'string' ? (read?.ok ? read.value.blob : null) : source
  if (signal.aborted || !blob || !blob.size || blob.size > WAVEFORM_MAX_FILE_BYTES) return null
  const buffer = await blob.arrayBuffer()
  return signal.aborted ? null : decodeAudioWaveformPeaks(buffer)
}

function AudioPlayer({ attachment, epoch }: PlaybackSource) {
  const [hostRef, inView] = useInViewOnce<HTMLDivElement>()
  const [srcUrl, setAudio] = usePlaybackUrl()
  const audioRef = useWorkspacePlayback<HTMLAudioElement>(srcUrl, epoch)
  const [waveform, setWaveform] = useState<Waveform | null>(null)
  const [currentTime, setCurrentTime] = useState(0)
  const [durationSec, setDurationSec] = useState<number | null>(null)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const { downloading, downloadError, handleDownload } = usePlaybackDownload({ attachment, epoch })
  const { feedback: copyFeedback, copy: triggerCopy } = useCopyFeedback<'id'>()
  const copiedKey = copyFeedback?.ok ? copyFeedback.key : null
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    if (!isEpochCurrent(epoch) || !inView) return
    const ctrl = new AbortController()
    setLoading(true)
    setError(null)
    setWaveform(null)
    setCurrentTime(0)
    setDurationSec(null)

    void fetchAttachmentPlayback(attachment.url, 'audio', { signal: ctrl.signal })
      .then((res) => {
        if (ctrl.signal.aborted || !isEpochCurrent(epoch)) return
        if (!res.ok) {
          setError(res.error.message)
          return
        }
        if ('playbackUrl' in res.value) {
          setAudio(res.value.playbackUrl)
          // Decoding a waveform needs the whole file. Keep that separate
          // from starting or seeking a range-backed player.
          if (res.value.totalBytes <= WAVEFORM_MAX_FILE_BYTES) setWaveform({ kind: 'available' })
        } else {
          const { blob } = res.value
          setAudio(blob)
          if (blob.size <= WAVEFORM_MAX_FILE_BYTES) setWaveform({ kind: 'loading', source: blob })
        }
      })
      .catch((err) => {
        if (ctrl.signal.aborted) return
        setError(err instanceof Error ? err.message : '오디오를 불러오지 못했습니다.')
      })
      .finally(() => {
        if (!ctrl.signal.aborted) setLoading(false)
      })
    return () => ctrl.abort()
  }, [attachment.url, epoch, inView, attempt, setAudio])

  useEffect(() => {
    if (waveform?.kind !== 'loading' || !isEpochCurrent(epoch)) return
    const ctrl = new AbortController()
    void waveformPeaks(waveform.source, ctrl.signal).catch(() => null).then(peaks => {
      if (ctrl.signal.aborted || !isEpochCurrent(epoch)) return
      if (peaks) setWaveform({ kind: 'ready', peaks })
      else setWaveform(typeof waveform.source === 'string' ? { kind: 'unavailable' } : null)
    })
    return () => ctrl.abort()
  }, [waveform, epoch])

  const badge = audioFormatBadge(attachment.mime_type, attachment.filename)
  const origin = formatAttachmentOrigin(attachment.origin)
  const durStr = durationSec !== null ? formatPlaybackTime(Math.round(durationSec * 1000)) : null
  const meta = [attachment.mime_type, durStr, formatAttachmentBytes(attachment.bytes), origin].filter(Boolean).join(' · ')
  const title = attachment.filename || attachment.caption || attachment.attachment_id

  const syncAudioTiming = (el: HTMLAudioElement) => {
    if (Number.isFinite(el.currentTime) && el.currentTime >= 0) {
      setCurrentTime(el.currentTime)
    }
    if (Number.isFinite(el.duration) && el.duration > 0) {
      setDurationSec(el.duration)
    }
  }

  return html`
    <div
      ref=${hostRef}
      className="att-card att-audio-card"
      data-testid="attachment-audio-card"
      data-attachment-id=${attachment.attachment_id}
    >
      <div className="att-card-head">
        <span className="att-audio-badge">${badge}</span>
        <div className="att-card-info">
          <div className="att-card-title" title=${title}>${title}</div>
          <div className="att-card-meta mono">${meta}</div>
        </div>
        <div className="att-card-actions">
          ${!srcUrl && error && html`
            <button type="button" className="btn-ghost btn-compact" disabled=${loading} onClick=${() => setAttempt((n) => n + 1)}>
              다시 불러오기
            </button>
          `}
          <button
            type="button"
            className="btn-ghost btn-compact"
            disabled=${downloading}
            onClick=${() => void handleDownload()}
          >
            ${downloading ? '다운로드 중…' : '다운로드'}
          </button>
          <button
            type="button"
            className="btn-ghost btn-compact"
            onClick=${() => void triggerCopy('id', attachment.attachment_id)}
          >
            ${copiedKey === 'id' ? 'ID 복사됨' : 'ID 복사'}
          </button>
        </div>
      </div>
      ${error && html`<div className="ap-error" role="alert">${error}</div>`}
      ${downloadError && html`<div className="ap-error" role="alert">${downloadError}</div>`}
      ${loading && !srcUrl && html`<div className="rich-code-loading">오디오 불러오는 중…</div>`}
      ${srcUrl && html`
        <audio
          ref=${audioRef}
          className="att-audio-player"
          controls
          preload="metadata"
          onLoadedMetadata=${(e: SyntheticEvent) => syncAudioTiming(e.currentTarget as HTMLAudioElement)}
          onDurationChange=${(e: SyntheticEvent) => syncAudioTiming(e.currentTarget as HTMLAudioElement)}
          onTimeUpdate=${(e: SyntheticEvent) => syncAudioTiming(e.currentTarget as HTMLAudioElement)}
          onError=${() => {
            if (!isEpochCurrent(epoch)) return
            setAudio(null)
            setWaveform(null)
            setDurationSec(null)
            setError('오디오를 재생하지 못했습니다. 다시 불러오거나 다운로드해 주세요.')
          }}
        />
      `}
      ${srcUrl && waveform?.kind === 'available' && html`
        <button type="button" className="btn-ghost btn-compact"
          onClick=${() => setWaveform({ kind: 'loading', source: attachment.url })}>파형 보기</button>
      `}
      ${srcUrl && waveform?.kind === 'loading' && typeof waveform.source === 'string' && html`
        <span role="status">파형을 불러오는 중…</span>
      `}
      ${srcUrl && waveform?.kind === 'unavailable' && html`
        <span role="status">파형을 표시할 수 없습니다.</span>
      `}
      ${srcUrl && waveform?.kind === 'ready' && html`
        <${AudioWaveform}
          audioRef=${audioRef}
          peaks=${waveform.peaks}
          currentTime=${currentTime}
          duration=${durationSec ?? 0}
        />
      `}
    </div>
  `
}

export type VideoAttachmentCardProps = PlaybackCardProps

export function VideoAttachmentCard(props: VideoAttachmentCardProps) {
  return playbackCard(props, VideoPlayer)
}

function VideoPlayer({ attachment, epoch }: PlaybackSource) {
  const [hostRef, inView] = useInViewOnce<HTMLDivElement>()
  const retry = useRef<HTMLButtonElement>(null)
  const cardTitle = useRef<HTMLDivElement>(null)
  const returnToRetry = useRef(false)
  const [videoUrl, setVideo] = usePlaybackUrl()
  const videoRef = useWorkspacePlayback<HTMLVideoElement>(videoUrl, epoch)
  const [posterUrl, setPoster] = usePlaybackUrl()
  const [naturalDims, setNaturalDims] = useState<{ readonly w: number; readonly h: number } | null>(
    attachment.width && attachment.height ? { w: attachment.width, h: attachment.height } : null,
  )
  const [durationMs, setDurationMs] = useState<number | null>(null)
  const [playbackRate, setPlaybackRate] = useState<(typeof VIDEO_PLAYBACK_RATES)[number]>(1)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const { downloading, downloadError, handleDownload } = usePlaybackDownload({ attachment, epoch })
  const { feedback: copyFeedback, copy: triggerCopy } = useCopyFeedback<'id'>()
  const copiedKey = copyFeedback?.ok ? copyFeedback.key : null
  const [zoomOpen, setZoomOpen] = useState(false)
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    if (!returnToRetry.current) return
    returnToRetry.current = false
    if (document.activeElement === document.body) retry.current?.focus()
  }, [videoUrl])

  useEffect(() => {
    if (videoRef.current) videoRef.current.playbackRate = playbackRate
  }, [playbackRate, videoUrl])

  useEffect(() => {
    if (!isEpochCurrent(epoch) || !inView) return
    const ctrl = new AbortController()
    setLoading(true)
    setError(null)

    void fetchAttachmentPlayback(attachment.url, 'video', { signal: ctrl.signal })
      .then((res) => {
        if (ctrl.signal.aborted || !isEpochCurrent(epoch)) return
        if (!res.ok) {
          setError(res.error.message)
          return
        }
        setVideo('playbackUrl' in res.value ? res.value.playbackUrl : res.value.blob)
      })
      .catch((err) => {
        if (ctrl.signal.aborted) return
        setError(err instanceof Error ? err.message : '비디오를 불러오지 못했습니다.')
      })
      .finally(() => {
        if (!ctrl.signal.aborted) setLoading(false)
      })

    return () => ctrl.abort()
  }, [attachment.url, epoch, inView, attempt, setVideo])

  useEffect(() => {
    if (!videoUrl || !isEpochCurrent(epoch) || !isWorkspaceAttachmentPath(attachment.url)) return
    const ctrl = new AbortController()
    void fetchAttachmentBlob(attachment.url, {
      maxPx: 640,
      format: 'png',
      requireRasterImage: true,
      signal: ctrl.signal,
    })
      .then((res) => {
        if (ctrl.signal.aborted || !isEpochCurrent(epoch) || !res.ok) return
        setPoster(res.value.blob)
      })
      .catch(() => undefined)

    return () => ctrl.abort()
  }, [attachment.url, epoch, videoUrl, setPoster])

  const onPlaybackError = () => {
    if (!isEpochCurrent(epoch)) return
    returnToRetry.current = zoomOpen || document.activeElement === videoRef.current
    setZoomOpen(false)
    setVideo(null)
    setPoster(null)
    setError('동영상을 재생하지 못했습니다. 다시 불러오거나 다운로드해 주세요.')
  }

  const badge = videoFormatBadge(attachment.mime_type, attachment.filename)
  const dims = naturalDims ? `${naturalDims.w}×${naturalDims.h}` : null
  const durStr = durationMs !== null ? formatPlaybackTime(durationMs) : null
  const origin = formatAttachmentOrigin(attachment.origin)
  const meta = [attachment.mime_type, dims, durStr, formatAttachmentBytes(attachment.bytes), origin]
    .filter(Boolean)
    .join(' · ')
  const title = attachment.filename || attachment.caption || attachment.attachment_id

  const cycleRate = () => {
    const idx = VIDEO_PLAYBACK_RATES.indexOf(playbackRate)
    const next = VIDEO_PLAYBACK_RATES[(idx + 1) % VIDEO_PLAYBACK_RATES.length] ?? 1
    setPlaybackRate(next)
  }

  return html`
    <div
      ref=${hostRef}
      className="att-video-card"
      data-testid="attachment-video-card"
      data-attachment-id=${attachment.attachment_id}
    >
      ${(videoUrl || loading || (!inView && !error)) && html`
        <div className="att-video-frame">
          ${videoUrl
            ? html`
                <video
                  ref=${videoRef}
                  className="att-video-el"
                  controls
                  playsInline
                  preload="metadata"
                  poster=${posterUrl ?? undefined}
                  onLoadedMetadata=${(e: SyntheticEvent) => {
                    const el = e.currentTarget as HTMLVideoElement
                    if (el.videoWidth > 0 && el.videoHeight > 0) {
                      setNaturalDims({ w: el.videoWidth, h: el.videoHeight })
                    }
                    if (Number.isFinite(el.duration) && el.duration > 0) {
                      setDurationMs(Math.round(el.duration * 1000))
                    }
                    el.playbackRate = playbackRate
                  }}
                  onError=${onPlaybackError}
                />
              `
            : loading
              ? html`<div className="rich-code-loading">비디오 불러오는 중…</div>`
              : html`<div className="rich-code-loading" data-testid="video-idle-placeholder">화면에 보이면 비디오를 불러옵니다…</div>`}
        </div>
      `}

      <div className="att-video-footer">
        <div className="att-card-head att-video-head">
          <span className="att-audio-badge">${badge}</span>
          <div className="att-card-info">
            <div ref=${cardTitle} tabIndex=${-1} className="att-card-title" title=${title}>${title}</div>
            <div className="att-card-meta mono">${meta}</div>
          </div>
        </div>
        <div className="att-card-actions">
          ${error && html`
            <button ref=${retry} type="button" className="btn-ghost btn-compact"
              onKeyDown=${preventRepeatedEnter}
              onClick=${() => {
                cardTitle.current?.focus({ preventScroll: true })
                setAttempt((n) => n + 1)
              }}>
              다시 불러오기
            </button>
          `}
          ${videoUrl && html`
            <button
              type="button"
              className="btn-ghost btn-compact mono att-video-rate"
              data-testid="video-rate-toggle"
              aria-label=${`재생 속도 ${playbackRate}배속`}
              onClick=${cycleRate}
            >
              ${playbackRate}x
            </button>
            <button
              type="button"
              className="btn-ghost btn-compact"
              ...${previewTrigger(() => {
                videoRef.current?.pause()
                setZoomOpen(true)
              })}
              aria-label=${`${title} 크게 보기`}
            >
              확대
            </button>
          `}
          <button
            type="button"
            className="btn-ghost btn-compact"
            disabled=${downloading}
            onClick=${() => void handleDownload()}
          >
            ${downloading ? '다운로드 중…' : '다운로드'}
          </button>
          <button
            type="button"
            className="btn-ghost btn-compact"
            onClick=${() => void triggerCopy('id', attachment.attachment_id)}
          >
            ${copiedKey === 'id' ? 'ID 복사됨' : 'ID 복사'}
          </button>
        </div>
      </div>

      ${error && !zoomOpen && html`<div className="ap-error" role="alert">${error}</div>`}
      ${downloadError && !zoomOpen && html`<div className="ap-error" role="alert">${downloadError}</div>`}

      ${zoomOpen && videoUrl && html`
        <${MediaLightbox}
          title=${title}
          subtitle=${meta}
          content=${{ kind: 'video', src: videoUrl, poster: posterUrl, workspaceEpoch: epoch, onPlaybackError }}
          errorBanner=${downloadError}
          actions=${html`
            <button type="button" className="btn-ghost btn-compact" aria-disabled=${downloading}
              onKeyDown=${preventRepeatedEnter} onClick=${() => void handleDownload()}>
              ${downloading ? '다운로드 중…' : '다운로드'}
            </button>
          `}
          onClose=${() => setZoomOpen(false)}
        />
      `}
    </div>
  `
}

export interface DocumentAttachmentCardProps {
  readonly attachment: AttachmentRef
  /** Optional rich page preview hook (wired by 9-format document viewers). */
  readonly renderPreview?: (attachment: AttachmentRef) => ReactNode
}

export function DocumentAttachmentCard({
  attachment,
  renderPreview,
}: DocumentAttachmentCardProps) {
  const [downloading, setDownloading] = useState(false)
  const [downloadError, setDownloadError] = useState<string | null>(null)
  const mountedRef = useRef(true)
  const downloadRef = useRef<AbortController | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    setDownloading(false)
    setDownloadError(null)
    return () => {
      // The person asked for this file: let it finish saving. Dropping the ref
      // only stops the late answer from touching the next document's state.
      downloadRef.current = null
    }
  }, [attachment.attachment_id, attachment.url])

  const badge = documentFormatBadge(attachment.mime_type, attachment.filename)
  const docTitle = attachment.filename || attachment.caption || attachment.attachment_id

  const handleDownload = async () => {
    if (downloadRef.current !== null) return
    const controller = new AbortController()
    downloadRef.current = controller
    setDownloading(true)
    setDownloadError(null)
    try {
      const res = await downloadAttachment(attachment, { signal: controller.signal })
      if (!mountedRef.current || controller.signal.aborted || downloadRef.current !== controller) return
      if (!res.ok && res.error.kind !== 'aborted') {
        setDownloadError(res.error.message)
      }
    } catch (err) {
      if (!mountedRef.current || controller.signal.aborted || downloadRef.current !== controller) return
      if (!(err instanceof DOMException && err.name === 'AbortError')) {
        setDownloadError(err instanceof Error ? err.message : '파일을 다운로드하지 못했습니다.')
      }
    } finally {
      if (downloadRef.current === controller) {
        downloadRef.current = null
        if (mountedRef.current && !controller.signal.aborted) {
          setDownloading(false)
        }
      }
    }
  }

  return html`
    <div className="att-card att-doc-card" data-testid="attachment-document-card" data-attachment-id=${attachment.attachment_id}>
      <div className="att-card-head">
        <span className="att-card-badge">${badge}</span>
        <div className="att-card-info">
          <div className="att-card-title" title=${docTitle}>${docTitle}</div>
          <div className="att-card-meta mono">${documentAttachmentMeta(attachment)}</div>
        </div>
        <div className="att-card-actions">
          <button
            type="button"
            className="btn-ghost btn-compact"
            disabled=${downloading}
            onClick=${() => void handleDownload()}
          >
            ${downloading ? '다운로드 중…' : '다운로드'}
          </button>
          ${attachment.filename && ['gp', 'gpx', 'gp3', 'gp4', 'gp5'].includes(fileExtensionOf(attachment.filename)) && html`
            <${MusicOpenButton} name=${attachment.filename} epoch=${sessionEpoch.value} bytes=${async (signal: AbortSignal) => {
              const res = await fetchAttachmentBlob(attachment.url, { signal })
              if (!res.ok) throw new Error(res.error.message)
              return new Uint8Array(await res.value.blob.arrayBuffer())
            }} />`}
          <${DocumentAttachmentCopyButtons} attachment=${attachment} buttonClass="btn-ghost btn-compact" />
        </div>
      </div>
      ${renderPreview?.(attachment)}
      ${downloadError && html`<div className="ap-error" role="alert">${downloadError}</div>`}
    </div>
  `
}

export interface YoutubeEmbedCardProps {
  readonly videoId: string
  readonly startSec?: number | null
  readonly label?: string | null
}

const YOUTUBE_ID_RE = /^[A-Za-z0-9_-]{11}$/

export function buildYoutubeEmbedUrl(videoId: string, startSec?: number | null): string | null {
  if (!YOUTUBE_ID_RE.test(videoId)) return null
  const params = new URLSearchParams({ autoplay: '1' })
  if (typeof startSec === 'number' && Number.isInteger(startSec) && startSec > 0) {
    params.set('start', String(startSec))
  }
  return `https://www.youtube-nocookie.com/embed/${videoId}?${params.toString()}`
}

export function buildYoutubeWatchUrl(videoId: string, startSec?: number | null): string | null {
  if (!YOUTUBE_ID_RE.test(videoId)) return null
  const startParam = typeof startSec === 'number' && Number.isInteger(startSec) && startSec > 0
    ? `&t=${startSec}s`
    : ''
  return `https://www.youtube.com/watch?v=${videoId}${startParam}`
}

export function YoutubeEmbedCard({
  videoId,
  startSec = null,
  label = null,
}: YoutubeEmbedCardProps) {
  const [activated, setActivated] = useState(false)
  usePinVirtualRow(activated)
  const embedUrl = buildYoutubeEmbedUrl(videoId, startSec)
  const watchUrl = buildYoutubeWatchUrl(videoId, startSec)
  if (!embedUrl || !watchUrl) return null

  const title = label?.trim() || `YouTube (${videoId})`
  const startBadge = typeof startSec === 'number' && startSec > 0
    ? ` · ${formatPlaybackTime(startSec * 1000)}부터`
    : ''

  return html`
    <div
      className="att-card att-youtube-card"
      data-testid="youtube-embed-card"
      data-youtube-id=${videoId}
    >
      ${activated
        ? html`
            <div className="att-youtube-frame">
              <iframe
                className="att-youtube-iframe"
                src=${embedUrl}
                title=${title}
                sandbox=${YOUTUBE_SANDBOX}
                allow=${YOUTUBE_ALLOW}
                referrerPolicy="strict-origin-when-cross-origin"
                allowFullScreen
              />
            </div>
          `
        : html`
            <div className="att-card-head">
              <span className="att-audio-badge">YOUTUBE</span>
              <div className="att-card-info">
                <div className="att-card-title" title=${title}>${title}</div>
                <div className="att-card-meta mono">youtube-nocookie.com/${videoId}${startBadge}</div>
              </div>
              <div className="att-card-actions">
                <button
                  type="button"
                  className="btn-primary btn-compact"
                  data-testid="youtube-play-btn"
                  onClick=${() => setActivated(true)}
                >
                  YouTube에서 재생
                </button>
                <a
                  className="btn-ghost btn-compact"
                  href=${watchUrl}
                  target="_blank"
                  rel="noopener noreferrer"
                >
                  새 탭
                </a>
              </div>
            </div>
          `}
    </div>
  `
}
