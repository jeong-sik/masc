import { asRecord, asString } from '../../lib/json-coerce'
import { languageTagOfPath } from '../../components/common/source-payload'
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
  readonly mime: string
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
  return operations(...args).map(([name, template]) => [name, { ...template, embeddedText: true }])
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

function driveFile(revision: boolean): Template['decode'] {
  return (_, row, input) => {
    if (!row || row.b64_string != null || row.file_uri != null || typeof row.content !== 'string'
      || !row.content.trim() || row.content === '[REDACTED]' || row.is_empty === true || row.truncated === true) return null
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
    const doc = textPage(title, row.content, mime ?? '', true)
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
