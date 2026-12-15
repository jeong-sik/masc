import { isSecretJsonKey, isSecretJsonValue, redactJsonValue } from '../../components/primitives/structured-payload'
import { asRecord, asString } from '../../lib/json-coerce'
import { parseUniqueJson } from '../../lib/json-unique'
import { githubRepository } from './connector-github-identity'
import { publicToolOutput } from './connector-mcp'
import {
  hasError, isSheetCell, recordedArgs, type ConnectorItem, type ConnectorResult, type Presentation, type Row,
  type SheetCell, type SheetResult,
} from './connector-model'
import { connectorResult, connectorTemplate } from './connector-results'
import { embeddedDocument } from './connector-text-documents'
import { presentationForExecution, type McpView, type ToolPresentationPage } from './tool-result-presentation'
import type { ToolResultState } from './tool-result-state'

const referencePrefix = 'MCP resource reference: '
const structuredPrefix = 'structuredContent: '

function reference(line: string): Row | null {
  if (!line.startsWith(referencePrefix)) return null
  const row = asRecord(parseUniqueJson(line.slice(referencePrefix.length)))
  if (!row || !asString(row.uri) || !Object.entries(row).every(([key, value]) =>
    ['uri', 'name', 'mimeType', 'description'].includes(key) && typeof value === 'string')) return null
  return row
}

// Supported GitHub file responses can also put a copy of the content
// array in structuredContent. Compare the copy to the shared blocks.
// Never read a document from a second envelope or from an unshared block.
function fileCopy(blocks: Row[], value: unknown) {
  const row = asRecord(value)
  if (!row || Object.keys(row).length !== 1 || !Array.isArray(row.content) || row.content.length !== blocks.length) return false
  return row.content.every((item, i) => {
    const raw = asRecord(item)
    const block = blocks[i]!
    if (!raw || Object.keys(raw).length !== 2 || raw.type !== block.type) return false
    if (raw.type === 'text') return raw.text === block.text
    const left = asRecord(raw.resource)
    const right = asRecord(block.resource)
    return raw.type === 'resource' && !!left && !!right && Object.keys(left).length === Object.keys(right).length
      && Object.entries(left).every(([key, child]) => right[key] === child)
  })
}

function fileResource(row: Row, input: unknown) {
  const args = recordedArgs(input)
  const path = asString(args?.path)
  const match = /^repo:\/\/([^/]+\/[^/]+)\/contents\/([^?#]+)$/.exec(String(row.uri))
  if (!match || !path || !githubRepository(args, [], [match[1]!]) || decodeURIComponent(match[2]!) !== path
    || path.split('/').some(part => part === '.' || part === '..' || !part)
    || isSecretJsonValue(path)) return
  return path
}

// Positions refer to the operator's UTF-8 bytes, before JSON formatting.
// Only typed spans create blocks. Gaps, labels inside text, _meta and
// document links can never introduce a new source of data.
function sharedResult(view: McpView, text: string, name: string, input: unknown): Row | null {
  const bytes = new TextEncoder().encode(text)
  const decoder = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true })
  const content: Row[] = []
  const result: Row = { resultType: 'complete', content }
  const template = connectorTemplate(name)
  const githubFile = template?.service === 'github' && template.documentSource === 'embedded'
  let files = 0
  for (const [kind, start, length] of view.parts) {
    const end = start + length
    if (end > bytes.length || (start > 0 && bytes[start - 1] !== 10) || (end < bytes.length && bytes[end] !== 10)) return null
    const part = decoder.decode(bytes.subarray(start, end))
    switch (kind) {
      case 'text':
        content.push({ type: kind, text: part })
        break
      case 'structured': {
        // The host assigns exactly one span to the structured value. A
        // second span is ambiguous regardless of object member ordering.
        if (Object.hasOwn(result, 'structuredContent')) return null
        result.structuredContent = parseUniqueJson(part.startsWith(structuredPrefix) ? part.slice(structuredPrefix.length) : part)
        break
      }
      case 'resource': {
        const i = part.indexOf('\n')
        const meta = i < 0 ? null : reference(part.slice(0, i))
        if (!meta) return null
        content.push({ type: kind, resource: { ...meta, text: part.slice(i + 1) } })
        files++
        break
      }
      case 'resource_link': {
        const ref = reference(part)
        if (!ref) return null
        content.push({ type: kind, ...ref })
        break
      }
      case 'media':
        // A marker is never an image. The first page owns a separate,
        // size-checked raster gallery and the original keeps every marker.
        break
    }
  }
  if (githubFile && files) {
    if (files !== 1 || (Object.hasOwn(result, 'structuredContent') && !fileCopy(content, result.structuredContent))) return null
    delete result.structuredContent
    for (const block of content) {
      if (block.type !== 'resource') continue
      const title = fileResource(asRecord(block.resource)!, input)
      if (!title) return null
      block.name = title
    }
  }
  return result
}

function usable(row: Row) {
  return !hasError(row) && !Object.keys(row).some(key => !key.trim() || isSecretJsonValue(key)
    || ['_meta', '__proto__', 'constructor', 'prototype', 'jsonrpc', 'resultType', 'inputRequests',
      'structuredContent', 'annotations', 'requestState', 'mcp_view'].includes(key))
}

function sheet(value: unknown): SheetResult | null {
  const scalar = (cell: SheetCell) => cell === null ? 'null' : cell
  if (isSheetCell(value)) return { kind: 'sheet', range: '결과', columns: ['값'], rows: [[scalar(value)]] }
  const obj = asRecord(value)
  if ((!obj && !Array.isArray(value)) || (obj && !usable(obj))) return null
  const records = Array.isArray(value) ? value
    : obj && Object.keys(obj).length === 1 && Array.isArray(obj.items) ? obj.items : [obj]
  const first = asRecord(records[0])
  if (!first) {
    return records.length && records.every(isSheetCell)
      ? { kind: 'sheet', range: '결과', columns: ['값'], rows: records.map(cell => [scalar(cell)]) }
      : null
  }
  const columns = Object.keys(first).filter(key => !isSecretJsonKey(key))
  if (!columns.length) return null
  const rows: SheetCell[][] = []
  for (const item of records) {
    const row = asRecord(item)
    if (!row || !usable(row) || Object.keys(row).filter(key => !isSecretJsonKey(key)).length !== columns.length) return null
    const cells: SheetCell[] = []
    for (const key of columns) {
      const cell = row[key]
      if (!Object.hasOwn(row, key) || !isSheetCell(cell)) return null
      cells.push(scalar(cell))
    }
    rows.push(cells)
  }
  return { kind: 'sheet', range: '구조화된 결과', columns, rows }
}

function references(blocks: Row[]): Presentation | null {
  const items: ConnectorItem[] = []
  for (const row of blocks) {
    const title = asString(row.name)
    const uri = asString(row.uri)
    const mime = asString(row.mimeType)
    if (row.type !== 'resource_link' || !title || !uri || !/^[a-z][a-z\d+.-]*:[^\s]+$/i.test(uri)
      || [uri, title, mime].some(v => v && (v === '[REDACTED]' || isSecretJsonValue(v)))) return null
    // Link targets are labels only. Do not surface query credentials.
    const target = uri.split(/[?#]/, 1)[0]!
    items.push({ kind: 'reference', title, href: null,
      metadata: { type: mime, path: target.includes('@') ? undefined : target } })
  }
  return items.length ? { kind: 'list', items } : null
}

function genericResult(result: Row): ConnectorResult | null {
  const output = publicToolOutput(result)
  const blocks = result.content as Row[]
  const view = Object.hasOwn(result, 'structuredContent') && output
    ? sheet(redactJsonValue(output.value))
    : output?.documents ? embeddedDocument(output.documents) : references(blocks)
  if (!view) return null
  return { service: 'mcp', operation: view.kind === 'list' ? '리소스 참조' : view.kind === 'sheet' ? '데이터' : '문서', ...view }
}

export interface ConnectorPresentation {
  readonly result: ConnectorResult | null
  readonly gallery?: ToolPresentationPage
  readonly view?: McpView
}

// Both chat and the execution inspector enter here. A damaged typed result
// stays readable as an original without falling back to text heuristics.
export function connectorPresentation(
  name: string, input: unknown, fallback: string | Row, state: ToolResultState | undefined,
  keeper: string, executionId: string | undefined, epoch: number, showImages: boolean,
): ConnectorPresentation | undefined {
  if (executionId && !state) return
  if (state && (state.status !== 'loaded' || !state.eof || state.isBinary || state.isError || state.loadMoreConflict)) return
  const page = presentationForExecution(state?.presentation, keeper, executionId, epoch)
  if (page === null) return
  const gallery = showImages && page?.images.length ? page : undefined
  const view = page?.view
  let result: ConnectorResult | null = null
  if (!view) {
    result = connectorResult(name, fallback, input)
  } else if (view.parts.length) {
    if (state?.rawContent === undefined) return
    try {
      const shared = sharedResult(view, state.rawContent, name, input)
      if (!shared) return
      result = connectorTemplate(name) ? connectorResult(name, shared, input) : genericResult(shared)
    } catch {
      return
    }
  }
  if (!result && !gallery && (!view || (view.schemaCheck === 'undeclared' && !view.appResource))) return
  return { result, gallery, view }
}
