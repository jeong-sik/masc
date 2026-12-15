import { asRecord, asString } from '../../lib/json-coerce'
import { parseUniqueJson } from '../../lib/json-unique'
import { parseWorkspaceRasterMime } from '../../lib/keeper-media'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { hasError, type InlineImage, type Row, type Template } from './connector-model'
import type { EmbeddedText } from './connector-text-documents'
import { inlineImages, userAudience } from './connector-media'

// Skip only whole metadata lines outside the JSON document. Removing them
// inside a document could stitch two unrelated fragments together.
function keeperSummary(line: string) {
  return /^\[MCP (?:(?:image|audio|document): [^\]\r\n]+, |binary resource: )\d+ bytes\]$/.test(line)
    || /^MCP resource reference: \{.*\}$/.test(line)
}

type ProjectionOptions = {
  readonly visibleText?: Template['visibleText']
  readonly providerContent?: (row: Row) => boolean
  readonly plainText?: (text: string) => Row | undefined
  readonly isTruncated?: (content: string | Row) => boolean
}

// Check each enclosing object before unwrapping it. A block or a provider
// record cannot grant a wider audience than the result it belongs to.
export function projectionAudience(row: Row) {
  if (row.role != null) return 'skip'
  const audience = userAudience(row)
  return audience === 'show' && Object.hasOwn(row, 'audience') ? userAudience({ annotations: row }) : audience
}

// Keeper_mcp_content.project joins assistant-visible text with newlines. A
// structured value repeated by a text block is kept only there, possibly
// beside prose. A distinct one has an explicit final line. Never consult
// the private MCP audit attachment or choose among competing JSON blocks.
function projectedValue(text: string, options: ProjectionOptions): unknown {
  const lines = text.trim().split('\n')
  const last = lines.at(-1) ?? ''
  const prefix = 'structuredContent: '
  try {
    if (last.startsWith(prefix)) return parseUniqueJson(last.slice(prefix.length))
    // A bare Keeper projection has lost the block's audience. Do not
    // promote it or parse a line of code as a separate JSON response.
    if (options.plainText?.(text)) return null
    const first = lines.findIndex(line => {
      const trimmed = line.trim()
      return trimmed.startsWith('{') || (trimmed.startsWith('[') && !keeperSummary(trimmed))
    })
    if (first === -1) return null
    let end = lines.length
    while (end > first) {
      const tail = lines[end - 1]!.trim()
      if (keeperSummary(tail)) { end--; continue }
      if (tail.endsWith('}') || tail.endsWith(']')) break
      if (tail.startsWith('{') || tail.startsWith('[')) return null
      end--
    }
    return parseUniqueJson(lines.slice(first, end).join('\n'))
  } catch {
    return null
  }
}

type PublicResult = {
  readonly value: unknown
  readonly truncated?: boolean
  readonly images?: readonly InlineImage[]
  readonly documents?: readonly EmbeddedText[]
}

// A recorded result may be an SDK CallToolResult or the corresponding
// JSON-RPC response. No tool name, navigation or account comes from it.
// https://modelcontextprotocol.io/specification/2026-07-28/server/tools
function callResult(row: Row): Row | null {
  if (hasError(row) || projectionAudience(row) !== 'show') return null
  if (!Object.hasOwn(row, 'jsonrpc')) return row
  const result = asRecord(row.result)
  if (row.jsonrpc !== '2.0' || !(typeof row.id === 'string' || Number.isSafeInteger(row.id))
    || Object.hasOwn(row, 'method') || Object.hasOwn(row, 'error')
    || !result || hasError(result) || projectionAudience(result) !== 'show'
    || (!Array.isArray(result.content) && !Object.hasOwn(result, 'structuredContent'))) return null
  return result
}

function stringFields(row: Row, keys: readonly string[]) {
  return keys.every(key => !Object.hasOwn(row, key) || typeof row[key] === 'string')
}

function publicName(block: Row) {
  const name = asString(block.title) ?? asString(block.name)
  return name && !isSecretJsonValue(name) ? name : undefined
}

export function publicToolOutput(source: string | Row, options: ProjectionOptions = {}): PublicResult | null {
  const projection = typeof source === 'string' ? projectedValue(source, options) : source
  // JSON objects are checked below after decoding. A text projection can
  // additionally carry producer metadata ahead of the JSON payload.
  let truncated = typeof source === 'string' && !source.trimStart().startsWith('{') && options.isTruncated?.(source)
  function finish(output: PublicResult): PublicResult | null {
    const payload = asRecord(output.value)
    if (payload && projectionAudience(payload) !== 'show') return null
    return truncated || (payload && options.isTruncated?.(payload)) ? { ...output, truncated: true } : output
  }
  const row = asRecord(projection)
  if (!row) return finish({ value: projection })
  const result = callResult(row)
  if (!result) return null
  truncated ||= options.isTruncated?.(row) || (row !== result && options.isTruncated?.(result))
  // Older responses may omit resultType. input_required is not a completed
  // tool execution, even if a server also sends a plausible payload.
  if (Object.hasOwn(result, 'resultType')
    && (result.resultType !== 'complete' || !Array.isArray(result.content))) return null
  const structured = Object.hasOwn(result, 'structuredContent')
  if (!Array.isArray(result.content)) {
    if (structured && Object.hasOwn(result, 'content')) {
      // Only a bare provider projection may own both fields. A JSON-RPC
      // result must still be a well-formed CallToolResult.
      return result === row && options.providerContent?.(row) ? finish({ value: row }) : null
    }
    return finish({ value: structured ? result.structuredContent : result })
  }

  // Only the Keeper projection has a structuredContent marker. SDK text
  // blocks are separate documents, with plain text allowed alongside one.
  let value: unknown = structured ? result.structuredContent : undefined
  const blocks: Row[] = []
  const documents: EmbeddedText[] = []
  const texts: string[] = []
  const addImage = (block: Row, data: string, mime: unknown) => {
    const mimeType = parseWorkspaceRasterMime(mime)
    if (mimeType) blocks.push({ type: 'image', name: publicName(block), data, mimeType })
  }
  for (const raw of result.content) {
    const block = asRecord(raw)
    if (!block || hasError(block)) return null
    const audience = projectionAudience(block)
    if (audience === 'invalid') return null
    if (audience === 'skip') continue
    if (!stringFields(block, ['type', 'text', 'data', 'mimeType', 'uri', 'name', 'description'])) return null
    switch (block.type) {
      case 'text': {
        if (typeof block.text !== 'string') return null
        truncated ||= options.isTruncated?.(block.text)
        if (structured) break
        if (options.visibleText && typeof source !== 'string') texts.push(block.text)
        // Only a block on the original object retains its audience.
        // A flattened string can itself contain SDK-shaped JSON.
        const plain = options.plainText?.(block.text)
        if (plain) {
          if (typeof source === 'string' || result.content.length !== 1) return null
          value = plain
          break
        }
        if (/^\s*[\[{]/.test(block.text)) {
          try {
            const document: unknown = parseUniqueJson(block.text)
            if (value !== undefined) return null
            value = document
          } catch { /* Not a complete JSON block. */ }
        }
        break
      }
      case 'image':
        if (typeof block.data !== 'string' || !asString(block.mimeType)) return null
        addImage(block, block.data, block.mimeType)
        break
      case 'resource': {
        const resource = asRecord(block.resource)
        if (!resource || hasError(resource) || !asString(resource.uri)
          || !stringFields(resource, ['uri', 'text', 'blob', 'mimeType', 'mime_type'])
          || (Object.hasOwn(resource, 'mimeType') && Object.hasOwn(resource, 'mime_type'))
          || Object.hasOwn(resource, 'text') === Object.hasOwn(resource, 'blob')) return null
        const nested = projectionAudience(resource)
        if (nested === 'invalid') return null
        if (nested === 'skip') break
        const mime = asString(resource.mimeType ?? resource.mime_type)
        if (typeof resource.blob === 'string') addImage(block, resource.blob, mime)
        if (typeof resource.text === 'string' && !structured && resource.text.trim()
          && resource.text !== '[REDACTED]' && !isSecretJsonValue(resource.text)) {
          documents.push({ text: resource.text, title: publicName(block), mime })
        }
        break
      }
      case 'resource_link':
      case 'audio':
        // Keep references and other modalities in the original. A URI
        // never authorizes a network fetch or a local attachment lookup.
        break
      default: return null
    }
  }

  if (texts.length && options.visibleText) {
    const decoded = options.visibleText(texts)
    if (decoded) {
      // A provider may own a compound typed response, such as Figma
      // code plus one JSON map of referenced assets.
      if (documents.length) return null
      value = decoded
    }
  }
  // Validate all supported image blocks together under one byte limit.
  const images = blocks.length ? inlineImages(blocks)?.images : undefined
  if (value === undefined && documents.length) return finish({ value, images, documents })
  if (value === undefined && !images) return null
  return finish({ value, images })
}
