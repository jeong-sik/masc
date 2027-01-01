import { html } from '../../lib/html'
import { useEffect, useId, useMemo, useState } from 'react'
import type { AutomaticWorldRecall, CapturedWorldFactVersion } from '../../api/dashboard-provider-input'
import { isCount, isRecord } from '../../lib/type-guards'
import { parseUniqueJson } from '../../lib/json-unique'
import { SOURCE_GROUPS } from '../../lib/world-memory-sources'
import { apiGet } from '../../core/transport'
import { useMemoryDisclosure, type CapturedReply, type MemoryOpenRequest } from './keeper-reply-memory-formation'
import {
  consistentLinks, decodeWorldFact, distinctFact, recordedQuestion, ORIGINAL_STATES,
  type CapturedWorldFact, type PageFact, type QuestionPage,
} from './keeper-world-page'
import { WorldFactActions } from './keeper-reply-world-history'

const SELECTION_LABELS = {
  current_decision: '현재 판단에 참고',
  comparison: '비교 자료로 참고',
} as const

type SelectionUse = keyof typeof SELECTION_LABELS
type RecordedWorldFact = CapturedWorldFact & { readonly selectionUse: SelectionUse | undefined }

const WORLD_MEMORY_LABEL = '답변 당시 공유 기억'
const WORLD_RECALL_LABEL = '보관 입력의 자동 공유 기억'
const WORLD_SEARCH_LABEL = '공유 기억 검색 결과 대조'
const WORLD_QUESTION_LABEL = '공유 기억 질문 결과 대조'

function sameWorldVersion(first: CapturedWorldFactVersion, second: CapturedWorldFactVersion): boolean {
  return first.factId === second.factId && first.revision === second.revision && first.updatedSeq === second.updatedSeq
}

function decodeLookup(payload: unknown): CapturedWorldFact | null {
  if (!isRecord(payload) || payload.ok !== true || payload.backend !== 'sqlite_wal_mvcc'
    || !isRecord(payload.workspace_memory) || 'question' in payload.workspace_memory || payload.workspace_memory.found !== true
    || !Array.isArray(payload.workspace_memory.edges)) return null
  const fact = payload.workspace_memory.fact
  if (!isRecord(fact) || typeof fact.scope !== 'string'
    || (fact.lifecycle !== 'working' && fact.lifecycle !== 'consolidated' && fact.lifecycle !== 'canonical')) return null
  const scope = fact.scope.trim().toLowerCase()
  if (!scope || scope.startsWith('private:') || scope.startsWith('keeper:')) return null
  return decodeWorldFact(fact)
}

export function capturedWorldFact(block: Record<string, unknown>, toolText: unknown, toolCallId: string): CapturedWorldFact | null {
  if (block.is_error !== false || !toolCallId.trim() || block.tool_use_id !== toolCallId
    || (block.content_blocks !== undefined && block.content_blocks !== null)) return null
  const visible = decodeLookup(toolText)
  if (visible === null || block.tool_result_json == null) return visible
  const mirror = decodeLookup(block.tool_result_json)
  return mirror !== null && visible.claim === mirror.claim && sameWorldVersion(visible, mirror) ? visible : null
}

interface WordSearchPage {
  readonly kind: 'search'
  readonly query: string
  readonly allTermsCount: number | null
  readonly allTermsPositions: readonly number[] | undefined
  readonly facts: readonly (PageFact & {
    readonly position: number
    readonly matchedTerms: readonly string[] | undefined
  })[]
}

export type CapturedWorldPage = WordSearchPage | QuestionPage

// Only offer a comparison here. The server checks the actual assistant call
// and matching page before returning any history coordinates.
export function capturedWorldPage(
  block: Record<string, unknown>, payload: unknown, toolCallId: string,
): CapturedWorldPage | null {
  if (block.is_error !== false || !toolCallId.trim() || block.tool_use_id !== toolCallId
    || block.content_blocks != null || typeof block.content !== 'string'
    || !isRecord(payload) || payload.ok !== true || payload.backend !== 'sqlite_wal_mvcc'
    || !isRecord(payload.workspace_memory)) return null
  const page = payload.workspace_memory
  if (page.status !== 'available' || !Array.isArray(page.matches)) return null
  try {
    const exact = parseUniqueJson(block.content)
    if (block.tool_result_json != null && JSON.stringify(exact) !== JSON.stringify(block.tool_result_json)) return null
  } catch {
    return null
  }

  if ('question' in page) return recordedQuestion(payload)
  if (typeof page.query !== 'string' || !page.query.trim() || !isCount(page.total_matches)
    || page.matches.length > page.total_matches || page.truncated !== (page.matches.length < page.total_matches)) return null
  const all = page.all_terms_count
  if (all !== null && !isCount(all)) return null
  if (page.query_truncated !== (all === null) || (all !== null && all > page.total_matches)) return null
  const positions = page.all_terms_positions
  if (positions !== undefined) {
    if (!Array.isArray(positions) || all === null || positions.length > all
      || page.matches.length - positions.length > page.total_matches - all) return null
    let last = -1
    for (const position of positions) {
      if (!isCount(position) || position <= last || position >= page.matches.length) return null
      last = position
    }
  }
  const facts: Array<WordSearchPage['facts'][number]> = []
  const seen = new Set<string>()
  for (const [position, hit] of page.matches.entries()) {
    if (!isRecord(hit)) return null
    const terms = hit.matched_terms
    const full = positions === undefined ? all !== null && position < all : positions.includes(position)
    if (positions !== undefined && !full && terms === undefined) return null
    if (terms !== undefined && (all === null || full || !Array.isArray(terms)
      || !terms.every((word: unknown) => typeof word === 'string' && word.length !== 0))) return null
    if (hit.entry_type !== 'world_fact') {
      if ('conflicting_fact_ids' in hit || 'source_states' in hit || 'curator_sources' in hit) return null
      continue
    }
    const fact = distinctFact(hit, seen)
    if (fact === null) return null
    facts.push({ ...fact, position, matchedTerms: terms })
  }
  return facts.length === 0 || !consistentLinks(facts) ? null : {
    kind: 'search', query: page.query, facts, allTermsCount: all, allTermsPositions: positions,
  }
}

function sameItems(expected: readonly (string | number)[] | undefined, raw: unknown): boolean {
  if (expected === undefined) return raw === undefined
  return Array.isArray(raw) && raw.length === expected.length && expected.every((term, i) => raw[i] === term)
}

function matchLabel(page: WordSearchPage, index: number): string {
  const hit = page.facts[index]
  if (hit === undefined || page.allTermsCount === null) return '검색어가 잘려 전체 일치 여부 미확인'
  if (page.allTermsPositions?.includes(hit.position) ?? (hit.position < page.allTermsCount)) {
    return '제목·본문·분류에서 모든 검색어 일치'
  }
  if (hit.matchedTerms === undefined) return '검색어 일부 일치'
  if (hit.matchedTerms.length === 0) return '색인 일치 · 그대로 일치한 검색어 없음'
  return `검색어 일부 일치 · ${hit.matchedTerms.join(' · ')}`
}

type ReplyLocation = Pick<CapturedReply, 'keeper' | 'turnRef' | 'replyId'>
type WorldSource =
  | { readonly kind: 'lookup'; readonly index: number; readonly expected: CapturedWorldFact }
  | { readonly kind: 'recall'; readonly index: number; readonly facts: readonly CapturedWorldFactVersion[] }
  | ({ readonly index: number } & CapturedWorldPage)

type WorldEvidence =
  | { readonly kind: 'lookup'; readonly fact: CapturedWorldFact }
  | { readonly kind: 'recall' | 'search' | 'question'; readonly facts: readonly RecordedWorldFact[] }

type WorldRead =
  | { readonly kind: 'loading' }
  | { readonly kind: 'refused_search' }
  | { readonly kind: 'unavailable'; readonly retryable: boolean }
  | { readonly kind: 'ready'; readonly evidence: WorldEvidence }

function decodeEvidence(raw: unknown, turnRef: string, replyId: string | undefined, source: WorldSource): WorldEvidence {
  const mismatch = () => new Error('world memory evidence does not match the selected capture')
  if (!isRecord(raw) || raw.turn_ref !== turnRef || raw.reply_id !== replyId || raw.index !== source.index) throw mismatch()
  if (source.kind === 'lookup') {
    const fact = decodeWorldFact(raw.fact)
    if (raw.schema !== 'masc.reply-world-fact.v1' || fact === null || source.expected.claim !== fact.claim
      || !sameWorldVersion(source.expected, fact)) throw mismatch()
    return { kind: 'lookup', fact }
  }
  if (source.kind === 'search' && (raw.query !== source.query || raw.all_terms_count !== source.allTermsCount
    || !sameItems(source.allTermsPositions, raw.all_terms_positions))) {
    throw mismatch()
  }
  const facts = raw.facts
  if (source.kind === 'question' && (raw.question !== source.question || raw.read_count !== source.readCount
    || raw.left_since_count !== source.leftSinceCount || 'query' in raw || 'all_terms_count' in raw
    || 'all_terms_positions' in raw)) throw mismatch()
  const schema = {
    search: 'masc.reply-world-search.v1',
    question: 'masc.reply-world-question.v1',
    recall: 'masc.reply-automatic-world-recall.v1',
  }[source.kind]
  if (raw.schema !== schema || !Array.isArray(facts)
    || facts.length !== source.facts.length) throw mismatch()
  return {
    kind: source.kind,
    facts: source.facts.map((expected, index) => {
      const rawFact: unknown = facts[index]
      if (!isRecord(rawFact)) throw mismatch()
      const fact = decodeWorldFact(rawFact)
      if (fact === null || !sameWorldVersion(expected, fact)) throw mismatch()
      if (source.kind === 'search' || source.kind === 'question') {
        const row = source.facts[index]
        if (row === undefined || !sameItems(row.conflictingFactIds, rawFact.conflicting_fact_ids)
          || row.curatorSources !== rawFact.curator_sources
          || !sameItems(row.sourceStates, rawFact.source_states)) throw mismatch()
      }
      if (source.kind === 'search') {
        const hit = source.facts[index]
        if (rawFact.selection_use !== undefined || hit === undefined ||
          hit.claim !== fact.claim || hit.position !== rawFact.position ||
          !sameItems(hit.matchedTerms, rawFact.matched_terms)) throw mismatch()
        return { ...fact, selectionUse: undefined }
      }
      if (source.kind === 'question') {
        if (source.facts[index]?.claim !== fact.claim || 'selection_use' in rawFact
          || 'position' in rawFact || 'matched_terms' in rawFact) throw mismatch()
        return { ...fact, selectionUse: undefined }
      }
      const use = rawFact.selection_use
      if (use !== undefined && use !== 'current_decision' && use !== 'comparison') throw mismatch()
      return { ...fact, selectionUse: use }
    }),
  }
}

interface PageTarget {
  readonly number: number
  readonly claimId: string
}

function WorldObservations({ row, targets }: {
  readonly row: PageFact
  readonly targets: ReadonlyMap<string, PageTarget>
}) {
  const { sourceStates, curatorSources, conflictingFactIds = [] } = row
  const inside = conflictingFactIds.flatMap(id => targets.get(id) ?? []).sort((a, b) => a.number - b.number)
  const outside = conflictingFactIds.length - inside.length
  const originals = sourceStates?.map(state => ORIGINAL_STATES[state]).join(' · ')
  return html`
    ${conflictingFactIds.length > 0 && html`
      <div className="kpt-world-objection">
        <strong>당시 상반된 기록 ${conflictingFactIds.length.toLocaleString('ko-KR')}건</strong>
        ${inside.map(target => html`
          <button key=${target.claimId} className="btn-ghost kpt-formation-trigger" type="button"
            aria-describedby=${target.claimId} aria-controls=${target.claimId}
            onClick=${() => document.getElementById(target.claimId)?.focus()}>
            ${target.number}번 기억으로 이동
          </button>
        `)}
        ${outside > 0 && html`<span>이 결과에 본문이 없는 기록 ${outside.toLocaleString('ko-KR')}건</span>`}
      </div>
    `}
    ${(originals || curatorSources) && html`
      <p className="kpt-formation-note">
        ${originals && html`<span>당시 원본 · ${originals}</span>`}
        ${originals && curatorSources && html`<br />`}
        ${curatorSources && html`
          <span className=${curatorSources === 'in_conflict' ? 'kpt-world-disagreement' : undefined}>
            당시 출처 · ${SOURCE_GROUPS[curatorSources]}
          </span>
        `}
      </p>
    `}
  `
}

function WorldFactText({ fact, endpoint, turnRef, replyId, index, selectionUse, row, targets }: {
  readonly fact: CapturedWorldFact
  readonly endpoint: string
  readonly turnRef: string
  readonly replyId?: string
  readonly index: number
  readonly selectionUse?: SelectionUse
  readonly row?: PageFact
  readonly targets?: ReadonlyMap<string, PageTarget>
}) {
  const ownId = useId()
  const target = targets?.get(fact.factId)
  const claimId = target?.claimId ?? ownId
  return html`
    <span className="kpt-input-memory-label tnum">
      ${target && `기억 ${target.number} · `}버전 ${fact.revision}${selectionUse === undefined ? '' : ` · ${SELECTION_LABELS[selectionUse]}`}
    </span>
    <p className="kpt-input-excerpt" id=${claimId} tabIndex=${target ? -1 : undefined}>${fact.claim}</p>
    ${row && targets && html`<${WorldObservations} row=${row} targets=${targets} />`}
    <${WorldFactActions} source=${{ endpoint, turnRef, replyId, index, fact }} claimId=${claimId} />
  `
}

function QuestionSummary({ page }: { readonly page: QuestionPage }) {
  const picked = page.facts.length + page.leftSinceCount
  const note = page.readCount === 0 ? '이때 읽을 수 있는 공유 기억이 없었습니다.'
    : picked === 0 ? '모델이 이 질문에 맞는 기억을 고르지 않았습니다.'
    : page.facts.length === 0 ? '고른 기억을 다시 확인할 때 모두 읽을 수 없게 됐습니다.'
    : '다시 확인한 뒤 도구가 반환한 판본입니다. 답변에 쓰였는지는 알 수 없습니다.'
  return html`
    <p className="kpt-input-excerpt">${page.question}</p>
    <dl className="kpt-input-memory-dates" aria-label="공유 기억 질문 처리 내역">
      <div><dt>읽은 기억</dt><dd>${page.readCount.toLocaleString('ko-KR')}건</dd></div>
      <div><dt>모델이 선택</dt><dd>${picked.toLocaleString('ko-KR')}건</dd></div>
      <div><dt>재확인 중 제외</dt><dd>${page.leftSinceCount.toLocaleString('ko-KR')}건</dd></div>
      <div><dt>반환</dt><dd>${page.facts.length.toLocaleString('ko-KR')}건</dd></div>
    </dl>
    <p className="kpt-formation-note">${note}</p>
  `
}

function WorldCaptureReadout({ keeper, turnRef, replyId, source }: ReplyLocation & { readonly source: WorldSource }) {
  const listId = useId()
  const [read, setRead] = useState<WorldRead>({ kind: 'loading' })
  const [attempt, setAttempt] = useState(0)
  const origin = { lookup: 'world_fact', search: 'world_search', question: 'world_question', recall: 'world_recall' }[source.kind]
  const query = new URLSearchParams({ origin, turn_ref: turnRef, index: String(source.index) })
  if (replyId !== undefined) query.set('reply_id', replyId)
  const endpoint = `/api/v1/keepers/${encodeURIComponent(keeper)}/provider-input/memory-formation?${query}`

  useEffect(() => {
    const controller = new AbortController()
    void apiGet(endpoint, {
      signal: controller.signal,
      decode: raw => decodeEvidence(raw, turnRef, replyId, source),
    }).then((result) => {
      if (controller.signal.aborted) return
      if (result.ok) setRead({ kind: 'ready', evidence: result.value })
      else if ((source.kind === 'search' || source.kind === 'question') && result.error.status === 400) setRead({ kind: 'refused_search' })
      else setRead({ kind: 'unavailable', retryable: result.error.retryable })
    })
    return () => controller.abort()
  }, [endpoint, turnRef, replyId, source, attempt])

  switch (read.kind) {
    case 'loading':
      return html`<p className="kpt-formation-note" role="status">공유 기억 기록을 확인하는 중…</p>`
    case 'refused_search':
      return html`
        <p className="kpt-formation-note" role="alert">
          서버가 ${source.kind === 'question' ? '질문' : '검색'} 결과 대조 요청을 거절했습니다. 서버와 대시보드가 같은 버전인지 확인하세요.
        </p>
      `
    case 'unavailable':
      return html`
        <p className="kpt-formation-note" role="status">답변 당시 기록을 확인할 수 없습니다.</p>
        ${read.retryable && html`<button type="button" className="btn-ghost kpt-formation-trigger" onClick=${() => {
          setRead({ kind: 'loading' })
          setAttempt(value => value + 1)
        }}>다시 시도</button>`}
      `
    case 'ready': {
      const evidence = read.evidence
      if (evidence.kind === 'lookup') return html`
        <div className="kpt-input-memory kpt-world-evidence">
          <${WorldFactText} fact=${evidence.fact} endpoint=${endpoint} turnRef=${turnRef} replyId=${replyId} index=${source.index} />
        </div>
      `
      const page = source.kind === 'search' || source.kind === 'question' ? source : undefined
      const targets = new Map<string, PageTarget>()
      if (page?.facts.some(row => row.conflictingFactIds?.length)) {
        page.facts.forEach((row, i) => targets.set(row.factId, { number: i + 1, claimId: `${listId}-claim-${i}` }))
      }
      return html`
        <div className="kpt-input-memory">
          ${source.kind === 'search' && html`
            <p className="kpt-formation-note">“${source.query}” 검색 결과로 보관된 공유 기억입니다. 판단에 사용했는지는 알 수 없습니다.</p>
          `}
          ${source.kind === 'question' && html`<${QuestionSummary} page=${source} />`}
          ${evidence.facts.length > 0 && html`<ul className="kpt-input-memory-matches" role="list"
            aria-label=${source.kind === 'search' ? '검색으로 받은 공유 기억'
              : source.kind === 'question' ? '질문으로 받은 공유 기억' : '자동으로 불러온 공유 기억'}>
            ${evidence.facts.map((fact, position) => html`
              <li key=${fact.factId} className="kpt-world-evidence">
                ${source.kind === 'search' && html`<div className="kpt-input-memory-label">${matchLabel(source, position)}</div>`}
                <${WorldFactText} fact=${fact} endpoint=${endpoint} turnRef=${turnRef} replyId=${replyId} index=${source.index}
                  selectionUse=${fact.selectionUse} row=${page?.facts[position]} targets=${targets} />
              </li>
            `)}
          </ul>`}
        </div>
      `
    }
  }
}

function WorldEvidenceDisclosure({ keeper, turnRef, replyId, source, openRequest }: ReplyLocation & {
  readonly source: WorldSource
  readonly openRequest?: MemoryOpenRequest
}) {
  const regionId = useId()
  const { trigger, open, toggle } = useMemoryDisclosure(openRequest)
  const label = { lookup: WORLD_MEMORY_LABEL, search: WORLD_SEARCH_LABEL, question: WORLD_QUESTION_LABEL, recall: WORLD_RECALL_LABEL }[source.kind]
  return html`
    <div className="kpt-world-evidence-disclosure">
      <button ref=${trigger} type="button" className="btn-ghost kpt-formation-trigger"
        aria-expanded=${open} aria-controls=${regionId} onClick=${toggle}
      >${label}</button>
      <div id=${regionId} hidden=${!open} className="kpt-formation-detail" role="region" aria-label=${label}>
        ${open && html`<${WorldCaptureReadout} keeper=${keeper} turnRef=${turnRef} replyId=${replyId} source=${source} />`}
      </div>
    </div>
  `
}

export function KeeperReplyWorldMemory({ keeper, turnRef, replyId, index, expected }: ReplyLocation & {
  readonly index: number
  readonly expected: CapturedWorldFact
}) {
  const { factId, claim, revision, updatedSeq } = expected
  const source = useMemo<WorldSource>(
    () => ({ kind: 'lookup', index, expected: { factId, claim, revision, updatedSeq } }),
    [index, factId, claim, revision, updatedSeq],
  )
  return html`<${WorldEvidenceDisclosure} keeper=${keeper} turnRef=${turnRef} replyId=${replyId} source=${source} />`
}

export function KeeperReplyWorldPage({ keeper, turnRef, replyId, index, page }: ReplyLocation & {
  readonly index: number
  readonly page: CapturedWorldPage
}) {
  const source = useMemo<WorldSource>(() => ({ index, ...page }), [index, page])
  return html`<${WorldEvidenceDisclosure} keeper=${keeper} turnRef=${turnRef} replyId=${replyId} source=${source} />`
}

export function KeeperAutomaticWorldRecall({ keeper, turnRef, replyId, recall, openRequest }: ReplyLocation & {
  readonly recall: AutomaticWorldRecall
  readonly openRequest?: MemoryOpenRequest
}) {
  const source = useMemo<WorldSource>(
    () => ({ kind: 'recall', index: recall.partIndex, facts: recall.facts }),
    [recall],
  )
  return html`<${WorldEvidenceDisclosure} key=${JSON.stringify([keeper, turnRef, replyId, recall])}
    keeper=${keeper} turnRef=${turnRef} replyId=${replyId} source=${source} openRequest=${openRequest}
  />`
}
