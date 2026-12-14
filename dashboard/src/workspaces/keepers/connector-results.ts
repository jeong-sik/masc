import { pageInfo } from './connector-pagination'
import { githubTemplates } from './connector-github'
import { redactJsonValue } from '../../components/primitives/structured-payload'
import { asRecord, asString } from '../../lib/json-coerce'
import { publicToolOutput } from './connector-mcp'
import { atlassianTemplates } from './connector-atlassian'
import {
  collection, date, hasError, isSheetCell, meta, nonnegativeInt, operations, recordedArgs, serviceLink, single,
  type ConnectorItem, type ConnectorPerson, type ConnectorResult, type Row, type SheetResult, type Template,
} from './connector-model'
import { mediaTemplates, resultImage } from './connector-media'
import { studioTemplates } from './connector-studio'
import { githubDiffText } from './connector-changes'
import { repositoryTemplates } from './connector-repository'
import { developmentTemplates } from './connector-development'
import { operationsTemplates } from './connector-operations'
import { metricTemplates } from './connector-metrics'
import { driveFetchProjection, driveTextTemplates, embeddedDocument } from './connector-text-documents'
import { documentTemplates } from './connector-documents'
import { workspaceTemplates } from './connector-workspace'

export type { ConnectorResult } from './connector-model'

const templates = new Map<string, Template>([
  ...operations('googlesheets', ['get_values'], '범위 조회', sheet),
  ...atlassianTemplates,
  ...githubTemplates,
  ...operations('googledrive', ['search_files', 'list_recent_files'], '파일 검색', collection('files', driveFile)),
  ...operations('googledrive', ['get_file_metadata'], '파일 정보', single(driveFile)),
  ...workspaceTemplates,
  ...documentTemplates,
  ...driveTextTemplates,
  ...operationsTemplates,
  ...metricTemplates,
  ...studioTemplates,
  ...mediaTemplates,
  ...developmentTemplates,
  ...repositoryTemplates,
])

export function connectorTemplate(name: string) {
  return templates.get(name)
}

// Only recorded methods in the tool's own registry can refine an operation.
// The same selection drives filtering, search, projection and card labels.
export function connectorOperation(name: string, input: unknown) {
  const base = connectorTemplate(name)
  if (!base) return
  const method = base.methods && recordedArgs(input)?.method
  if (method === undefined) return { template: base, key: name, method }
  if (typeof method !== 'string') return
  const variant = base.methods?.get(method)
  if (!variant) return
  const template: Template = { service: base.service, ...variant }
  return { template, key: name + ':' + method, method }
}

function sheet(_: unknown, envelope: Row | null): SheetResult | null {
  const range = asString(envelope?.range)
  const rows = envelope?.values
  if (!range || !Array.isArray(rows)
    || (envelope?.majorDimension !== undefined && envelope.majorDimension !== 'ROWS')
    || !rows.every(row => Array.isArray(row) && row.every(isSheetCell))) return null
  return { kind: 'sheet', range, rows }
}

function driveFile(row: Row): ConnectorItem | null {
  // Drive MCP uses title, viewUrl and fileSize. The REST projection uses
  // name, webViewLink and size. A file reference alone is not a download.
  const title = asString(row.title) ?? asString(row.name)
  if (!title || !asString(row.id)) return null
  const owners = Array.isArray(row.owners) ? asRecord(row.owners[0]) : null
  const mime = asString(row.mimeType) ?? asString(row.mime_type)
  const folder = mime === 'application/vnd.google-apps.folder' || row.file_or_folder === 'folder'
  const owner = asString(row.ownerName) ?? asString(owners?.displayName) ?? asString(row.owner)
  const editor = asRecord(row.lastModifyingUser)
  const lastEditor = asString(row.lastModifyingUserName) ?? asString(editor?.displayName)
  const people: ConnectorPerson[] = []
  const addPerson = (field: 'editor' | 'owner', name: string | undefined, user: Row | null) => {
    if (!name || name === '[REDACTED]') return
    const avatar = name === asString(user?.displayName) && !hasError(user)
      ? resultImage(user?.photoLink, '.googleusercontent.com') : undefined
    people.push({ field, name, avatar })
  }
  addPerson('owner', owner, owners)
  addPerson('editor', lastEditor, editor)
  const thumbnail = !folder ? resultImage(row.thumbnailLink, '.googleusercontent.com', 'drive.google.com') : undefined
  const bytes = row.fileSize ?? row.size
  const size = typeof bytes === 'string' && /^\d+$/.test(bytes) ? bytes : nonnegativeInt(bytes)
  return {
    kind: folder ? 'folder' : 'file', title,
    href: serviceLink(row.viewUrl ?? row.webViewLink ?? row.display_url ?? row.url, 'drive.google.com', 'docs.google.com'),
    people,
    files: thumbnail ? [{ name: title, thumbnail }] : [],
    metadata: meta({
      owner,
      updated: date(row.modifiedTime ?? row.modified_time), type: folder ? '폴더' : mime,
      size: size && size + ' B', access: row.readOnly === true ? '읽기 전용' : undefined,
      editor: lastEditor,
    }),
    excerpt: asString(row.contentSnippet) ?? asString(row.description),
    textLabel: asString(row.description) && asString(row.contentSnippet) ? '파일 설명과 검색 발췌'
      : asString(row.description) ? '파일 설명' : '검색 발췌',
    bodyText: [...new Set([asString(row.description), asString(row.contentSnippet)])].filter(Boolean).join('\n\n') || undefined,
  }
}

export function connectorResult(name: string, content: string | Row, input?: unknown): ConnectorResult | null {
  const selected = connectorOperation(name, input)
  if (!selected) return null
  const { template, method } = selected
  const readsDiff = template.diff === true
  // Flattened resource bodies no longer carry the audience. Do not
  // reinterpret their contents as a new document or a patch.
  if (typeof content === 'string' && (template.documentSource || readsDiff)
    && /^[ \t]*MCP resource reference: /m.test(content)) return null
  const output = publicToolOutput(content, {
    providerContent: name === 'googledrive_fetch' ? driveFetchProjection : undefined,
    plainText: readsDiff ? githubDiffText : undefined,
  })
  if (!output) return null
  let value = output.value
  const outer = asRecord(value)
  if (hasError(outer) || (method && outer && Object.hasOwn(outer, 'method') && outer.method !== method)) return null
  // Rovo can wrap the text response in data. Other providers own that key.
  if (template.service === 'atlassian' && outer && Object.hasOwn(outer, 'data')) {
    if (['results', 'issues', 'id', 'key', 'content'].some(key => Object.hasOwn(outer, key))) return null
    const data = asRecord(outer.data)
    if (outer._links != null && (!data || data._links != null)) return null
    value = data && outer._links != null ? { ...data, _links: outer._links } : outer.data
  }
  const envelope = asRecord(value)
  if (hasError(envelope)) return null
  // Use the original viewer's masking rules before deriving labels,
  // groups, chart data or searchable table cells.
  let masked: unknown
  try {
    masked = redactJsonValue(value)
  } catch {
    return null
  }
  const view = template.documentSource === 'embedded' && output.documents
    ? embeddedDocument(output.documents)
    : template.decode(masked, asRecord(masked), input, output.images)
  if (!view) return null
  // Rovo can return the continuation beside data. Prefer the nested page's
  // fields when present, without copying the wrapper into the card.
  const pageSource = outer && outer !== envelope ? { ...outer, ...envelope } : envelope
  const page = view.kind === 'list' && pageInfo(template.service, pageSource, view.items.length,
    !view.items.length && !view.emptyLabel ? input : undefined, view.page)
  const supplementary = view.kind !== 'images' && output.images
  return { service: template.service, operation: template.operation, ...view, ...(page && { page }),
    ...(supplementary && { supplementalImages: supplementary }) }
}
