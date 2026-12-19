import { asRecord, asString } from '../../lib/json-coerce'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { list, recordedArgs, type DocumentPage, type ItemDecoder, type Row, type Template } from './connector-model'

// Figma may end a layer answer with a note for the model, such as to call
// get_design_context next. Prose after the answer is that note; a blank
// block, or one that holds XML or JSON, is another document and leaves the
// blocks unread.
const modelNote = (block: string) => /^\s*[^\s<{[]/.test(block) && !/^\s*</m.test(block)

function withoutModelNotes(blocks: readonly string[]) {
  let end = blocks.length
  while (end > 1 && modelNote(blocks[end - 1]!)) end--
  return blocks.slice(0, end)
}

export function figmaMetadata(answer: readonly string[]) {
  const blocks = withoutModelNotes(answer)
  const raw = blocks.join('\n').trim()
  if (raw.startsWith('<')) return blocks.length === 1 ? { xml: raw } : undefined
  if (!raw.startsWith('Currently selected nodes:')) return
  const start = raw.indexOf('\n<')
  if (start < 0) return
  return { xml: raw.slice(start + 1), selection: raw.slice(0, start) }
}

export function figmaContext(blocks: readonly string[]) {
  const [code, ...extra] = blocks
  if (!code || blocks.some(text => !text.trim() || isSecretJsonValue(text))) return
  if (/^\s*[\[{]/.test(code)) return
  const notes = []
  let assets: string[] | undefined
  for (const note of extra) {
    if (!/^\s*[\[{]/.test(note)) { notes.push(note); continue }
    try {
      const map = asRecord(JSON.parse(note))
      if (assets || !map || !Object.values(map).every(value => typeof value === 'string' && /^https:\/\//.test(value))) return
      // Display filenames only. Download URLs may expire or be signed.
      assets = Object.keys(map).filter(key => !isSecretJsonValue(key))
    } catch { return }
  }
  return { code, notes, assets }
}

function sameFile(row: Row, args: Row | null) {
  const keys = [row.fileKey, row.file_key, args?.fileKey, args?.file_key].filter(key => key != null)
  return keys.every(key => key === keys[0] && !!asString(key))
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
  if (!sameFile(row, args)) return null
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
  const layers = list(rows, (entry, envelope, index) => {
    const item = decode(entry, envelope, index)
    return item && { ...item, metadata: { ...item.metadata, parent: asString(entry.parent) } }
  })
  return layers && { ...layers, note: asString(row.selection) }
}

export const designContext: Template['decode'] = (_, row, input, images) => {
  if (!row) return images?.length ? { kind: 'images', images } : null
  const code = row.code
  const notes = row.notes ?? []
  if (typeof code !== 'string' || !code.trim() || code === '[REDACTED]' || code.includes('\0') || !Array.isArray(notes)) return null
  const args = recordedArgs(input)
  const id = nodeId(args?.nodeId)
  if (!sameFile(row, args)
    || (row.nodeId != null && id && nodeId(row.nodeId) !== id)) return null
  const title = asString(row.name) ?? (id ? '디자인 ' + id : '디자인 코드')
  const language = asString(row.language)
  const pages: DocumentPage[] = [{ title, text: code, format: 'code',
    language: language && /^[a-z0-9#+-]+$/i.test(language) ? language : 'tsx' }]
  const assets = row.assets
  if (Array.isArray(assets) && assets.length && assets.every(name => typeof name === 'string')) {
    pages.push({ title: '에셋 목록', text: assets.join('\n') })
  }
  for (const note of notes) {
    if (typeof note !== 'string' || !note.trim()) return null
    pages.push({ title: '참고 ' + pages.length, text: note })
  }
  return { kind: 'document', layout: 'document', title, pages, href: id ? link(args, id) ?? null : null }
}
