import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { DEFAULT_MAX_ATTACHMENT_BYTES } from '../../components/attachments/validation'
import { asRecord } from '../../lib/json-coerce'
import { isWorkspaceMediaSha256, parseWorkspaceRasterMime, type WorkspaceRasterMime } from '../../lib/keeper-media'

export interface ToolImage {
  readonly sha256: string
  readonly mime: WorkspaceRasterMime
  readonly bytes: number
}

export type McpPart = 'text' | 'structured' | 'resource' | 'resource_link' | 'media'
export interface McpView {
  readonly schemaCheck: 'validated' | 'unchecked' | 'undeclared'
  readonly appResource?: string
  readonly omitted: boolean
  readonly parts: readonly (readonly [McpPart, number, number])[]
}

function decodeView(raw: unknown, sha: string, size: number): McpView | undefined {
  const row = asRecord(raw)
  if (!row || row.version !== 1 || row.content_digest !== sha || !Array.isArray(row.parts)
    || (row.omitted !== undefined && row.omitted !== true)
    || Object.keys(row).some(key => !['version', 'schema_check', 'parts', 'content_digest', 'app_resource', 'omitted'].includes(key))) return
  const schemaCheck = row.schema_check
  const appResource = row.app_resource
  if (schemaCheck !== 'validated' && schemaCheck !== 'unchecked' && schemaCheck !== 'undeclared') return
  if (appResource !== undefined && (typeof appResource !== 'string'
    || !/^ui:\/\/[A-Za-z0-9_.~:-][A-Za-z0-9_.~:/-]*$/.test(appResource) || isSecretJsonValue(appResource))) return
  let next = 0
  const parts: [McpPart, number, number][] = []
  for (const part of row.parts) {
    if (!Array.isArray(part) || part.length !== 3) return
    const [kind, start, length] = part
    if (!['text', 'structured', 'resource', 'resource_link', 'media'].includes(kind)
      || !Number.isSafeInteger(start) || !Number.isSafeInteger(length) || length < 0
      || start < next || (row.omitted !== true && start !== next) || length > size - start) return
    parts.push([kind, start, length])
    next = start + length + 1
  }
  if (parts.length && row.omitted !== true && next !== size + 1) return
  return { schemaCheck, appResource, parts, omitted: row.omitted === true }
}

export interface ToolPresentationPage {
  readonly keeper: string
  readonly executionId: string
  readonly sourceId: string
  readonly bodySha256: string
  readonly epoch: number
  readonly images: readonly ToolImage[]
  readonly view?: McpView
}

// Only an exact operator page can authorize a gallery or indexed view.
// null means a supplied index lost its binding. Never reinterpret that body
// as an older, unindexed provider response.
export function decodeToolPresentation(
  body: Record<string, unknown>, keeper: string, executionId: string, epoch: number, offset: number,
): ToolPresentationPage | null | undefined {
  const indexed = body.mcp_view !== undefined
  if (offset === 0 && !indexed && !Array.isArray(body.mcp_images)) return
  const invalid = indexed ? null : undefined
  const page = asRecord(body.page)
  if (!page || page.ok !== true || page.offset !== offset || page.encoding !== 'utf-8'
    || body.state !== 'page' || body.keeper !== keeper || body.execution_id !== executionId
    || !keeper || !executionId || body.is_error !== false || !isWorkspaceMediaSha256(body.source_id)
    || !isWorkspaceMediaSha256(body.body_sha256) || page.sha256 !== body.body_sha256
    || typeof page.content !== 'string' || typeof page.eof !== 'boolean'
    || typeof page.next_offset !== 'number' || !Number.isSafeInteger(page.next_offset)
    || typeof page.total_bytes !== 'number' || !Number.isSafeInteger(page.total_bytes)
    || page.next_offset > page.total_bytes || page.eof !== (page.next_offset === page.total_bytes)
    || page.next_offset !== offset + new TextEncoder().encode(page.content).byteLength) return invalid

  const identity = { keeper, executionId, epoch, sourceId: body.source_id, bodySha256: body.body_sha256 }
  if (offset !== 0) return body.mcp_images === undefined && !indexed ? { ...identity, images: [] } : invalid
  const view = indexed ? decodeView(body.mcp_view, body.body_sha256, page.total_bytes) : undefined
  if (indexed && !view) return null
  const refs = body.mcp_images
  if (refs === undefined && view) return { ...identity, view, images: [] }
  if (!Array.isArray(refs) || !refs.length || refs.length > 8) return invalid
  const images: ToolImage[] = []
  let remaining = DEFAULT_MAX_ATTACHMENT_BYTES
  for (const input of refs) {
    const row = asRecord(input)
    const mime = parseWorkspaceRasterMime(row?.mime_type)
    if (!row || !mime || mime !== row.mime_type || !isWorkspaceMediaSha256(row.sha256)
      || typeof row.bytes !== 'number' || !Number.isSafeInteger(row.bytes) || row.bytes <= 0
      || row.bytes > remaining || images.some(item => item.sha256 === row.sha256)
      || Object.keys(row).length !== 3) return invalid
    images.push({ sha256: row.sha256, mime, bytes: row.bytes })
    remaining -= row.bytes
  }
  return { ...identity, images, view }
}

export function continuedPresentation(first?: ToolPresentationPage | null, next?: ToolPresentationPage | null) {
  if (!first || !next || next.view || next.images.length !== 0 || first.epoch !== next.epoch
    || first.keeper !== next.keeper || first.executionId !== next.executionId
    || first.sourceId !== next.sourceId || first.bodySha256 !== next.bodySha256) {
    return first === null || first?.view || next === null || next?.view ? null : undefined
  }
  return first
}

// A summary is only a hint to load the recorded result. No digest, path,
// metadata or URL from summary text is ever handed to a media request.
export function mayHaveToolImages(result?: string) {
  return !!result && (result.includes('[MCP image:') || result.includes('MCP media (image/')
    || (result.startsWith('[masc:blob ') && result.includes('mime=application/vnd.masc.tool-result-manifest+json')))
}

export function presentationForExecution(
  page: ToolPresentationPage | null | undefined, keeper: string, executionId: string | undefined, epoch: number,
) {
  if (!page || (page.epoch === epoch && page.keeper === keeper && page.executionId === executionId)) return page
  return page.view ? null : undefined
}
