import { asRecord, asString } from '../../lib/json-coerce'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { hasError, type InlineImage, type Row } from './connector-model'
import { inlineImages, userAudience } from './connector-media'

// Keeper_mcp_content.project joins public text blocks with newlines. A
// structured value repeated by a text block is kept only there, possibly
// beside prose. A distinct one has an explicit final line. Never consult
// the private MCP audit attachment or choose among competing JSON blocks.
function projectedValue(text: string): unknown {
  const lines = text.trim().split('\n')
  const last = lines.at(-1) ?? ''
  const prefix = 'structuredContent: '
  try {
    if (last.startsWith(prefix)) return JSON.parse(last.slice(prefix.length))
    const first = lines.findIndex(line => {
      const start = line.trimStart()[0]
      return start === '{' || start === '['
    })
    if (first === -1) return null
    let end = lines.length
    while (end > first) {
      const tail = lines[end - 1]!.trim()
      if (tail.endsWith('}') || tail.endsWith(']')) break
      if (tail.startsWith('{') || tail.startsWith('[')) return null
      end--
    }
    return JSON.parse(lines.slice(first, end).join('\n'))
  } catch {
    return null
  }
}

type PublicResult = { readonly value: unknown; readonly images?: readonly InlineImage[] }

// A recorded result may be an SDK CallToolResult or the corresponding
// JSON-RPC response. No tool name, navigation or account comes from it.
// https://modelcontextprotocol.io/specification/2026-07-28/server/tools
function callResult(row: Row): Row | null {
  if (hasError(row)) return null
  if (!Object.hasOwn(row, 'jsonrpc')) return row
  const result = asRecord(row.result)
  if (row.jsonrpc !== '2.0' || !(typeof row.id === 'string' || Number.isSafeInteger(row.id))
    || Object.hasOwn(row, 'method') || Object.hasOwn(row, 'error')
    || !result || hasError(result) || !Array.isArray(result.content)) return null
  return result
}

function imageName(block: Row) {
  const name = asString(block.title) ?? asString(block.name)
  return name && !isSecretJsonValue(name) ? name : undefined
}

export function publicToolOutput(text: string): PublicResult | null {
  const projection = projectedValue(text)
  const row = asRecord(projection)
  if (!row) return { value: projection }
  const result = callResult(row)
  if (!result) return null
  // Older responses may omit resultType. input_required is not a completed
  // tool execution, even if a server also sends a plausible payload.
  if (Object.hasOwn(result, 'resultType')
    && (result.resultType !== 'complete' || !Array.isArray(result.content))) return null
  const structured = Object.hasOwn(result, 'structuredContent')
  if (!Array.isArray(result.content)) {
    if (structured && Object.hasOwn(result, 'content')) return null
    return { value: structured ? result.structuredContent : result }
  }

  const texts: string[] = []
  const blocks: Row[] = []
  for (const raw of result.content) {
    const block = asRecord(raw)
    if (!block || hasError(block)) return null
    const audience = userAudience(block)
    if (audience === 'invalid') return null
    if (audience === 'skip') continue
    switch (block.type) {
      case 'text':
        if (typeof block.text !== 'string') return null
        if (!structured) texts.push(block.text)
        break
      case 'image':
        blocks.push({ type: 'image', name: imageName(block), data: block.data, mimeType: block.mimeType })
        break
      case 'resource': {
        const resource = asRecord(block.resource)
        if (!resource || hasError(resource) || !asString(resource.uri)
          || Object.hasOwn(resource, 'text') === Object.hasOwn(resource, 'blob')) return null
        if (typeof resource.blob === 'string' && asString(resource.mimeType)?.startsWith('image/')) {
          blocks.push({ type: 'image', name: imageName(block), data: resource.blob, mimeType: resource.mimeType })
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

  // Presence matters. A scalar, false, zero or null cannot be replaced by
  // a different value serialized in text. Never combine separate documents.
  const value = structured ? result.structuredContent : projectedValue(texts.join('\n'))
  // An image-only tool still needs its registered screenshot decoder.
  if (!structured && value === null) return blocks.length ? { value: { content: blocks } } : null
  return { value, images: blocks.length ? inlineImages(blocks)?.images : undefined }
}
