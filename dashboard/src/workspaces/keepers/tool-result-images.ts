import { DEFAULT_MAX_ATTACHMENT_BYTES } from '../../components/attachments/validation'
import { asRecord } from '../../lib/json-coerce'
import { isWorkspaceMediaSha256, parseWorkspaceRasterMime, type WorkspaceRasterMime } from '../../lib/keeper-media'

export interface ToolImage {
  readonly sha256: string
  readonly mime: WorkspaceRasterMime
  readonly bytes: number
}

export interface ToolImagePage {
  readonly keeper: string
  readonly executionId: string
  readonly sourceId: string
  readonly bodySha256: string
  readonly epoch: number
  readonly images: readonly ToolImage[]
}

// Only the exact operator page can authorize an image. Its text, nested
// tool payload and general artifact references are never image addresses.
export function decodeToolImagePage(
  body: Record<string, unknown>, keeper: string, executionId: string, epoch: number, offset: number,
): ToolImagePage | undefined {
  if (offset === 0 && !Array.isArray(body.mcp_images)) return
  const page = asRecord(body.page)
  if (!page || page.ok !== true || page.offset !== offset || page.encoding !== 'utf-8'
    || body.state !== 'page' || body.keeper !== keeper || body.execution_id !== executionId
    || !keeper || !executionId || body.is_error !== false || !isWorkspaceMediaSha256(body.source_id)
    || !isWorkspaceMediaSha256(body.body_sha256) || page.sha256 !== body.body_sha256
    || typeof page.content !== 'string' || typeof page.eof !== 'boolean'
    || typeof page.next_offset !== 'number' || !Number.isSafeInteger(page.next_offset)
    || typeof page.total_bytes !== 'number' || !Number.isSafeInteger(page.total_bytes)
    || page.next_offset > page.total_bytes || page.eof !== (page.next_offset === page.total_bytes)
    || page.next_offset !== offset + new TextEncoder().encode(page.content).byteLength) return

  const identity = { keeper, executionId, epoch, sourceId: body.source_id, bodySha256: body.body_sha256 }
  // A continuation confirms the original owner but cannot supply new images.
  if (offset !== 0) return body.mcp_images === undefined ? { ...identity, images: [] } : undefined
  const refs = body.mcp_images
  if (!Array.isArray(refs) || !refs.length || refs.length > 8) return
  const images: ToolImage[] = []
  let remaining = DEFAULT_MAX_ATTACHMENT_BYTES
  for (const input of refs) {
    const row = asRecord(input)
    const mime = parseWorkspaceRasterMime(row?.mime_type)
    if (!row || !mime || mime !== row.mime_type || !isWorkspaceMediaSha256(row.sha256)
      || typeof row.bytes !== 'number' || !Number.isSafeInteger(row.bytes) || row.bytes <= 0
      || row.bytes > remaining || images.some(item => item.sha256 === row.sha256)
      || Object.keys(row).length !== 3) return
    images.push({ sha256: row.sha256, mime, bytes: row.bytes })
    remaining -= row.bytes
  }
  return { ...identity, images }
}

export function continuedGallery(first?: ToolImagePage, next?: ToolImagePage) {
  if (!first || !next || next.images.length !== 0 || first.epoch !== next.epoch
    || first.keeper !== next.keeper || first.executionId !== next.executionId
    || first.sourceId !== next.sourceId || first.bodySha256 !== next.bodySha256) return
  return first
}

// A summary is only a hint to load the recorded result. No digest, path,
// metadata or URL from summary text is ever handed to a media request.
export function mayHaveToolImages(result?: string) {
  return !!result && (result.includes('[MCP image:') || result.includes('MCP media (image/')
    || (result.startsWith('[masc:blob ') && result.includes('mime=application/vnd.masc.tool-result-manifest+json')))
}

export function imagesForExecution(
  gallery: ToolImagePage | undefined, keeper: string, executionId: string | undefined, epoch: number,
) {
  return gallery && gallery.epoch === epoch && gallery.keeper === keeper && gallery.executionId === executionId
    && gallery.images.length ? gallery : undefined
}
