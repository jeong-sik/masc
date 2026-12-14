import { asString } from '../../lib/json-coerce'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { list, recordedArgs, type DocumentPage, type ItemDecoder, type Row, type Template } from './connector-model'

export function figmaMetadata(blocks: readonly string[]) {
  const xml = blocks[0]?.trim()
  return blocks.length === 1 && xml?.startsWith('<') ? { xml } : undefined
}

export function figmaContext(blocks: readonly string[]) {
  if (!blocks.length || blocks.some(text => !text.trim() || isSecretJsonValue(text))) return
  // Structured code is already decoded as a JSON object by the MCP reader.
  if (blocks.length === 1 && /^\s*[[{]/.test(blocks[0]!)) return
  return { code: blocks[0], notes: blocks.slice(1) }
}

const layerTypes = new Set(['document', 'page', 'canvas', 'section', 'frame', 'group', 'component',
  'component-set', 'instance', 'text', 'rectangle', 'ellipse', 'vector', 'line', 'polygon', 'star',
  'boolean-operation', 'slice', 'sticky', 'shape-with-text', 'connector'])

function nodeId(value: unknown) {
  const id = asString(value)
  return id && /^\d+[:-]\d+$/.test(id) ? id.replace('-', ':') : undefined
}

function link(args: Row | null, id: string) {
  const file = asString(args?.fileKey)
  const node = nodeId(id)
  return file && /^[\w-]+$/.test(file) && !isSecretJsonValue(file) && node
    ? 'https://www.figma.com/design/' + file + '?node-id=' + node.replace(':', '-') : undefined
}

// XML metadata describes a hierarchy, not pixels or rendered HTML. Read
// attributes into ordinary rows and never attach any parsed node to the DOM.
export function outline(row: Row, input: unknown, decode: ItemDecoder) {
  const xml = asString(row.xml)
  if (!xml || /<!|<\?|xmlns\s*=/.test(xml) || typeof DOMParser === 'undefined') return null
  const doc = new DOMParser().parseFromString(xml, 'application/xml')
  const root = doc.documentElement
  if (!root || doc.querySelector('parsererror')) return null
  const args = recordedArgs(input)
  const requested = nodeId(args?.nodeId)
  if (args?.nodeId != null && (!requested || nodeId(root.getAttribute('id')) !== requested)) return null
  const queue: Array<{ node: Element; parent?: string }> = [{ node: root }]
  const rows = []
  while (queue.length) {
    const { node, parent } = queue.pop()!
    const type = node.localName.toLowerCase().replaceAll('_', '-')
    const name = asString(node.getAttribute('name'))
    const id = asString(node.getAttribute('id'))
    if (!layerTypes.has(type) || !id || !name || isSecretJsonValue(name) || isSecretJsonValue(id)) return null
    const size = (key: string) => {
      const value = asString(node.getAttribute(key))
      return value && /^-?\d+(?:\.\d+)?$/.test(value) ? Number(value) : undefined
    }
    rows.push({ name, id, type: type.toUpperCase(), url: link(args, id), parent,
      absoluteBoundingBox: { width: size('width'), height: size('height') } })
    for (let i = node.children.length - 1; i >= 0; i--) queue.push({ node: node.children[i]!, parent: name })
  }
  return list(rows, (entry, envelope, index) => {
    const item = decode(entry, envelope, index)
    return item && { ...item, metadata: { ...item.metadata, parent: asString(entry.parent) } }
  })
}

export const designContext: Template['decode'] = (_, row, input, images) => {
  if (!row) return images?.length ? { kind: 'images', images } : null
  const code = row.code
  const notes = row.notes ?? []
  if (typeof code !== 'string' || !code.trim() || code === '[REDACTED]' || code.includes('\0') || !Array.isArray(notes)) return null
  const args = recordedArgs(input)
  const id = nodeId(args?.nodeId)
  if ((row.fileKey != null && args?.fileKey != null && row.fileKey !== args.fileKey)
    || (row.nodeId != null && id && nodeId(row.nodeId) !== id)) return null
  const title = asString(row.name) ?? (id ? '디자인 ' + id : '디자인 코드')
  const language = asString(row.language)
  const pages: DocumentPage[] = [{ title, text: code, format: 'code',
    language: language && /^[a-z0-9#+-]+$/i.test(language) ? language : 'tsx' }]
  for (const note of notes) {
    if (typeof note !== 'string' || !note.trim()) return null
    pages.push({ title: '참고 ' + pages.length, text: note })
  }
  return { kind: 'document', layout: 'document', title, pages, href: id ? link(args, id) ?? null : null }
}
