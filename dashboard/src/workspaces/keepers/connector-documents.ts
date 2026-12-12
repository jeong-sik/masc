import { asRecord, asString } from '../../lib/json-coerce'
import {
  collection, date, hasError, meta, operations, serviceLink, single,
  type ConnectorItem, type DocumentPage, type DocumentResult, type Registration, type Row, type Service,
} from './connector-model'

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

function textRuns(raw: unknown) {
  if (!Array.isArray(raw)) return ''
  return raw.map(element => asString(asRecord(asRecord(element)?.textRun)?.content, '')).join('')
}

function documentText(body: unknown): string | undefined {
  const content = asRecord(body)?.content
  if (!Array.isArray(content)) return undefined
  return asString(content.map(item => textRuns(asRecord(asRecord(item)?.paragraph)?.elements)).join(''))
}

function slideText(page: Row): string | undefined {
  if (!Array.isArray(page.pageElements)) return undefined
  return asString(page.pageElements.map(raw => {
    const shape = asRecord(asRecord(raw)?.shape)
    return textRuns(asRecord(shape?.text)?.textElements).trim()
  }).filter(Boolean).join('\n'))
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
    for (const raw of entries) {
      const page = asRecord(raw)
      if (!page || hasError(page)) return null
      const text = asString(page.text) ?? (slides ? slideText(page)
        : documentText(asRecord(page.documentTab)?.body ?? page.body))
      const heading = asString(page.title) ?? asString(page.heading)
      if (!text && !heading && !Array.isArray(page.pageElements)) return null
      pages.push({ title: heading ?? `${slides ? '슬라이드' : '페이지'} ${pages.length + 1}`, text: text ?? '' })
    }
  } else if (!slides && entries === undefined) {
    const text = asString(doc.text) ?? documentText(doc.body)
    if (text) pages.push({ title, text })
  }
  if (!pages.length) return null
  return { kind: 'document', layout: slides ? 'slides' : 'document', title, pages, href: documentLink(service, doc) }
}

function reader(service: Service, names: string[], title: string) {
  return operations(service, names, title, (_, envelope) => readDocument(service, envelope))
}

export const documentTemplates: Registration[] = [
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
