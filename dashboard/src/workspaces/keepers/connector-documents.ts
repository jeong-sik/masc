import { resultImage } from './connector-media'
import { textPage, textReaders } from './connector-text-documents'
import { asRecord, asString } from '../../lib/json-coerce'
import {
  collection,
  date,
  hasError,
  markdownBody,
  meta,
  operations,
  recordedArgs,
  serviceLink,
  single,
  type ConnectorItem,
  type DocumentPage,
  type DocumentResult,
  type Registration,
  type Row,
  type Service,
  type Template,
} from './connector-model'
import { isCount } from '../../lib/type-guards'

function storedFile(service: 'dropbox' | 'microsoft' | 'icloud') {
  return (row: Row): ConnectorItem | null => {
    const title = asString(row.name)
    if (!title || !asString(row.id) || row['.tag'] === 'deleted') return null
    const folder = row['.tag'] === 'folder' || asRecord(row.folder) || row.isFolder === true
    const href = service === 'dropbox' ? serviceLink(row.url, 'www.dropbox.com')
      : service === 'microsoft' ? serviceLink(row.webUrl, 'onedrive.live.com', '.sharepoint.com')
        : serviceLink(row.url, 'www.icloud.com')
    return {
      kind: folder ? 'folder' : 'file', title, href,
      metadata: meta({
        type: folder ? '폴더' : asRecord(row.file)?.mimeType ?? row.mimeType ?? '파일',
        updated: date(row.server_modified ?? row.lastModifiedDateTime ?? row.modifiedTime),
        size: typeof row.size === 'number' && Number.isSafeInteger(row.size) && row.size >= 0
          ? `${row.size.toLocaleString()} B` : undefined,
      }),
      excerpt: asString(row.path_display) ?? asString(row.description),
    }
  }
}

// Follow only the text-bearing fields of Docs and Slides. Use a stack so
// nested groups, tabs and tables do not consume the JavaScript call stack.
function pushAll(stack: unknown[], children: unknown) {
  if (!Array.isArray(children)) return false
  for (let i = children.length - 1; i >= 0; i--) stack.push(children[i])
  return true
}

function pageText(elements: unknown, slides: boolean): string | null {
  const pending: unknown[] = []
  if (!pushAll(pending, elements)) return null
  const lines: string[] = []
  while (pending.length) {
    const node = asRecord(pending.pop())
    if (!node || hasError(node)) return null
    const table = asRecord(node.table)
    if (table) {
      if (!pushAll(pending, table.tableRows)) return null
    } else if (node.tableCells !== undefined) {
      if (!pushAll(pending, node.tableCells)) return null
    } else if (slides && node.elementGroup !== undefined) {
      if (!pushAll(pending, asRecord(node.elementGroup)?.children)) return null
    } else if (!slides && (node.content !== undefined || node.tableOfContents !== undefined)) {
      if (!pushAll(pending, node.content ?? asRecord(node.tableOfContents)?.content)) return null
    } else {
      const block = slides ? asRecord(asRecord(node.shape)?.text ?? node.text) : asRecord(node.paragraph)
      if (!block) {
        const alt = slides && node.image && (asString(node.description) ?? asString(node.title))
        if (typeof alt === 'string') lines.push('이미지 · ' + alt)
        continue
      }
      const elements = slides ? block.textElements : block.elements
      if (!Array.isArray(elements)) return null
      const parts: string[] = []
      for (const element of elements) {
        const run = asRecord(element)
        if (!run || hasError(run)) return null
        if (run.textRun !== undefined) {
          const content = asRecord(run.textRun)?.content
          if (typeof content !== 'string') return null
          parts.push(content)
        }
      }
      if (parts.length) lines.push(parts.join('').trimEnd())
    }
  }
  return lines.join('\n').trim()
}

function documentLink(service: Service, doc: Row) {
  if (service === 'googledocs' || service === 'googleslides') {
    const slides = service === 'googleslides'
    const id = asString(slides ? doc.presentationId : doc.documentId)
    return id && /^[\w-]+$/.test(id)
      ? `https://docs.google.com/${slides ? 'presentation' : 'document'}/d/${id}/edit`
      : serviceLink(doc.url, 'docs.google.com')
  }
  return null
}

function formatted(title: string, doc: Row) {
  const markdown = markdownBody(doc.markdown)
  if (markdown) return { title, text: markdown, format: 'markdown' as const }
  const mime = asString(doc.mimeType ?? doc.mime_type)
  const text = markdownBody(doc.text)
  if (mime && text) return textPage(title, text, mime)
  return undefined
}

function readDocument(service: Service, envelope: Row | null): DocumentResult | null {
  // Google MCP wraps the JSON representation in content. Other readers
  // may supply extracted pages directly. Never interpret HTML or file paths.
  const doc = asRecord(envelope?.content) ?? envelope
  if (!doc || hasError(doc)) return null
  const slides = service === 'googleslides' || service === 'ppt'
  const title = asString(doc.title) ?? asString(doc.name)
  if (!title) return null
  const entries = slides ? doc.slides : doc.tabs ?? doc.pages
  const pages: DocumentPage[] = []
  if (Array.isArray(entries)) {
    const pending: unknown[] = []
    pushAll(pending, entries)
    while (pending.length) {
      const page = asRecord(pending.pop())
      if (!page || hasError(page)) return null
      if (!slides && page.childTabs !== undefined && !pushAll(pending, page.childTabs)) return null
      const body = asRecord(asRecord(page.documentTab)?.body ?? page.body)
      const elements = slides ? page.pageElements : body?.content
      const heading = asString(page.title) ?? asString(page.heading)
      const label = heading ?? `${slides ? '슬라이드' : '페이지'} ${pages.length + 1}`
      const rich = !slides && elements === undefined ? formatted(label, page) : undefined
      if (rich) { pages.push(rich); continue }
      const text = elements === undefined ? asString(page.text) : pageText(elements, slides)
      if (text === null || (!text && !heading && !Array.isArray(page.pageElements))) return null
      pages.push({ title: label, text: text ?? '' })
    }
  } else if (!slides && entries === undefined) {
    const rich = formatted(title, doc)
    if (rich) pages.push(rich)
    else {
      const text = asString(doc.text) ?? pageText(asRecord(doc.body)?.content, false)
      if (text) pages.push({ title, text })
    }
  }
  if (!pages.length) return null
  return { kind: 'document', layout: slides ? 'slides' : 'document', title, pages, href: documentLink(service, doc) }
}

function reader(service: Service, names: string[], title: string) {
  const read = service === 'docs' || service === 'googledocs' ? textReaders : operations
  return read(service, names, title, (_, envelope) => readDocument(service, envelope))
}

const slidePage: Template['decode'] = (_, envelope, input) => {
  const page = asRecord(envelope?.content) ?? envelope
  if (!page || !Array.isArray(page.pageElements)) return null
  const args = recordedArgs(input)
  const target = asString(args?.pageId)
  const id = asString(page.objectId)
  if (target && id && target !== id) return null
  const text = pageText(page.pageElements, true)
  if (text === null || hasError(page)) return null
  const title = asString(page.title) ?? '슬라이드'
  const deck = asString(args?.presentationId)
  if (deck && [envelope?.presentationId, page.presentationId].some(value => value != null && value !== deck)) return null
  const href = deck && id && target === id && /^[\w-]+$/.test(deck) && /^[\w-]+$/.test(id)
    ? 'https://docs.google.com/presentation/d/' + deck + '/edit#slide=id.' + id : null
  return { kind: 'document', layout: 'slides', title, href, pages: [{ title, text }] }
}

function slideThumbnail(row: Row): ConnectorItem | null {
  const thumbnail = resultImage(row.contentUrl, '.googleusercontent.com')
  if (!thumbnail || !isCount(row.widthPx) || !isCount(row.heightPx) || !row.widthPx || !row.heightPx) return null
  return { kind: 'file', title: '슬라이드 미리보기', href: null, files: [{ name: '슬라이드', thumbnail }],
    metadata: meta({ screen: row.widthPx + ' × ' + row.heightPx }) }
}

export const documentTemplates: Registration[] = [
  ...operations('googleslides', ['read_slide_page'], '슬라이드', slidePage),
  ...operations('googleslides', ['read_slide_page_thumbnail'], '미리보기', single(slideThumbnail)),
  ...operations('dropbox', ['list_folder', 'list_folder_continue'], '폴더', collection('entries', storedFile('dropbox'))),
  ...operations('dropbox', ['get_metadata'], '파일 정보', single(storedFile('dropbox'))),
  ...operations('microsoft', ['list_files', 'list_drive_items', 'list_children'], 'OneDrive', collection('value', storedFile('microsoft'))),
  ...operations('icloud', ['list_files', 'list_folder'], '파일', collection('files', storedFile('icloud'))),
  ...reader('googledocs', ['read_doc', 'get_document'], '문서'),
  ...reader('googleslides', ['read_presentation', 'get_presentation'], '프레젠테이션'),
  ...reader('ppt', ['read_presentation', 'read_slides'], '슬라이드'),
  ...reader('hwp', ['read_document', 'read_pages'], '문서'),
  ...reader('docs', ['read_document', 'read_pages'], '문서'),
]
