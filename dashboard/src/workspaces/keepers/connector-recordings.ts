import { formatPlaybackTime } from '../../components/common/attachment-playback-timing'
import { asRecord, asString } from '../../lib/json-coerce'
import { isValidYoutubeVideoId } from '../../lib/keeper-media'
import { portraitSource, resultImage } from './connector-media'
import {
  collection, date, hasError, list, meta, nonnegativeInt, operations, serviceLink, single,
  type ConnectorItem, type Registration, type Row, type Template,
} from './connector-model'

type Artist = { readonly name: string; readonly href?: string | null }
export interface Recording {
  readonly artists: readonly Artist[]
  readonly position?: number
  readonly artwork?: string
  readonly albumHref?: string | null
  readonly explicit?: boolean
  readonly track?: string
  readonly disc?: string
  readonly genres?: readonly string[]
}

function milliseconds(value: unknown) {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : undefined
}

function duration(ms?: number) {
  if (ms === undefined) return
  if (ms < 3600000) return formatPlaybackTime(ms)
  return Math.floor(ms / 3600000) + ':' + formatPlaybackTime(ms % 3600000).padStart(5, '0')
}

function spotifyLink(row: Row | null, type: string) {
  const href = serviceLink(asRecord(row?.external_urls)?.spotify, 'open.spotify.com')
  if (!href) return null
  const [, kind, id] = new URL(href).pathname.match(/^\/(?:intl-[\w-]+\/)?([a-z]+)\/([a-zA-Z0-9]+)\/?$/) ?? []
  return kind === type && id && (row?.id == null || row.id === id) ? href : null
}

function artwork(raw: unknown) {
  const pictures = Array.isArray(raw) ? raw.map(asRecord).filter(img => img && !hasError(img)) : []
  return portraitSource(pictures.map(img => img?.url), value => resultImage(value, 'i.scdn.co', 'image-cdn-ak.spotifycdn.com'))
}

function spotify(row: Row, page: Row | null, index: number): ConnectorItem | null {
  // Playlist responses use item, older recordings use track. A missing
  // entry still occupies a position. Never replace an explicit null.
  const raw = Object.hasOwn(row, 'item') ? row.item : Object.hasOwn(row, 'track') ? row.track : row
  const offset = page?.offset
  const position = typeof offset === 'number' && Number.isSafeInteger(offset) && offset >= 0
    && Number.isSafeInteger(offset + index + 1) ? offset + index + 1 : undefined
  if (raw === null) return {
    kind: 'track', title: '불러올 수 없는 항목', href: null, metadata: {}, recording: { artists: [], position },
  }
  const track = asRecord(raw)
  const title = asString(track?.name)
  if (!track || !title || hasError(track)) return null
  const episode = track.type === 'episode'
  const durationMs = milliseconds(track.duration_ms)
  const album = asRecord(episode ? track.show : track.album)
  if (hasError(album)) return null
  const artists: Artist[] = []
  if (episode) {
    const name = asString(album?.publisher)
    if (name) artists.push({ name })
  } else {
    if (!Array.isArray(track.artists) || !track.artists.length) return null
    for (const rawArtist of track.artists) {
      const artist = asRecord(rawArtist)
      const name = asString(artist?.name)
      if (!name || hasError(artist)) return null
      artists.push({ name, href: spotifyLink(artist, 'artist') })
    }
  }
  return {
    kind: 'track', title, durationMs, href: spotifyLink(track, episode ? 'episode' : 'track'),
    metadata: meta({
      type: episode ? '에피소드' : undefined, artist: artists.map(a => a.name).join(', '),
      album: episode ? undefined : album?.name, show: episode ? album?.name : undefined,
      released: episode ? track.release_date : album?.release_date, duration: duration(durationMs),
      status: track.is_playable === false ? '재생 불가' : undefined,
    }),
    recording: {
      artists, position, artwork: artwork(episode ? track.images ?? album?.images : album?.images),
      albumHref: spotifyLink(album, episode ? 'show' : 'album'), explicit: track.explicit === true,
      track: nonnegativeInt(track.track_number), disc: nonnegativeInt(track.disc_number),
    },
  }
}

function appleCover(raw: unknown) {
  const art = asRecord(raw)
  if (!art || hasError(art)) return
  const url = asString(art.url)
  if (!url) return
  const size = [art.width, art.height].reduce<number>((size, dimension) =>
    typeof dimension === 'number' && Number.isSafeInteger(dimension) && dimension > 0 ? Math.min(size, dimension) : size, 512)
  const src = url.replaceAll('{w}', String(size)).replaceAll('{h}', String(size))
  return /[{}]/.test(src) ? undefined : resultImage(src, '.mzstatic.com')
}

function appleMusic(row: Row): ConnectorItem | null {
  const attrs = asRecord(row.attributes)
  const title = asString(attrs?.name)
  const artist = asString(attrs?.artistName)
  if (!attrs || !title || !artist || hasError(attrs)) return null
  const durationMs = milliseconds(attrs.durationInMillis)
  const genres = Array.isArray(attrs.genreNames) ? attrs.genreNames.flatMap(g => asString(g) ?? []) : []
  return {
    kind: 'track', title, durationMs, href: serviceLink(attrs.url, 'music.apple.com'),
    metadata: meta({
      artist, album: attrs.albumName, duration: duration(durationMs), released: attrs.releaseDate,
      genre: genres.join(', '),
    }),
    recording: {
      artists: [{ name: artist }], artwork: appleCover(attrs.artwork), genres,
      explicit: attrs.contentRating === 'explicit', track: nonnegativeInt(attrs.trackNumber), disc: nonnegativeInt(attrs.discNumber),
    },
  }
}

function videoMilliseconds(raw: unknown) {
  const value = asString(raw)
  const digits = value?.match(/^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$/)
  if (!digits || !digits.slice(1).some(Boolean) || value?.endsWith('T')) return
  const [, days, hours, minutes, seconds] = digits
  return milliseconds((((Number(days ?? 0) * 24 + Number(hours ?? 0)) * 60 + Number(minutes ?? 0)) * 60 + Number(seconds ?? 0)) * 1000)
}

function count(value: unknown) {
  return typeof value === 'string' && /^\d+$/.test(value) ? value : nonnegativeInt(value)
}

function video(row: Row): ConnectorItem | null {
  const videoId = asRecord(row.id)?.videoId ?? row.id
  const snippet = asRecord(row.snippet)
  const title = asString(snippet?.title)
  if (!title || !snippet || hasError(snippet) || !isValidYoutubeVideoId(videoId)) return null
  const images = asRecord(snippet.thumbnails)
  const poster = !hasError(images) ? portraitSource(['high', 'medium', 'standard', 'default'].map(size => {
    const image = asRecord(images?.[size])
    return !hasError(image) ? image?.url : undefined
  }), raw => {
    const src = resultImage(raw, 'i.ytimg.com', 'img.youtube.com')
    if (!src || src.startsWith('data:')) return src
    const match = new URL(src).pathname.match(/^\/vi(?:_webp)?\/([^/]+)\//)
    return match?.[1] === videoId ? src : undefined
  }) : undefined
  const details = asRecord(row.contentDetails)
  const stats = asRecord(row.statistics)
  const current = snippet.liveBroadcastContent
  const durationMs = !hasError(details) && current !== 'live' && current !== 'upcoming'
    ? videoMilliseconds(details?.duration) : undefined
  return {
    kind: 'video', title, durationMs, href: `https://www.youtube.com/watch?v=${videoId}`, preview: { kind: 'video', videoId, poster },
    metadata: meta({
      channel: snippet.channelTitle, updated: date(snippet.publishedAt),
      status: current === 'live' ? '실시간' : current === 'upcoming' ? '공개 예정' : undefined,
      duration: duration(durationMs),
      ...(!hasError(stats) && { views: count(stats?.viewCount), likes: count(stats?.likeCount), comments: count(stats?.commentCount) }),
    }),
    excerpt: asString(snippet.description),
  }
}

const tracks: Template['decode'] = (value, env) => {
  const tracks = asRecord(env?.tracks)
  return hasError(tracks) ? null : list(tracks?.items ?? env?.tracks ?? env?.items ?? value, spotify, tracks ?? env)
}
const songs: Template['decode'] = (value, env) => {
  const results = asRecord(env?.results)
  const songs = asRecord(results?.songs)
  return hasError(results) || hasError(songs) ? null : list(songs?.data ?? env?.data ?? value, appleMusic)
}

export const recordingTemplates: Registration[] = [
  ...operations('spotify', ['search', 'search_tracks', 'get_playlist_tracks', 'get_playlist_items', 'get_tracks'], '곡', tracks),
  ...operations('spotify', ['get_track'], '곡 상세', single(spotify)),
  ...operations('applemusic', ['search', 'search_songs', 'get_songs'], '곡', songs),
  ...operations('youtube', ['search', 'list_videos', 'search_videos'], '동영상', collection('items', video)),
]
