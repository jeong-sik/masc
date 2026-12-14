import { asRecord, asString } from '../../lib/json-coerce'
import { languageTagOfPath } from '../../components/common/source-payload'
import { userAudience } from './connector-media'
import { recordedChanges } from './connector-changes'
import {
  operations, serviceLink, type DocumentPage, type Presentation, type Registration, type Row, type Template,
} from './connector-model'

const languages = new Map([
  ['text/x-rust', 'rust'], ['text/x-python', 'python'], ['text/x-ocaml', 'ocaml'], ['text/x-go', 'go'],
  ['text/x-c', 'c'], ['text/x-c++', 'cpp'], ['text/x-java-source', 'java'], ['text/x-sql', 'sql'],
  ['text/javascript', 'javascript'], ['application/javascript', 'javascript'], ['text/typescript', 'typescript'],
  ['text/css', 'css'], ['text/x-patch', 'diff'], ['text/x-diff', 'diff'],
])

export interface EmbeddedText {
  readonly text: string
  readonly title?: string
  readonly mime: string | undefined
}

export function textPage(title: string, text: string, mime: string, byName = false): DocumentPage | undefined {
  const type = mime.split(';', 1)[0]!.trim().toLowerCase()
  const extension = byName && (!type || type === 'text/plain') ? languageTagOfPath(title) : null
  const language = languages.get(type) ?? extension
  if (type === 'text/markdown' || type === 'text/x-markdown' || language === 'md' || language === 'markdown') {
    return { title, text, format: 'markdown' }
  }
  if (language === 'diff' || language === 'patch') {
    return recordedChanges({ diff: text }) ? { title, text, format: 'code', language: 'diff' } : undefined
  }
  if (language) return { title, text, format: 'code', language }
  if (type === 'text/plain' || type === 'application/vnd.google-apps.document') return { title, text }
  return undefined
}

export function embeddedDocument(resources: readonly EmbeddedText[]): Presentation | null {
  const pages: DocumentPage[] = []
  for (const resource of resources) {
    // Dropping a text resource would misnumber the following pages.
    if (!resource.mime) return null
    const item = textPage(resource.title ?? `문서 ${pages.length + 1}`, resource.text, resource.mime)
    if (!item) return null
    pages.push(item)
  }
  const first = pages[0]
  if (!first) return null
  if (pages.length === 1 && first.language === 'diff') {
    return recordedChanges({ title: first.title, diff: first.text })
  }
  return {
    kind: 'document', layout: 'document', pages, href: null,
    title: pages.length === 1 ? first.title : `첨부 문서 ${pages.length}개`,
  }
}

// Only file readers opt in. An embedded patch cannot nominate GitHub,
// and a URI on a resource is never a request to open it.
export function textReaders(...args: Parameters<typeof operations>): Registration[] {
  return operations(...args).map(([name, template]) => [
    name, { ...template, documentSource: template.service === 'googledrive' ? 'drive' : 'embedded' },
  ])
}

function driveLink(row: Row, id: string) {
  let first: string | null = null
  for (const raw of [row.display_url, row.url]) {
    if (raw == null || raw === '') continue
    const href = serviceLink(raw, 'drive.google.com', 'docs.google.com')
    if (!href) return null
    const url = new URL(href)
    const target = /^\/(?:file|document|spreadsheets|presentation)\/(?:u\/\d+\/)?d\/([\w-]+)(?:\/|$)/.exec(url.pathname)?.[1]
    const ids = url.searchParams.getAll('id')
    if (ids.some(value => value !== id) || (target ? target !== id : url.pathname !== '/open' || ids.length !== 1)) return null
    first ??= href
  }
  return first
}

// Drive fetch has its own content string and structuredContent object.
// Recognize only declared fields here so SDK metadata, audience restrictions
// and conflicting projections cannot be mistaken for this provider payload.
const fetchStrings = new Set([
  'id', 'title', 'display_title', 'display_url', 'content', 'url', 'created_time',
  'modified_time', 'drive_id', 'file_ext', 'file_name', 'mime_type',
])

export function driveFetchProjection(row: Row): boolean {
  const structured = asRecord(row.structuredContent)
  const id = asString(row.id)
  if (!structured || Object.keys(structured).length || !id || typeof row.content !== 'string'
    || !asString(row.title) || !asString(row.display_title) || !asString(row.display_url) || !driveLink(row, id)) return false
  return Object.entries(row).every(([key, value]) => {
    switch (key) {
      case 'structuredContent': return true
      case 'file_uri': case 'b64_string': return value === null
      case 'is_empty': return value === null || value === false
      case 'file_size_bytes': return value === null || (typeof value === 'number' && Number.isSafeInteger(value) && value >= 0)
      case 'parent_ids': return value === null || (Array.isArray(value) && value.every(id => typeof id === 'string'))
      default: return fetchStrings.has(key) && (value === null || typeof value === 'string')
    }
  })
}

const revisionFields = new Set([
  'fileId', 'revisionId', 'title', 'content', 'mimeType', 'lastModifyingUser', 'revisionModifiedTime', 'url',
])

function driveFile(revision: boolean): Template['decode'] {
  return (_, row, input) => {
    if (!row || row.b64_string != null || row.file_uri != null || typeof row.content !== 'string'
      || !row.content.trim() || row.content === '[REDACTED]' || row.is_empty === true || row.truncated === true) return null
    if (userAudience(row) !== 'show' || row.content.includes('\0')
      || (row.mime_type != null && row.mimeType != null)
      || ((row.mimeType ?? row.mime_type) != null && !asString(row.mimeType ?? row.mime_type))) return null
    if (Object.hasOwn(row, 'structuredContent') && (revision || !driveFetchProjection(row))) return null
    const id = asString(revision ? row.fileId : row.id)
    const title = asString(row.display_title) ?? asString(row.title) ?? asString(row.file_name)
    const mime = asString(row.mime_type ?? row.mimeType)
    if (!title || !id || (revision && !asString(row.revisionId))) return null
    let args = asRecord(input)
    if (typeof input === 'string') {
      try { args = asRecord(JSON.parse(input)) } catch { /* No supplied file coordinates. */ }
    }
    const requested = revision ? [args?.file_id, args?.fileId] : [args?.id, args?.url]
    if (requested.some(value => value != null && value !== id && !driveLink({ url: value }, id))
      || (revision && [args?.revision_id, args?.revisionId].some(value => value != null && value !== row.revisionId))) return null
    if (args?.download_raw_file === true) return null
    if (revision && (row.url != null || row.display_url != null) && !driveLink(row, id)) return null
    // The revision reader promises text even when Google omits MIME.
    // Leave unknown file extensions to the existing source-language check.
    const plainRevision = revision && !mime && (!title.includes('.') || /\.(?:txt|text|log)$/i.test(title))
      && Object.keys(row).every(key => revisionFields.has(key))
    const doc = textPage(title, row.content, mime ?? (plainRevision ? 'text/plain' : ''), true)
    if (!doc) return null
    return {
      kind: 'document', layout: 'document', title, pages: [doc],
      // A link to today's file is not a link to an earlier revision.
      href: revision ? null : driveLink(row, id),
    }
  }
}

export const driveTextTemplates: Registration[] = [
  ...textReaders('googledrive', ['fetch'], '파일 읽기', driveFile(false)),
  ...textReaders('googledrive', ['fetch_file_revision'], '수정본 읽기', driveFile(true)),
]
