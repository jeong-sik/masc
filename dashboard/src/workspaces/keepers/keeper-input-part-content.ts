import { html } from '../../lib/html'
import { useMemo } from 'react'
import type { ProviderInputPart } from '../../api/dashboard-provider-input'
import { isMemoryOsMemoryId } from '../../api/dashboard-turn-records'
import { isCount, isRecord } from '../../lib/type-guards'
import { parseUniqueJson } from '../../lib/json-unique'
import { KeeperReplyMemoryFormation, type CapturedReply } from './keeper-reply-memory-formation'
import {
  capturedWorldFact, capturedWorldPage, KeeperReplyWorldMemory, KeeperReplyWorldPage,
  type CapturedWorldPage,
} from './keeper-reply-world-memory'
import type { CapturedWorldFact } from './keeper-world-page'
import {
  memoryReviewCounts, memoryVerdict, recordedMemoryQuestion, type MemoryQuestion,
} from './keeper-memory-question'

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

const HISTORY_AUTHORS = {
  other_side: 'Keeper에게 온 말',
  this_keeper: 'Keeper가 한 말',
} as const

type HistoryAuthor = keyof typeof HISTORY_AUTHORS

type MemoryMatch =
  | CurrentMemory
  | { readonly kind: 'source'; readonly text: string; readonly sha256: string }
  | { readonly kind: 'archived'; readonly text: string; readonly id: string; readonly label: string }
  | { readonly kind: 'history'; readonly text: string; readonly author: HistoryAuthor }
  | { readonly kind: 'unknown'; readonly text: string }

const SEARCH_SCOPES = {
  current: '현재 기억',
  absorbed: '흡수된 기억',
  dropped: '현재 목록에서 빠진 기억',
  history: '대화 기록',
  all: '기억과 대화 전체',
} as const

const SEARCH_MATCH_REASONS = {
  unfiltered: '검색어 없이 저장 순서로 조회',
  whole_query: '검색 문구 전체 포함',
  all_terms: '모든 검색어 포함',
  query_terms: '검색어 일부 일치',
  index_only: '색인으로 찾음 · 검색어 직접 일치 없음',
} as const

type SearchMatchReason = keyof typeof SEARCH_MATCH_REASONS

type SearchSelection = {
  readonly eligibleMatches: number
  readonly pageOffset: number
  readonly sourceUnverified: number
  readonly sourceChanged: number
  readonly duplicatesRemoved: number
  readonly reasons: readonly SearchMatchReason[]
}

type SearchEvidence = {
  readonly query: string
  readonly scope: keyof typeof SEARCH_SCOPES
  readonly matchCount: number
  readonly truncated: boolean
  readonly sourceIncomplete: boolean
} & (
  | { readonly kind: 'lookup'; readonly selection: SearchSelection | null }
  | { readonly kind: 'question'; readonly review: MemoryQuestion }
  | { readonly kind: 'unconfirmed' }
)

type ReadableBlock =
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'json'; readonly text: string }
  | { readonly kind: 'world-page'; readonly page: CapturedWorldPage; readonly text: string }
  | { readonly kind: 'world'; readonly fact: CapturedWorldFact; readonly text: string }
  | {
      readonly kind: 'memory'
      readonly matches: readonly MemoryMatch[]
      readonly search: SearchEvidence | null
      readonly retrievalId: string | null
      readonly toolTextMatches: readonly unknown[]
    }

type FormationContext = CapturedReply & { readonly index: number; readonly retrievalId: string }

const CAPTURED_INSTANT = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/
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

function isHistoryAuthor(value: unknown): value is HistoryAuthor {
  return typeof value === 'string' && Object.hasOwn(HISTORY_AUTHORS, value)
}

function readMemoryMatch(row: unknown, searchSource: string): MemoryMatch | null {
  if (!isRecord(row) || typeof row.text !== 'string') return null
  if (searchSource === 'history' || row.source === 'history') {
    return isHistoryAuthor(row.author) ? { kind: 'history', text: row.text, author: row.author } : null
  }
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
        version: isMemoryOsMemoryId(row.fact_version) ? row.fact_version : null,
      }
    case 'absorbed_memory':
      return { kind: 'archived', text: row.text, id: row.memory_id, label: '이전 기억' }
    case 'dropped_memory':
      return { kind: 'archived', text: row.text, id: row.memory_id, label: '현재 목록에서 빠진 기억' }
    default:
      return null
  }
}

function isSearchScope(value: unknown): value is keyof typeof SEARCH_SCOPES {
  return typeof value === 'string' && Object.hasOwn(SEARCH_SCOPES, value)
}

function isSearchMatchReason(value: unknown): value is SearchMatchReason {
  return typeof value === 'string' && Object.hasOwn(SEARCH_MATCH_REASONS, value)
}

function readSearchSelection(
  raw: unknown, query: string, count: number, truncated: unknown, deferredSources: number,
): SearchSelection | null {
  if (!isRecord(raw) || Object.keys(raw).length !== 6 || typeof truncated !== 'boolean') return null
  const {
    eligible_matches: eligibleMatches, page_offset: pageOffset, source_unverified: sourceUnverified,
    source_changed: sourceChanged, duplicate_matches_removed: duplicatesRemoved, match_reasons: reasons,
  } = raw
  if (!isCount(eligibleMatches) || !isCount(pageOffset) || sourceUnverified !== deferredSources
    || !isCount(sourceChanged) || !isCount(duplicatesRemoved) || !Array.isArray(reasons)
    || reasons.length !== count || !reasons.every(isSearchMatchReason)
    || reasons.some(reason => (reason === 'unfiltered') !== (query === ''))
    || count > eligibleMatches - pageOffset || (count === 0 && eligibleMatches !== 0)
    || truncated !== (count < eligibleMatches - pageOffset)) return null

  return { eligibleMatches, pageOffset, sourceUnverified, sourceChanged, duplicatesRemoved, reasons }
}

function capturedMemorySearch(
  block: Record<string, unknown>, visible: unknown, toolCallId: string,
): SearchEvidence | null {
  if (!toolCallId.trim() || block.tool_use_id !== toolCallId || block.is_error !== false
    || block.content_blocks != null
    || typeof block.content !== 'string' || !isRecord(visible) || typeof visible.query !== 'string'
    || !isSearchScope(visible.source) || !Array.isArray(visible.matches) || visible.match_count !== visible.matches.length
    || (visible.truncated !== undefined && typeof visible.truncated !== 'boolean')) return null

  const verification = visible.source_verification
  if (verification !== undefined && (!isRecord(verification) || verification.status !== 'incomplete'
    || !Array.isArray(verification.deferred_sources) || verification.deferred_sources.length === 0)) return null
  const deferredSources = isRecord(verification) && Array.isArray(verification.deferred_sources)
    ? verification.deferred_sources.length : 0
  try {
    const captured = parseUniqueJson(block.content)
    if (block.tool_result_json != null && JSON.stringify(captured) !== JSON.stringify(block.tool_result_json)) return null
  } catch {
    return null
  }

  const common = {
    query: visible.query,
    scope: visible.source,
    matchCount: visible.matches.length,
    truncated: visible.truncated === true,
    sourceIncomplete: verification !== undefined,
  }
  if ('question' in visible || 'judgment' in visible) {
    const review = recordedMemoryQuestion(visible)
    return review ? { ...common, kind: 'question', review } : { ...common, kind: 'unconfirmed' }
  }
  return {
    ...common, kind: 'lookup',
    selection: visible.source === 'current'
      ? readSearchSelection(visible.selection_evidence, visible.query, visible.matches.length, visible.truncated, deferredSources)
      : null,
  }
}

function readMemoryBlock(payload: unknown, toolTextPayload: unknown, search: SearchEvidence | null): Extract<ReadableBlock, { kind: 'memory' }> | null {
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
  if (!hasReadableMatch && search?.matchCount !== 0) return null
  const retrievalId = typeof payload.retrieval_id === 'string' && payload.retrieval_id.trim()
    ? payload.retrieval_id
    : null
  const toolTextMatches = retrievalId !== null
    && isRecord(toolTextPayload)
    && toolTextPayload.retrieval_id === retrievalId
    && Array.isArray(toolTextPayload.matches)
    ? toolTextPayload.matches
    : []
  return { kind: 'memory', matches, search, retrievalId, toolTextMatches }
}

function readContentBlock(
  block: unknown, soleToolCallId: string | null, memorySearchToolUseId: string | null,
): ReadableBlock | null {
  if (!isRecord(block)) return null
  if (block.type === 'text' && typeof block.text === 'string') {
    return { kind: 'text', text: block.text }
  }
  if (block.type !== 'tool_result') return null

  const text = typeof block.content === 'string' ? block.content : block.text_content
  const textPayload = typeof text === 'string' ? parseJson(text) : undefined
  const payload = block.tool_result_json ?? textPayload
  const world = soleToolCallId === null ? null : capturedWorldFact(block, textPayload, soleToolCallId)
  if (world !== null) return { kind: 'world', fact: world, text: JSON.stringify(payload, null, 2) }
  const page = soleToolCallId === null ? null : capturedWorldPage(block, textPayload, soleToolCallId)
  if (page !== null) return { kind: 'world-page', page, text: JSON.stringify(payload, null, 2) }
  const search = soleToolCallId !== null && soleToolCallId === memorySearchToolUseId
    ? capturedMemorySearch(block, textPayload, soleToolCallId) : null
  const memory = readMemoryBlock(payload, block.tool_result_json === null ? undefined : textPayload, search)
  if (memory !== null) return memory
  if (isRecord(payload) || Array.isArray(payload)) {
    return { kind: 'json', text: JSON.stringify(payload, null, 2) }
  }
  return typeof text === 'string' ? { kind: 'text', text } : null
}

function readMessage(role: string | null, text: string, memorySearchToolUseId: string | null): readonly ReadableBlock[] {
  if (role === null) return []
  const message = parseJson(text)
  if (!isRecord(message) || message.role !== role || !Array.isArray(message.content_blocks)) return []
  const soleToolCallId = role === 'tool' && message.content_blocks.length === 1 && typeof message.tool_call_id === 'string'
    ? message.tool_call_id : null
  const blocks: ReadableBlock[] = []
  for (const block of message.content_blocks) {
    const readable = readContentBlock(block, soleToolCallId, memorySearchToolUseId)
    if (readable !== null) blocks.push(readable)
  }
  return blocks
}

function MemoryTime({ label, date }: { readonly label: string; readonly date: string }) {
  return html`
    <div>
      <dt>${label}</dt>
      <dd><time dateTime=${date} title=${date}>${MEMORY_TIME.format(new Date(date))}</time></dd>
    </div>
  `
}

function MemoryDates({ firstSeen, lastSeen }: Pick<CurrentMemory, 'firstSeen' | 'lastSeen'>) {
  if (firstSeen === null && lastSeen === null) return null
  const showLast = lastSeen !== null && lastSeen !== firstSeen
  return html`
    <dl className="kpt-input-memory-dates">
      ${firstSeen !== null && html`<${MemoryTime} label="처음 기록" date=${firstSeen} />`}
      ${showLast && html`<${MemoryTime} label="마지막 확인" date=${lastSeen} />`}
    </dl>
  `
}

function MemorySearchMatch({ match, formation }: { readonly match: MemoryMatch; readonly formation: FormationContext | null }) {
  switch (match.kind) {
    case 'current': {
      const target = formation !== null && match.version !== null && isMemoryOsMemoryId(match.id)
        ? { ...formation, memoryId: match.id, factVersion: match.version }
        : null
      return html`
        <p className="kpt-input-excerpt">${match.text}</p>
        <${MemoryDates} firstSeen=${match.firstSeen} lastSeen=${match.lastSeen} />
        <details className="kpt-input-memory-reference">
          <summary>기억 참조</summary>
          <dl>
            <dt>기억 ID</dt>
            <dd><code>${match.id}</code></dd>
            <dt>기억 버전</dt>
            <dd>${match.version === null ? '기록 없음' : html`<code>${match.version}</code>`}</dd>
          </dl>
        </details>
        ${target && html`<${KeeperReplyMemoryFormation}
          key=${JSON.stringify([target.keeper, target.turnRef, target.index, target.retrievalId, target.memoryId, target.factVersion])}
          target=${target}
        />`}
      `
    }
    case 'source':
      return html`
        <span className="kpt-input-memory-label">원자료가 연결된 기억</span>
        <p className="kpt-input-excerpt">${match.text}</p>
        <code aria-label="원자료 해시">${match.sha256}</code>
      `
    case 'archived':
      return html`
        <span className="kpt-input-memory-label">${match.label}</span>
        <p className="kpt-input-excerpt">${match.text}</p>
        <code aria-label="기억 ID">${match.id}</code>
      `
    case 'history':
      return html`
        <span className="kpt-input-memory-label">대화 기록 · ${HISTORY_AUTHORS[match.author]}</span>
        <p className="kpt-input-excerpt">${match.text}</p>
      `
    case 'unknown':
      return html`<pre className="mono kpt-pre">${match.text}</pre>`
  }
}

function hasSingleVersionInCapture(match: MemoryMatch, block: Extract<ReadableBlock, { kind: 'memory' }>): boolean {
  if (match.kind !== 'current' || match.version === null) return false
  const readableVersions = block.matches.filter((row) => row.kind === 'current'
    && row.id === match.id && row.version === match.version)
  const toolTextVersions = block.toolTextMatches.filter((row) => isRecord(row) && row.store === 'current_memory_snapshot'
    && row.memory_id === match.id && row.fact_version === match.version)
  const [version] = toolTextVersions
  return readableVersions.length === 1 && toolTextVersions.length === 1
    && isRecord(version) && version.text === match.text
}

function QuestionDetails({ review }: { readonly review: MemoryQuestion }) {
  return html`
    <section className="kpt-memory-question" aria-label="현재 기억 질문과 근거">
      <p className="kpt-input-excerpt">${review.question}</p>
      <strong>${memoryVerdict(review)}</strong>
      <p className="kpt-formation-note">${memoryReviewCounts(review)}</p>
      <dl className="kpt-input-memory-dates">
        <div><dt>처음 검색어</dt><dd className="kpt-input-excerpt">${review.query}</dd></div>
        <div><dt>검색 횟수</dt><dd>${review.searches}회</dd></div>
        <div><dt>검색 범위</dt><dd>당시 Keeper의 일반 기억</dd></div>
      </dl>
      ${review.selected > review.citations.length && html`
        <p className="kpt-formation-note">반환 한도에 따라 선택한 근거 중 일부만 보냈습니다.</p>
      `}
      ${review.moreHits && html`
        <p className="kpt-formation-note">일부 검색에서 첫 페이지를 넘는 결과가 있었습니다.</p>
      `}
      ${!review.citations.length && html`
        <p className="kpt-formation-note">이 결과만으로 기억이 없다고 단정할 수 없습니다.</p>
      `}
    </section>
  `
}

function matchLabel(search: SearchEvidence | null, index: number): string | null {
  if (search?.kind === 'lookup') {
    const reason = search.selection?.reasons[index]
    return reason ? SEARCH_MATCH_REASONS[reason] : null
  }
  if (search?.kind !== 'question') return null
  const citation = search.review.citations[index]
  if (!citation) return null
  const side = citation.side === null ? '' : `입장 ${citation.side.toUpperCase()} · `
  switch (citation.via) {
    case 'query': return `${side}처음 검색 ${citation.rank}위`
    case 'question': return `${side}질문 문장 검색 ${citation.rank}위`
    case 'expansion': return side + '모델이 제안한 표현으로 찾음'
  }
}

function searchTitle(search: SearchEvidence | null): string {
  if (search?.kind !== 'question') return '기억 검색 결과'
  return search.review.verdict === 'no_candidates' ? '기억 질문 결과' : '기억 질문 · 모델 판단'
}

function CapturedSearchDetails({ search }: { readonly search: SearchEvidence }) {
  if (search.kind === 'question') return html`<${QuestionDetails} review=${search.review} />`
  if (search.kind === 'unconfirmed') {
    return html`<p className="kpt-formation-note">기록에서 질문과 근거의 연결을 확인할 수 없습니다.</p>`
  }
  const { selection } = search
  const pageEnd = selection === null ? 0 : selection.pageOffset + search.matchCount
  const afterPage = selection === null ? 0 : selection.eligibleMatches - pageEnd
  const exclusions = selection === null ? [] : [
    ['검증 보류', selection.sourceUnverified],
    ['원자료 변경', selection.sourceChanged],
    ['중복 제외', selection.duplicatesRemoved],
  ] as const
  return html`
    <dl className="kpt-input-memory-dates">
      <div>
        <dt>검색어</dt>
        <dd className="kpt-input-excerpt">${search.query || '검색어 없이 조회'}</dd>
      </div>
      <div>
        <dt>검색 범위</dt>
        <dd>${SEARCH_SCOPES[search.scope]}</dd>
      </div>
      <div>
        <dt>이 요청의 반환 건수</dt>
        <dd>${search.matchCount}건</dd>
      </div>
      ${selection !== null && search.matchCount > 0 && html`
        <div>
          <dt>전체 일치 결과에서의 위치</dt>
          <dd>${selection.pageOffset + 1}–${pageEnd} / ${selection.eligibleMatches}건</dd>
        </div>
      `}
    </dl>
    ${selection !== null && (selection.pageOffset > 0 || afterPage > 0) && html`
      <div className="kpt-search-page">
        <div className="kpt-search-page-track" aria-hidden="true"
          style=${{ gridTemplateColumns: `${selection.pageOffset}fr ${search.matchCount}fr ${afterPage}fr` }}>
          <span></span><span></span><span></span>
        </div>
        <p className="kpt-search-page-labels">
          <span>앞 ${selection.pageOffset}건</span>
          <span>뒤 ${afterPage}건</span>
        </p>
      </div>
    `}
    ${exclusions.some(([, count]) => count > 0) && html`
      <dl className="kpt-input-memory-dates kpt-search-exclusions" aria-label="이번 검색의 보류와 제외">
        ${exclusions.map(([label, count]) => count > 0 && html`
          <div key=${label}><dt>${label}</dt><dd>${count}건</dd></div>
        `)}
      </dl>
    `}
    ${selection === null && search.truncated && html`<p className="kpt-formation-note">다음 페이지에 검색 결과가 더 있습니다.</p>`}
    ${!selection?.sourceUnverified && search.sourceIncomplete && html`
      <p className="kpt-formation-note">일부 원자료를 확인할 수 없어 관련 결과를 반환하지 못했습니다.</p>
    `}
  `
}

function ReadablePartBlock({ block, capturedReply, index }: {
  readonly block: ReadableBlock
  readonly capturedReply?: CapturedReply
  readonly index: number
}) {
  switch (block.kind) {
    case 'text':
      return html`<p className="kpt-input-excerpt">${block.text}</p>`
    case 'json':
      return html`<pre className="mono kpt-pre">${block.text}</pre>`
    case 'world-page':
      return html`
        <div className="kpt-input-memory">
          ${capturedReply && html`<${KeeperReplyWorldPage}
            key=${JSON.stringify([capturedReply.keeper, capturedReply.turnRef, capturedReply.replyId, index, block.page])}
            keeper=${capturedReply.keeper} turnRef=${capturedReply.turnRef} replyId=${capturedReply.replyId}
            index=${index} page=${block.page}
          />`}
          ${!capturedReply
            ? html`<pre className="mono kpt-pre">${block.text}</pre>`
            : block.page.kind === 'search' && html`
              <details className="kpt-world-wording-change">
                <summary>도구 응답 원문</summary>
                <pre className="mono kpt-pre">${block.text}</pre>
              </details>
            `}
        </div>
      `
    case 'world':
      return capturedReply !== undefined ? html`<${KeeperReplyWorldMemory}
        key=${JSON.stringify([capturedReply.keeper, capturedReply.turnRef, capturedReply.replyId, index, block.fact])}
        keeper=${capturedReply.keeper} turnRef=${capturedReply.turnRef} replyId=${capturedReply.replyId} index=${index} expected=${block.fact}
      />` : html`<pre className="mono kpt-pre">${block.text}</pre>`
    case 'memory': {
      const formation = capturedReply && block.retrievalId !== null
        ? { ...capturedReply, index, retrievalId: block.retrievalId }
        : null
      return html`
        <div className="kpt-input-memory">
          <span className="kpt-input-memory-label">${searchTitle(block.search)}</span>
          ${block.search !== null && html`<${CapturedSearchDetails} search=${block.search} />`}
          ${block.matches.length > 0 && html`<ol className="kpt-input-memory-matches" role="list" aria-label="기억 검색 반환 순서">
            ${block.matches.map((match, index) => {
              const label = matchLabel(block.search, index)
              return html`
                <li key=${index}>
                  ${label && html`<div className="kpt-input-memory-label">${label}</div>`}
                  <${MemorySearchMatch}
                    match=${match}
                    formation=${formation && hasSingleVersionInCapture(match, block) ? formation : null}
                  />
                </li>
              `
            })}
          </ol>`}
        </div>
      `
    }
  }
}

export function KeeperInputPartContent({ part, text, capturedReply, memorySearchToolUseId = null }: {
  readonly part: ProviderInputPart
  readonly text: string
  readonly capturedReply?: CapturedReply
  readonly memorySearchToolUseId?: string | null
}) {
  const role = part.kind === 'message' ? part.role : null
  const replyToolResult = role === 'tool' ? capturedReply : undefined
  const owner = replyToolResult ? memorySearchToolUseId : null
  const blocks = useMemo(() => readMessage(role, text, owner), [role, text, owner])
  if (blocks.length === 0) return html`<pre className="mono kpt-pre">${text}</pre>`

  return html`
    <div className="kpt-input-readable">
      ${blocks.map((block, index) => html`<${ReadablePartBlock}
        key=${index} block=${block} capturedReply=${replyToolResult} index=${part.index}
      />`)}
      <details className="kpt-input-original">
        <summary>캡처 원문</summary>
        <pre className="mono kpt-pre">${text}</pre>
      </details>
    </div>
  `
}
