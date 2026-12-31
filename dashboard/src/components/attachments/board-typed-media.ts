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
import { Suspense, useEffect, useRef, useState } from 'react'
import { graphql, useFragment } from 'react-relay'
import type {
  BoardPostMediaKind,
  BoardTypedMedia_media$data,
  BoardTypedMedia_media$key,
} from '../../__generated__/BoardTypedMedia_media.graphql'
import { buildAttachmentAuthHeaders } from '../../api/attachments'
import { authSession, canAccessMemberWorkspace, currentSessionEpoch, resolveWorkspaceUrl, sessionEpoch } from '../../core/auth'
import { parseYoutubeUrl } from '../../lib/keeper-media'
import { CodeLoadError, createPreloadableLazy } from '../../lib/lazy-component'
import { ErrorBoundary } from '../common/error-boundary'
import { MusicOpenButton } from '../common/music-open'
import { YoutubeEmbedCard } from './attachment-cards'
import { AudioWaveform, WAVEFORM_MAX_FILE_BYTES, decodeAudioWaveformPeaks } from './audio-waveform'
import { formatAttachmentBytes } from './validation'

const lazyMidiScorePlayer = createPreloadableLazy(
  async () => (await import('../common/alphatab-score')).MidiScorePlayer,
)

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

export const BOARD_WAVEFORM_BAR_COUNT = 96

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
          <div className="att-card-title" title=${label}>${label}</div>
        </div>
        <div className="att-card-actions">
          <a className="btn-ghost btn-compact" href=${url} target="_blank" rel="noopener noreferrer">원본 열기</a>
        </div>
      </div>
      <div className="att-card-meta">
        ${target
          ? '작업 공간 구성원 권한이 있어야 여기서 재생할 수 있습니다.'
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
          void decodeAudioWaveformPeaks(buffer, BOARD_WAVEFORM_BAR_COUNT).then((peaks) => {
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

  return html`
    <div className="att-card att-audio-card" data-testid=${`board-typed-${kind}`}>
      <div className="att-card-head">
        <span className="att-audio-badge">${kind === 'midi' ? 'MIDI' : kind === 'video' ? 'VIDEO' : 'AUDIO'}</span>
        <div className="att-card-info">
          <div className="att-card-title" title=${label}>${label}</div>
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
      ${!playable && html`<div className="att-card-meta">작업 공간 구성원 권한이 있어야 여기서 재생할 수 있습니다.</div>`}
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
        <${AudioWaveform}
          audioRef=${audioRef}
          peaks=${wave.peaks}
          currentTime=${playback?.current ?? 0}
          duration=${playback?.duration ?? 0}
          testId="board-typed-waveform"
        />
      `}
      ${playable && bytes && html`
        <${ErrorBoundary}
          label="MIDI 플레이어"
          severity="recoverable"
          resetKey=${label}
          fallback=${(loadErr: Error, reset: () => void) => html`
            <div className="ap-error" role="alert" data-testid="board-midi-player-load-error">
              <span>${loadErr instanceof CodeLoadError ? 'MIDI 플레이어를 불러오지 못했습니다.' : loadErr.message}</span>
              <button type="button" className="btn-ghost btn-compact" onClick=${reset}>다시 시도</button>
            </div>
          `}
        >
          <${Suspense} fallback=${html`<div className="rich-code-loading" role="status">MIDI 플레이어를 불러오는 중…</div>`}>
            <${lazyMidiScorePlayer.Component} bytes=${bytes} title=${label} />
          <//>
        <//>
      `}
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
