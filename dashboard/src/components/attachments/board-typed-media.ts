/**
 * Playback for the audio, MIDI, video and YouTube entries of a Board post's
 * typed `attachments` argument (`BoardPost.media`). These are not workspace
 * attachments: an entry is an https URL or a Tool_blob_store sha256, so they
 * do not go through `<AttachmentGallery>` and its same-origin media paths.
 *
 * - audio: `<audio controls>`. A URL is fetched by the browser only when the
 *   reader presses play (`preload="none"`).
 * - stored audio: after the reader asks for the bytes, a bar waveform is
 *   decoded with `decodeAudioData` (stored files only, capped by file size
 *   and by listening time) and drawn over the native controls; once the
 *   duration is known, pressing it seeks and the played bars follow the
 *   playback position.
 * - midi: `<MidiScorePlayer>`, after the reader asks for the bytes.
 * - youtube: a URL only, drawn with the shared `<YoutubeEmbedCard>`. Nothing
 *   is requested from YouTube until the reader presses play, and the URL goes
 *   through the same strict parser as Markdown embeds; one it rejects stays a
 *   plain link card.
 * - video: `<video controls playsInline>`. A URL is fetched by the browser
 *   only when the reader presses play; stored bytes load on request like
 *   audio, and no waveform is drawn for them.
 * - stored bytes: `GET /api/v1/artifact-bytes/<sha256>`, which needs admin.
 *
 * Authenticated member workspaces only (`canAccessMemberWorkspace`). Stored
 * artifact bytes require admin access (`GET /api/v1/artifact-bytes/<sha256>`),
 * and strict CSP policies may still restrict external media or YouTube iframes,
 * in which case the card explains why playback is unavailable.
 */

import { html } from '../../lib/html'
import {
  useEffect,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { graphql, useFragment } from 'react-relay'
import type {
  BoardPostMediaKind,
  BoardTypedMedia_media$data,
  BoardTypedMedia_media$key,
} from '../../__generated__/BoardTypedMedia_media.graphql'
import { buildAttachmentAuthHeaders } from '../../api/attachments'
import { authSession, canAccessMemberWorkspace, currentSessionEpoch, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { parseYoutubeUrl } from '../../lib/keeper-media'
import { MusicOpenButton } from '../common/music-open'
import { MidiScorePlayer } from '../common/alphatab-score'
import { YoutubeEmbedCard } from './attachment-cards'
import { formatAttachmentBytes } from './validation'
import { formatAudioTime } from './audio-waveform'

const mediaFragment = graphql`
  fragment BoardTypedMedia_media on BoardPostMedia @relay(plural: true) {
    __typename
    ... on BoardPostMediaArtifact {
      kind
      name
      sha256
      bytes
    }
    ... on BoardPostMediaUrl {
      kind
      name
      url
    }
  }
`

export interface PlayableMedia {
  readonly kind: 'audio' | 'midi' | 'video' | 'youtube'
  readonly label: string
  readonly source:
    | { readonly kind: 'url'; readonly url: string }
    | { readonly kind: 'artifact'; readonly sha256: string; readonly bytes: number }
}

function playerOf(kind: BoardPostMediaKind): PlayableMedia['kind'] | null {
  switch (kind) {
    case 'AUDIO': return 'audio'
    case 'MIDI': return 'midi'
    case 'VIDEO': return 'video'
    case 'YOUTUBE': return 'youtube'
    case 'IMAGE':
    case 'EXTERNAL_LINK':
    case 'FILE':
    case 'SCORE':
      return null
    default: {
      const unnamed: '%future added value' = kind
      void unnamed
      return null
    }
  }
}

function playable(entry: BoardTypedMedia_media$data[number]): readonly PlayableMedia[] {
  switch (entry.__typename) {
    case 'BoardPostMediaUrl': {
      const kind = playerOf(entry.kind)
      if (kind === null) return []
      return [{ kind, label: entry.name || entry.url, source: { kind: 'url', url: entry.url } }]
    }
    case 'BoardPostMediaArtifact': {
      const kind = playerOf(entry.kind)
      // A YouTube entry is a link to a video hosted elsewhere. A stored file is not one and could not play.
      if (kind === null || kind === 'youtube') return []
      const { sha256, bytes } = entry
      return [{ kind, label: entry.name || `sha256:${sha256.slice(0, 12)}`, source: { kind: 'artifact', sha256, bytes } }]
    }
    default: {
      const unnamed: '%other' = entry.__typename
      void unnamed
      return []
    }
  }
}

// Decoding draws the whole file into PCM memory, so stored audio above this
// budget keeps the plain player. URL audio is never fetched by us, and MIDI
// is a score with no waveform, so both stay as they are.
export const WAVEFORM_MAX_FILE_BYTES = 20 * 1024 * 1024
// PCM memory and the peak walk grow with the listening time, not with the
// compressed bytes (a 20 MB MP3 is about twenty minutes, hundreds of MB of
// PCM), so a decoded file also has a time budget.
export const WAVEFORM_MAX_SECONDS = 15 * 60
export const WAVEFORM_BAR_COUNT = 96

/** Loudest absolute sample per bar, clamped to 0..1. NaN samples stay silent. */
export function waveformPeaks(channels: readonly Float32Array[], barCount: number): number[] {
  const peaks = new Array<number>(barCount).fill(0)
  for (const data of channels) {
    if (data.length === 0) continue
    const step = data.length / barCount
    for (let bar = 0; bar < barCount; bar++) {
      const start = Math.floor(bar * step)
      const end = Math.min(data.length, Math.max(start + 1, Math.floor((bar + 1) * step)))
      let peak = 0
      for (let i = start; i < end; i++) {
        const sample = Math.abs(data[i] ?? 0)
        // `NaN > peak` is false, so NaN samples leave the bar as it is.
        if (sample > peak) peak = sample
      }
      if (peak > (peaks[bar] ?? 0)) peaks[bar] = peak
    }
  }
  return peaks.map((peak) => (!Number.isFinite(peak)
    ? peak > 0 ? 1 : 0
    : Math.min(1, Math.max(0, peak))))
}

function resolveDecodeContextCtor(): (new (numberOfChannels: number, length: number, sampleRate: number) => OfflineAudioContext) | null {
  if (typeof window === 'undefined') return null
  const w = window as unknown as {
    OfflineAudioContext?: new (numberOfChannels: number, length: number, sampleRate: number) => OfflineAudioContext
    webkitOfflineAudioContext?: new (numberOfChannels: number, length: number, sampleRate: number) => OfflineAudioContext
  }
  return w.OfflineAudioContext ?? w.webkitOfflineAudioContext ?? null
}

// Never rejects: every step that can throw is inside the `try`, so a caller
// may chain `.then` alone without leaving an unhandled rejection behind.
async function decodeWaveformPeaks(buffer: ArrayBuffer): Promise<number[] | null> {
  const Ctor = resolveDecodeContextCtor()
  if (!Ctor) return null
  try {
    // An offline context needs no user gesture; decoding resamples into it and
    // the context itself is discarded right after.
    const context = new Ctor(1, 1, 44100)
    const audio = await context.decodeAudioData(buffer)
    // The PCM is already in memory by now; this spares the main thread the
    // walk over every sample.
    if (!(audio.duration <= WAVEFORM_MAX_SECONDS)) return null
    const channels: Float32Array[] = []
    for (let channel = 0; channel < audio.numberOfChannels; channel++) {
      channels.push(audio.getChannelData(channel))
    }
    return waveformPeaks(channels, WAVEFORM_BAR_COUNT)
  } catch {
    // A file the browser cannot decode keeps the plain player, quietly.
    return null
  }
}

async function fetchMediaBytes(source: PlayableMedia['source'], signal: AbortSignal): Promise<ArrayBuffer> {
  // The workspace token goes only to this server, never to an external URL.
  const response = source.kind === 'artifact'
    ? await fetch(resolveWorkspaceUrl(`/api/v1/artifact-bytes/${source.sha256}`), {
        credentials: 'same-origin',
        redirect: 'error',
        headers: buildAttachmentAuthHeaders('GET'),
        signal,
      })
    : await fetch(source.url, { credentials: 'omit', referrerPolicy: 'no-referrer', signal })
  if (source.kind === 'artifact' && (response.status === 401 || response.status === 403)) {
    throw new Error('저장된 파일을 열 권한이 없습니다. 관리자 로그인이 필요합니다.')
  }
  if (!response.ok) throw new Error(`파일을 불러오지 못했습니다 (HTTP ${response.status}).`)
  return response.arrayBuffer()
}

function BoardTypedYoutubeCard({
  label,
  url,
  playable,
}: {
  readonly label: string
  readonly url: string
  readonly playable: boolean
}) {
  const target = parseYoutubeUrl(url)
  // The embed is an iframe to YouTube, which the multi-account CSP blocks.
  if (playable && target) {
    return html`
      <div data-testid="board-typed-youtube">
        <${YoutubeEmbedCard} videoId=${target.videoId} startSec=${target.startSec} label=${label} />
      </div>
    `
  }
  return html`
    <div className="att-card att-youtube-card" data-testid="board-typed-youtube">
      <div className="att-card-head">
        <span className="att-audio-badge">YOUTUBE</span>
        <div className="att-card-info">
          <div className="att-card-title">${label}</div>
        </div>
        <div className="att-card-actions">
          <a className="btn-ghost btn-compact" href=${url} target="_blank" rel="noopener noreferrer">원본 열기</a>
        </div>
      </div>
      <div className="att-card-meta">
        ${target
          ? '워크스페이스 멤버 권한이 있어야 여기서 재생할 수 있습니다.'
          : 'YouTube 영상 주소로 읽히지 않아 여기서 재생할 수 없습니다.'}
      </div>
    </div>
  `
}

function BoardTypedMediaCard({
  media,
  workspaceEpoch,
}: {
  readonly media: PlayableMedia
  readonly workspaceEpoch: number
}) {
  const [bytes, setBytes] = useState<Uint8Array | null>(null)
  const [objectUrl, setObjectUrl] = useState<string | null>(null)
  const [wave, setWave] = useState<{ readonly peaks: readonly number[] } | null>(null)
  const [playback, setPlayback] = useState<{ readonly current: number; readonly duration: number } | null>(null)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const request = useRef<AbortController | null>(null)
  const audioRef = useRef<HTMLAudioElement | null>(null)

  useEffect(() => () => request.current?.abort(), [])
  useEffect(() => () => {
    if (objectUrl) URL.revokeObjectURL(objectUrl)
  }, [objectUrl])

  if (workspaceEpoch !== sessionEpoch.value) return null

  const { kind, label, source } = media
  const playable = canAccessMemberWorkspace(authSession.value)
  if (kind === 'youtube') {
    // `playable` lets only a URL through for YouTube.
    return source.kind === 'url'
      ? html`<${BoardTypedYoutubeCard} label=${label} url=${source.url} playable=${playable} />`
      : null
  }
  // Audio and video play from a URL or from the loaded bytes; MIDI is a score.
  const stream = kind === 'audio' || kind === 'video'
  const directUrl = playable && stream && source.kind === 'url' ? source.url : null
  const mediaSrc = playable && stream ? directUrl ?? objectUrl : null

  function syncPlayback() {
    const audio = audioRef.current
    if (!audio) return
    const duration = audio.duration
    setPlayback({
      current: Number.isFinite(audio.currentTime) ? audio.currentTime : 0,
      duration: Number.isFinite(duration) && duration > 0 ? duration : 0,
    })
  }

  function seekToRatio(ratio: number) {
    const audio = audioRef.current
    const duration = playback?.duration ?? 0
    if (!audio || !Number.isFinite(ratio) || !(duration > 0)) return
    audio.currentTime = Math.min(1, Math.max(0, ratio)) * duration
  }

  function onWaveClick(event: ReactMouseEvent) {
    const rect = (event.currentTarget as HTMLElement).getBoundingClientRect()
    seekToRatio(rect.width > 0 ? (event.clientX - rect.left) / rect.width : Number.NaN)
  }

  function onWaveKeyDown(event: ReactKeyboardEvent) {
    const audio = audioRef.current
    const duration = playback?.duration ?? 0
    if (!audio || !(duration > 0)) return
    const jump = event.key === 'Home' ? 0 : event.key === 'End' ? duration : null
    const delta = event.key === 'ArrowLeft' ? -5 : event.key === 'ArrowRight' ? 5 : null
    if (jump === null && delta === null) return
    event.preventDefault()
    const current = Number.isFinite(audio.currentTime) ? audio.currentTime : 0
    const target = jump !== null ? jump : current + (delta ?? 0)
    audio.currentTime = Math.min(duration, Math.max(0, target))
  }

  async function load() {
    // Whatever an earlier load still has in flight belongs to that load; a
    // late decode must not draw bars over this one's result or error.
    request.current?.abort()
    const controller = new AbortController()
    request.current = controller
    setLoading(true)
    setError(null)
    setWave(null)
    setPlayback(null)
    try {
      const buffer = await fetchMediaBytes(source, controller.signal)
      if (controller.signal.aborted) return
      if (kind === 'midi') setBytes(new Uint8Array(buffer))
      else {
        setObjectUrl(URL.createObjectURL(new Blob([buffer])))
        // The bytes are already in memory, so the waveform adds no request.
        // The Blob made its own copy, so decoding may detach `buffer`.
        if (kind === 'audio' && source.kind === 'artifact' && source.bytes <= WAVEFORM_MAX_FILE_BYTES) {
          // `decodeAudioData` is not cancellable: aborting the load only
          // drops the draw below, the decode itself still runs to completion.
          void decodeWaveformPeaks(buffer).then((peaks) => {
            if (!controller.signal.aborted && peaks) setWave({ peaks })
          })
        }
      }
    } catch (cause) {
      if (!controller.signal.aborted) {
        // `fetch` rejects with a TypeError when the request never got an answer (network or CORS).
        setError(cause instanceof Error && !(cause instanceof TypeError)
          ? cause.message
          : '파일을 불러오지 못했습니다. 네트워크나 대상 서버의 CORS 설정을 확인하세요.')
      }
    } finally {
      if (!controller.signal.aborted) setLoading(false)
    }
  }

  const size = source.kind === 'artifact' ? formatAttachmentBytes(source.bytes) : null
  const waveProgress = playback && playback.duration > 0 ? playback.current / playback.duration : 0
  // Without a duration there is nowhere to seek to. A slider that cannot move
  // lies to a screen reader, so until the duration arrives the bars are a picture.
  const seekable = playback !== null && playback.duration > 0

  return html`
    <div className="att-card att-audio-card" data-testid=${`board-typed-${kind}`}>
      <div className="att-card-head">
        <span className="att-audio-badge">${kind === 'midi' ? 'MIDI' : kind === 'video' ? 'VIDEO' : 'AUDIO'}</span>
        <div className="att-card-info">
          <div className="att-card-title">${label}</div>
          ${size && html`<div className="att-card-meta mono">${size}</div>`}
        </div>
        <div className="att-card-actions">
          ${playable && !mediaSrc && !bytes && html`
            <button type="button" className="btn-ghost btn-compact" disabled=${loading} onClick=${load}>
              ${loading ? '불러오는 중…' : '불러오기'}
            </button>
          `}
          ${kind === 'midi' && bytes && html`<${MusicOpenButton} name=${label} fallbackExtension=".mid" bytes=${() => bytes} epoch=${workspaceEpoch} />`}
          ${source.kind === 'url' && html`
            <a className="btn-ghost btn-compact" href=${source.url} target="_blank" rel="noopener noreferrer">원본 열기</a>
          `}
        </div>
      </div>
      ${!playable && html`<div className="att-card-meta">워크스페이스 멤버 권한이 있어야 여기서 재생할 수 있습니다.</div>`}
      ${error && html`<div className="ap-error" role="alert">${error}</div>`}
      ${kind === 'audio' && mediaSrc && html`
        <audio
          ref=${audioRef}
          className="att-audio-player"
          controls
          src=${mediaSrc}
          preload=${directUrl ? 'none' : 'metadata'}
          onError=${() => {
            // The load is over: a decode still running must not draw bars for
            // a file the browser cannot play.
            request.current?.abort()
            setError('브라우저가 이 오디오를 재생하지 못했습니다.')
            // Dropping the blob brings the load button back for another try.
            setObjectUrl(null)
            setWave(null)
            setPlayback(null)
          }}
          onPlaying=${() => setError(null)}
          onTimeUpdate=${syncPlayback}
          onDurationChange=${syncPlayback}
        />
      `}
      ${kind === 'video' && mediaSrc && html`
        <video
          className="att-video-el"
          controls
          playsInline
          src=${mediaSrc}
          preload=${directUrl ? 'none' : 'metadata'}
          onError=${() => {
            // The load is over; dropping the blob brings the load button back.
            request.current?.abort()
            setError('브라우저가 이 비디오를 재생하지 못했습니다.')
            setObjectUrl(null)
          }}
        />
      `}
      ${wave && html`
        <div
          className=${seekable ? 'att-wave' : 'att-wave is-inert'}
          role=${seekable ? 'slider' : 'img'}
          tabIndex=${seekable ? 0 : undefined}
          aria-label=${seekable ? '재생 파형' : '재생 파형 (길이를 알 수 없어 파형으로 이동할 수 없음)'}
          aria-valuemin=${seekable ? 0 : undefined}
          aria-valuemax=${seekable ? (playback?.duration ?? 0) : undefined}
          aria-valuenow=${seekable ? (playback?.current ?? 0) : undefined}
          aria-valuetext=${seekable && playback
            ? `${formatAudioTime(playback.current)} / ${formatAudioTime(playback.duration)}`
            : undefined}
          data-testid="board-typed-waveform"
          onClick=${seekable ? onWaveClick : undefined}
          onKeyDown=${seekable ? onWaveKeyDown : undefined}
        >
          ${wave.peaks.map((peak, index) => html`<span
            key=${index}
            className=${(index + 0.5) / wave.peaks.length <= waveProgress ? 'att-wave-bar is-played' : 'att-wave-bar'}
            style=${{ height: `${Math.max(8, Math.round(peak * 100))}%` }}
          />`)}
        </div>
        ${playback && playback.duration > 0 && html`
          <div className="att-wave-time mono">${formatAudioTime(playback.current)} / ${formatAudioTime(playback.duration)}</div>
        `}
      `}
      ${playable && bytes && html`<${MidiScorePlayer} bytes=${bytes} title=${label} />`}
    </div>
  `
}

export function BoardMediaCards({
  media,
  workspaceEpoch = currentSessionEpoch(),
}: {
  readonly media: readonly PlayableMedia[]
  readonly workspaceEpoch?: number
}) {
  if (media.length === 0) return null
  return html`
    <div className="att-gallery" data-testid="board-typed-media">
      <div className="att-nonimage-list">
        ${media.map((item, index) => html`
          <${BoardTypedMediaCard}
            key=${`${workspaceEpoch}:${index}:${item.source.kind === 'url' ? item.source.url : item.source.sha256}`}
            media=${item}
            workspaceEpoch=${workspaceEpoch}
          />
        `)}
      </div>
    </div>
  `
}

/** The entries that play. The rest are not drawn here. */
export function BoardTypedMediaList(props: { readonly media: BoardTypedMedia_media$key }) {
  const media = useFragment(mediaFragment, props.media)
  return html`<${BoardMediaCards} media=${media.flatMap(playable)} />`
}
