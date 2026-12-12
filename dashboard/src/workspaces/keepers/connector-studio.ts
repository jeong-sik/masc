import { asRecord, asString } from '../../lib/json-coerce'
import { isValidYoutubeVideoId } from '../../lib/keeper-media'
import { formatPlaybackTime } from '../../components/common/alphatab-score'
import {
  collection, date, hasError, list, meta, operations, serviceLink, single,
  type Clip, type ConnectorItem, type DesignBounds, type DesignLayout, type Registration, type Row, type Template,
} from './connector-model'

function duration(raw: unknown) {
  return typeof raw === 'number' && Number.isSafeInteger(raw) && raw >= 0 ? formatPlaybackTime(raw) : undefined
}

function spotify(row: Row): ConnectorItem | null {
  const track = asRecord(row.track) ?? row
  const title = asString(track.name)
  if (!title || !Array.isArray(track.artists) || hasError(track)) return null
  const artists = track.artists.map(artist => asString(asRecord(artist)?.name))
  if (!artists.length || artists.some(name => !name)) return null
  return {
    kind: 'track', title, href: serviceLink(asRecord(track.external_urls)?.spotify, 'open.spotify.com'),
    metadata: meta({ artist: artists.join(', '), album: asRecord(track.album)?.name, duration: duration(track.duration_ms) }),
  }
}

function appleMusic(row: Row): ConnectorItem | null {
  const attrs = asRecord(row.attributes)
  const title = asString(attrs?.name)
  if (!attrs || !title || !asString(attrs.artistName) || hasError(attrs)) return null
  return {
    kind: 'track', title, href: serviceLink(attrs.url, 'music.apple.com'),
    metadata: meta({ artist: attrs.artistName, album: attrs.albumName, duration: duration(attrs.durationInMillis) }),
  }
}

function video(row: Row): ConnectorItem | null {
  const videoId = asRecord(row.id)?.videoId ?? row.id
  const snippet = asRecord(row.snippet)
  const title = asString(snippet?.title)
  if (!title || !snippet || !isValidYoutubeVideoId(videoId)) return null
  return {
    kind: 'video', title, href: `https://www.youtube.com/watch?v=${videoId}`, preview: { kind: 'video', videoId },
    metadata: meta({ channel: snippet.channelTitle, updated: date(snippet.publishedAt) }),
    excerpt: asString(snippet.description),
  }
}

function clips(value: unknown): Clip[] | null {
  if (!Array.isArray(value)) return null
  const decoded: Clip[] = []
  for (const raw of value) {
    const clip = asRecord(raw)
    const start = clip?.start
    const duration = clip?.duration
    if (!clip || hasError(clip) || typeof start !== 'number' || typeof duration !== 'number'
      || start < 0 || duration <= 0 || !Number.isFinite(start + duration) || start + duration <= start) return null
    decoded.push({ name: asString(clip.name) ?? `클립 ${decoded.length + 1}`, start, duration })
  }
  return decoded
}

// Every track shares the same seconds axis, even when a track is muted.
const tracks: Template['decode'] = (value, envelope) => {
  const source = Array.isArray(value) ? value : envelope?.tracks
  if (!Array.isArray(source)) return null
  const tracks: { item: ConnectorItem; clips: Clip[] }[] = []
  let end = 0
  for (const raw of source) {
    const track = asRecord(raw)
    const title = asString(track?.name)
    if (!track || !title || hasError(track)) return null
    const parts = clips(track.clips)
    if (!parts) return null
    for (const part of parts) end = Math.max(end, part.start + part.duration)
    tracks.push({
      item: {
        kind: 'track', title, href: null, metadata: meta({
          status: typeof track.muted === 'boolean' ? track.muted ? '음소거' : '음소거 해제' : undefined,
          instrument: track.instrument, clips: String(parts.length),
        }),
      },
      clips: parts,
    })
  }
  return { kind: 'list', items: tracks.map(({ item, clips }) => ({
    ...item, preview: end > 0 ? { kind: 'timeline', end, clips } : undefined,
  })) }
}

function swatch(fill: unknown): string | null {
  const paint = asRecord(fill)
  if (paint?.type !== 'SOLID' || paint.visible === false) return null
  const color = asRecord(paint.color)
  const channels = [color?.r, color?.g, color?.b, paint.opacity ?? 1]
  let hex = '#'
  for (const channel of channels) {
    if (typeof channel !== 'number' || !(channel >= 0 && channel <= 1)) return null
    hex += Math.round(channel * 255).toString(16).padStart(2, '0')
  }
  return hex.endsWith('ff') ? hex.slice(0, 7) : hex
}

function bounds(row: Row | null): DesignBounds | undefined {
  const rect = asRecord(row?.absoluteBoundingBox)
  if (!rect) return
  const { x, y, width, height } = rect
  if (typeof x !== 'number' || typeof y !== 'number' || typeof width !== 'number' || typeof height !== 'number'
    || width <= 0 || height <= 0 || ![x, y, width, height].every(Number.isFinite)) return
  return { x, y, width, height }
}

// A diagram of directly contained, solid layers. No image URLs, SVG source,
// text, effects or inferred pixels are taken from a connected file.
function designLayout(frame: Row): DesignLayout | undefined {
  const box = bounds(frame)
  if (!box || !Array.isArray(frame.children)) return
  const layers = frame.children.flatMap(raw => {
    const child = asRecord(raw)
    const part = bounds(child)
    if (!child || !part || child.visible === false || child.opacity === 0 || !Array.isArray(child.fills)) return []
    const opacity = child.opacity ?? 1
    if (typeof opacity !== 'number' || !(opacity > 0 && opacity <= 1)) return []
    const fill = child.fills.map(swatch).find(color => color !== null)
    const x = part.x - box.x, y = part.y - box.y
    if (!fill || !Number.isFinite(x) || !Number.isFinite(y)) return []
    return [{ ...part, x, y, fill, opacity }]
  })
  return layers.length ? { width: box.width, height: box.height, layers } : undefined
}

function design(row: Row): ConnectorItem | null {
  const title = asString(row.name)
  if (!title || !asString(row.id) || !asString(row.type)) return null
  const rect = asRecord(row.absoluteBoundingBox)
  const colors = Array.isArray(row.fills) ? [...new Set(row.fills.map(swatch).filter((c): c is string => c !== null))] : []
  const layout = designLayout(row)
  const size = Number.isFinite(rect?.width) && Number.isFinite(rect?.height)
    ? `${rect?.width} × ${rect?.height}` : undefined
  return {
    kind: 'design', title, href: serviceLink(row.url, 'www.figma.com', 'figma.com'),
    metadata: meta({ type: row.type, screen: size }), excerpt: asString(row.description),
    preview: colors.length || layout ? { kind: 'swatches', colors, layout } : undefined,
  }
}

const frames: Template['decode'] = (value, envelope) => {
  const root = asRecord(envelope?.document)
  if (!root) {
    const nodes = asRecord(envelope?.nodes)
    if (!nodes) return list(envelope?.nodes ?? value, design)
    const frames: Row[] = []
    for (const [id, raw] of Object.entries(nodes)) {
      const node = asRecord(raw)
      const frame = asRecord(node?.document)
      if (!frame || frame.id !== id || hasError(node)) return null
      frames.push(frame)
    }
    return list(frames, design)
  }
  if (hasError(root)) return null
  if (root.type !== 'DOCUMENT' && root.type !== 'CANVAS' && asString(root.id)) return list([root], design)
  if (!Array.isArray(root.children)) return null
  const frames: unknown[] = []
  for (const raw of root.children) {
    const node = asRecord(raw)
    if (!node || hasError(node)) return null
    if (node.type === 'CANVAS' && Array.isArray(node.children)) {
      for (const frame of node.children) frames.push(frame)
    } else frames.push(node)
  }
  return list(frames, design)
}

export const studioTemplates: Registration[] = [
  ...operations('spotify', ['search', 'search_tracks', 'get_playlist_tracks', 'get_tracks'], '곡',
    (value, env) => list(asRecord(env?.tracks)?.items ?? env?.tracks ?? env?.items ?? value, spotify)),
  ...operations('spotify', ['get_track'], '곡 상세', single(spotify)),
  ...operations('applemusic', ['search', 'search_songs', 'get_songs'], '곡',
    (value, env) => list(asRecord(asRecord(env?.results)?.songs)?.data ?? env?.data ?? value, appleMusic)),
  ...operations('youtube', ['search', 'list_videos', 'search_videos'], '동영상', collection('items', video)),
  ...operations('daw', ['list_tracks', 'get_project', 'get_tracks'], '트랙', tracks),
  ...operations('figma', ['get_file', 'get_nodes', 'get_metadata'], '디자인', frames),
  ...operations('figma', ['get_node'], '레이어', single(design)),
]
