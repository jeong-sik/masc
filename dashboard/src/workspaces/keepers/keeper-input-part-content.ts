import { html } from 'htm/preact'
import type { ProviderInputPart } from '../../api/dashboard-provider-input'
import { isRecord } from '../../components/common/normalize'

function parseJson(text: string): unknown {
  try {
    return JSON.parse(text)
  } catch {
    return undefined
  }
}

type MemoryMatch = { readonly id: string; readonly text: string }
type ReadableBlock =
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'json'; readonly text: string }
  | { readonly kind: 'memory'; readonly matches: readonly MemoryMatch[] }

function memoryMatches(payload: unknown): readonly MemoryMatch[] | null {
  if (!isRecord(payload)
    || typeof payload.query !== 'string'
    || typeof payload.source !== 'string'
    || !Array.isArray(payload.matches)
    || payload.matches.length === 0) return null

  const matches: MemoryMatch[] = []
  for (const match of payload.matches) {
    if (!isRecord(match)
      || typeof match.memory_id !== 'string'
      || typeof match.text !== 'string'
      || typeof match.store !== 'string') return null
    matches.push({ id: match.memory_id, text: match.text })
  }
  return matches
}

function readContentBlock(block: unknown): ReadableBlock | null {
  if (!isRecord(block)) return null
  if (block.type === 'text' && typeof block.text === 'string') {
    return { kind: 'text', text: block.text }
  }
  if (block.type !== 'tool_result') return null

  const text = typeof block.content === 'string' ? block.content : block.text_content
  const payload = block.tool_result_json ?? (typeof text === 'string' ? parseJson(text) : undefined)
  const matches = memoryMatches(payload)
  if (matches !== null) return { kind: 'memory', matches }
  if (isRecord(payload) || Array.isArray(payload)) {
    return { kind: 'json', text: JSON.stringify(payload, null, 2) }
  }
  return typeof text === 'string' ? { kind: 'text', text } : null
}

function readMessage(part: ProviderInputPart, text: string): readonly ReadableBlock[] {
  if (part.kind !== 'message') return []
  const message = parseJson(text)
  if (!isRecord(message) || message.role !== part.role || !Array.isArray(message.content_blocks)) return []
  const blocks: ReadableBlock[] = []
  for (const block of message.content_blocks) {
    const readable = readContentBlock(block)
    if (readable !== null) blocks.push(readable)
  }
  return blocks
}

function ReadablePartBlock({ block }: { readonly block: ReadableBlock }) {
  switch (block.kind) {
    case 'text':
      return html`<p class="kpt-input-excerpt">${block.text}</p>`
    case 'json':
      return html`<pre class="mono kpt-pre">${block.text}</pre>`
    case 'memory':
      return html`
        <div class="kpt-input-memory">
          <span class="kpt-input-memory-label">검색 결과에 포함된 기억</span>
          <ul class="kpt-input-memory-matches">
            ${block.matches.map(match => html`
              <li key=${match.id}>
                <p class="kpt-input-excerpt">${match.text}</p>
                <code aria-label="기억 ID">${match.id}</code>
              </li>
            `)}
          </ul>
        </div>
      `
  }
}

export function KeeperInputPartContent({ part, text }: { readonly part: ProviderInputPart; readonly text: string }) {
  const blocks = readMessage(part, text)
  if (blocks.length === 0) return html`<pre class="mono kpt-pre">${text}</pre>`

  return html`
    <div class="kpt-input-readable">
      ${blocks.map((block, index) => html`<${ReadablePartBlock} key=${index} block=${block} />`)}
      <details class="kpt-input-original">
        <summary>캡처 원문</summary>
        <pre class="mono kpt-pre">${text}</pre>
      </details>
    </div>
  `
}
