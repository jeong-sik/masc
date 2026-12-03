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

type CurrentMemory = {
  readonly kind: 'current'
  readonly id: string
  readonly text: string
  readonly firstSeen: string | null
  readonly lastSeen: string | null
  readonly version: string | null
}

type MemoryMatch =
  | CurrentMemory
  | { readonly kind: 'source'; readonly text: string; readonly sha256: string }
  | { readonly kind: 'archived'; readonly text: string; readonly id: string; readonly label: string }
  | { readonly kind: 'history'; readonly text: string }
  | { readonly kind: 'unknown'; readonly text: string }

type ReadableBlock =
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'json'; readonly text: string }
  | { readonly kind: 'memory'; readonly matches: readonly MemoryMatch[] }

const CAPTURED_INSTANT = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/
const FACT_VERSION = /^sha256:[0-9a-f]{64}$/
const MEMORY_TIME = new Intl.DateTimeFormat('ko-KR', {
  year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit',
  minute: '2-digit', second: '2-digit', hourCycle: 'h23',
})

function capturedInstant(value: unknown): string | null {
  if (typeof value !== 'string' || !CAPTURED_INSTANT.test(value)) return null
  const date = new Date(value)
  return Number.isFinite(date.getTime()) && date.toISOString().replace('.000Z', 'Z') === value
    ? value
    : null
}

function readMemoryMatch(row: unknown, searchSource: string): MemoryMatch | null {
  if (searchSource === 'history' && typeof row === 'string') return { kind: 'history', text: row }
  if (!isRecord(row) || typeof row.text !== 'string') return null
  if (row.source === 'history') return { kind: 'history', text: row.text }
  if (row.store === 'source_bound_current_memory' && typeof row.source_sha256 === 'string' && row.source_sha256) {
    return { kind: 'source', text: row.text, sha256: row.source_sha256 }
  }
  if (typeof row.memory_id !== 'string' || !row.memory_id) return null
  switch (row.store) {
    case 'current_memory_snapshot':
      return {
        kind: 'current',
        id: row.memory_id,
        text: row.text,
        firstSeen: capturedInstant(row.first_seen),
        lastSeen: capturedInstant(row.last_seen),
        version: typeof row.fact_version === 'string' && FACT_VERSION.test(row.fact_version)
          ? row.fact_version
          : null,
      }
    case 'absorbed_memory':
      return { kind: 'archived', text: row.text, id: row.memory_id, label: '이전 기억' }
    case 'dropped_memory':
      return { kind: 'archived', text: row.text, id: row.memory_id, label: '현재 목록에서 빠진 기억' }
    default:
      return null
  }
}

function memoryMatches(payload: unknown): readonly MemoryMatch[] | null {
  if (!isRecord(payload)
    || typeof payload.query !== 'string'
    || typeof payload.source !== 'string'
    || !Array.isArray(payload.matches)) return null

  const matches: MemoryMatch[] = []
  let hasReadableMatch = false
  for (const row of payload.matches) {
    const match = readMemoryMatch(row, payload.source)
    if (match !== null) {
      hasReadableMatch = true
      matches.push(match)
    } else {
      matches.push({ kind: 'unknown', text: JSON.stringify(row, null, 2) })
    }
  }
  return hasReadableMatch ? matches : null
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

function MemoryTime({ label, date }: { readonly label: string; readonly date: string }) {
  return html`
    <div>
      <dt>${label}</dt>
      <dd><time datetime=${date} title=${date}>${MEMORY_TIME.format(new Date(date))}</time></dd>
    </div>
  `
}

function MemoryDates({ firstSeen, lastSeen }: Pick<CurrentMemory, 'firstSeen' | 'lastSeen'>) {
  if (firstSeen === null && lastSeen === null) return null
  const showLast = lastSeen !== null && lastSeen !== firstSeen
  return html`
    <dl class="kpt-input-memory-dates">
      ${firstSeen !== null && html`<${MemoryTime} label="처음 기록" date=${firstSeen} />`}
      ${showLast && html`<${MemoryTime} label="마지막 확인" date=${lastSeen} />`}
    </dl>
  `
}

function MemorySearchMatch({ match }: { readonly match: MemoryMatch }) {
  switch (match.kind) {
    case 'current':
      return html`
        <p class="kpt-input-excerpt">${match.text}</p>
        <${MemoryDates} firstSeen=${match.firstSeen} lastSeen=${match.lastSeen} />
        <details class="kpt-input-memory-reference">
          <summary>기억 참조</summary>
          <dl>
            <dt>기억 ID</dt>
            <dd><code>${match.id}</code></dd>
            <dt>기억 버전</dt>
            <dd>${match.version === null ? '기록 없음' : html`<code>${match.version}</code>`}</dd>
          </dl>
        </details>
      `
    case 'source':
      return html`
        <span class="kpt-input-memory-label">원자료가 연결된 기억</span>
        <p class="kpt-input-excerpt">${match.text}</p>
        <code aria-label="원자료 해시">${match.sha256}</code>
      `
    case 'archived':
      return html`
        <span class="kpt-input-memory-label">${match.label}</span>
        <p class="kpt-input-excerpt">${match.text}</p>
        <code aria-label="기억 ID">${match.id}</code>
      `
    case 'history':
      return html`
        <span class="kpt-input-memory-label">대화 기록</span>
        <p class="kpt-input-excerpt">${match.text}</p>
      `
    case 'unknown':
      return html`<pre class="mono kpt-pre">${match.text}</pre>`
  }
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
          <span class="kpt-input-memory-label">기억 검색 결과</span>
          <ul class="kpt-input-memory-matches">
            ${block.matches.map((match, index) => html`
              <li key=${index}><${MemorySearchMatch} match=${match} /></li>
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
