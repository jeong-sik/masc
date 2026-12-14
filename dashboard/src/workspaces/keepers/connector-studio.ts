import { designContext, figmaContext, figmaMetadata, outline } from './connector-figma'
import { asRecord, asString } from '../../lib/json-coerce'
import { recordingTemplates } from './connector-recordings'
import {
  hasError, list, meta, operations, recordedArgs, serviceLink, single,
  type Clip, type ConnectorItem, type DesignBounds, type DesignLayout, type Registration, type Row, type Template,
} from './connector-model'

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
function designLayout(frame: Row, fileKey?: string): DesignLayout | undefined {
  const box = bounds(frame)
  if (!box || !Array.isArray(frame.children)) return
  const layers = frame.children.flatMap((raw, index) => {
    const child = asRecord(raw)
    const part = bounds(child)
    if (!child || hasError(child) || !part || child.visible === false || child.opacity === 0 || !Array.isArray(child.fills)) return []
    const opacity = child.opacity ?? 1
    if (typeof opacity !== 'number' || !(opacity > 0 && opacity <= 1)) return []
    const fill = child.fills.map(swatch).find(color => color !== null)
    const x = part.x - box.x, y = part.y - box.y
    if (!fill || !Number.isFinite(x) || !Number.isFinite(y)) return []
    const label = asString(child.name) ?? asString(child.type)
    // Figma IDs are file-local. Also compare the source slot and geometry
    // so a replaced or moved layer cannot inherit an earlier selection.
    const key = JSON.stringify([fileKey, frame.id, asString(frame.url), frame.name, index,
      asString(child.id) ?? [label, asString(child.type), fill, opacity], x, y, part.width, part.height])
    return [{ ...part, key, x, y, fill, opacity, label }]
  })
  return layers.length ? { width: box.width, height: box.height, layers } : undefined
}

function design(row: Row, fileKey?: string): ConnectorItem | null {
  const title = asString(row.name)
  if (!title || !asString(row.id) || !asString(row.type)) return null
  const rect = asRecord(row.absoluteBoundingBox)
  const colors = Array.isArray(row.fills) ? [...new Set(row.fills.map(swatch).filter((c): c is string => c !== null))] : []
  const layout = designLayout(row, fileKey)
  const style = row.type === 'TEXT' ? asRecord(row.style) : null
  const font = !hasError(style) && asString(style?.fontFamily)
  const fontSize = typeof style?.fontSize === 'number' && Number.isFinite(style.fontSize) && style.fontSize > 0
    ? ' · ' + style.fontSize + 'px' : ''
  const direction = row.layoutMode === 'HORIZONTAL' ? '가로' : row.layoutMode === 'VERTICAL' ? '세로'
    : row.layoutMode === 'GRID' ? '그리드' : undefined
  const gap = row.layoutMode === 'GRID' ? '' : row.primaryAxisAlignItems === 'SPACE_BETWEEN' ? ' · 자동 간격'
    : typeof row.itemSpacing === 'number' && Number.isFinite(row.itemSpacing) ? ' · 간격 ' + row.itemSpacing + 'px' : ''
  const size = typeof rect?.width === 'number' && Number.isFinite(rect.width) && rect.width >= 0
    && typeof rect.height === 'number' && Number.isFinite(rect.height) && rect.height >= 0
    ? `${rect?.width} × ${rect?.height}` : undefined
  return {
    kind: 'design', title, href: serviceLink(row.url, 'www.figma.com', 'figma.com'),
    metadata: meta({
      type: row.type, screen: size, font: font ? font + fontSize : undefined, layout: direction && direction + gap,
    }),
    excerpt: asString(row.description),
    preview: colors.length || layout ? { kind: 'swatches', colors, layout } : undefined,
  }
}

function frameDecoder(input: unknown, envelope: Row | null) {
  const args = recordedArgs(input)
  const key = asString(args?.fileKey ?? args?.file_key ?? envelope?.fileKey ?? envelope?.file_key ?? envelope?.key)
  return (row: Row) => design(row, key)
}

const frames: Template['decode'] = (value, envelope, input) => {
  const decode = frameDecoder(input, envelope)
  if (envelope?.xml != null) {
    if (envelope.document != null || envelope.nodes != null) return null
    return outline(envelope, input, decode)
  }
  const root = asRecord(envelope?.document)
  if (!root) {
    const nodes = asRecord(envelope?.nodes)
    if (!nodes) return list(envelope?.nodes ?? value, decode)
    const frames: Row[] = []
    for (const [id, raw] of Object.entries(nodes)) {
      const node = asRecord(raw)
      const frame = asRecord(node?.document)
      if (!frame || frame.id !== id || hasError(node)) return null
      frames.push(frame)
    }
    return list(frames, decode)
  }
  if (hasError(root)) return null
  if (root.type !== 'DOCUMENT' && root.type !== 'CANVAS' && asString(root.id)) return list([root], decode)
  if (!Array.isArray(root.children)) return null
  const frames: unknown[] = []
  for (const raw of root.children) {
    const node = asRecord(raw)
    if (!node || hasError(node)) return null
    if (node.type === 'CANVAS' && Array.isArray(node.children)) {
      for (const frame of node.children) frames.push(frame)
    } else frames.push(node)
  }
  return list(frames, decode)
}

export const studioTemplates: Registration[] = [
  ...recordingTemplates,
  ...operations('daw', ['list_tracks', 'get_project', 'get_tracks'], '트랙', tracks),
  ...operations('figma', ['get_file', 'get_nodes'], '디자인', frames),
  ['figma_get_metadata', { service: 'figma', operation: '레이어 구조', visibleText: figmaMetadata, decode: frames }],
  ['figma_get_design_context', { service: 'figma', operation: '디자인 코드', visibleText: figmaContext, decode: designContext }],
  ...operations('figma', ['get_node'], '레이어', (value, row, input) => single(frameDecoder(input, row))(value, row)),
]
