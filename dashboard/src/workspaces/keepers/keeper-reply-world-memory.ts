import { html } from '../../lib/html'
import { useEffect, useId, useMemo, useState } from 'react'
import { decodeCapturedWorldFactVersion, type AutomaticWorldRecall, type CapturedWorldFactVersion } from '../../api/dashboard-provider-input'
import { isRecord } from '../../components/common/normalize'
import { apiGet } from '../../core/transport'
import { useMemoryDisclosure, type CapturedReply, type MemoryOpenRequest } from './keeper-reply-memory-formation'
import { WorldFactActions } from './keeper-reply-world-history'

export interface CapturedWorldFact extends CapturedWorldFactVersion {
  readonly claim: string
}

const SELECTION_LABELS = {
  current_decision: '현재 판단에 참고',
  comparison: '비교 자료로 참고',
} as const

type SelectionUse = keyof typeof SELECTION_LABELS
type AutomaticWorldFact = CapturedWorldFact & { readonly selectionUse: SelectionUse | undefined }

const WORLD_MEMORY_LABEL = '답변 당시 월드 메모리'
const WORLD_RECALL_LABEL = '답변에 자동 포함된 월드 메모리'

function decodeWorldFact(value: unknown): CapturedWorldFact | null {
  if (!isRecord(value) || typeof value.claim !== 'string' || !value.claim.trim()) return null
  const version = decodeCapturedWorldFactVersion(value)
  return version === null ? null : { ...version, claim: value.claim }
}

function sameWorldVersion(first: CapturedWorldFactVersion, second: CapturedWorldFactVersion): boolean {
  return first.factId === second.factId && first.revision === second.revision && first.updatedSeq === second.updatedSeq
}

function decodeLookup(payload: unknown): CapturedWorldFact | null {
  if (!isRecord(payload) || payload.ok !== true || payload.backend !== 'sqlite_wal_mvcc'
    || !isRecord(payload.workspace_memory) || payload.workspace_memory.found !== true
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

type ReplyLocation = Pick<CapturedReply, 'keeper' | 'turnRef' | 'replyId'>
type WorldSource =
  | { readonly kind: 'lookup'; readonly index: number; readonly expected: CapturedWorldFact }
  | { readonly kind: 'recall'; readonly index: number; readonly facts: readonly CapturedWorldFactVersion[] }

type WorldEvidence =
  | { readonly kind: 'lookup'; readonly fact: CapturedWorldFact }
  | { readonly kind: 'recall'; readonly facts: readonly AutomaticWorldFact[] }

type WorldRead =
  | { readonly kind: 'loading' }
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
  const facts = raw.facts
  if (raw.schema !== 'masc.reply-automatic-world-recall.v1' || !Array.isArray(facts)
    || facts.length !== source.facts.length) throw mismatch()
  return {
    kind: 'recall',
    facts: source.facts.map((expected, index) => {
      const rawFact: unknown = facts[index]
      if (!isRecord(rawFact)) throw mismatch()
      const fact = decodeWorldFact(rawFact)
      if (fact === null || !sameWorldVersion(expected, fact)) throw mismatch()
      const use = rawFact.selection_use
      if (use !== undefined && use !== 'current_decision' && use !== 'comparison') throw mismatch()
      return { ...fact, selectionUse: use }
    }),
  }
}

function WorldFactText({ fact, endpoint, turnRef, replyId, index, selectionUse }: {
  readonly fact: CapturedWorldFact
  readonly endpoint: string
  readonly turnRef: string
  readonly replyId?: string
  readonly index: number
  readonly selectionUse?: SelectionUse
}) {
  const claimId = useId()
  return html`
    <span className="kpt-input-memory-label tnum">
      버전 ${fact.revision}${selectionUse === undefined ? '' : ` · ${SELECTION_LABELS[selectionUse]}`}
    </span>
    <p className="kpt-input-excerpt" id=${claimId}>${fact.claim}</p>
    <${WorldFactActions} source=${{ endpoint, turnRef, replyId, index, fact }} claimId=${claimId} />
  `
}

function WorldCaptureReadout({ keeper, turnRef, replyId, source }: ReplyLocation & { readonly source: WorldSource }) {
  const [read, setRead] = useState<WorldRead>({ kind: 'loading' })
  const [attempt, setAttempt] = useState(0)
  const origin = source.kind === 'lookup' ? 'world_fact' : 'world_recall'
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
      setRead(result.ok ? { kind: 'ready', evidence: result.value } : { kind: 'unavailable', retryable: result.error.retryable })
    })
    return () => controller.abort()
  }, [endpoint, turnRef, replyId, source, attempt])

  switch (read.kind) {
    case 'loading':
      return html`<p className="kpt-formation-note" role="status">월드 메모리 기록을 확인하는 중…</p>`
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
      return html`
        <div className="kpt-input-memory">
          <ul className="kpt-input-memory-matches" role="list" aria-label="자동으로 포함된 공유 기억">
            ${evidence.facts.map(fact => html`
              <li key=${fact.factId} className="kpt-world-evidence">
                <${WorldFactText} fact=${fact} endpoint=${endpoint} turnRef=${turnRef} replyId=${replyId} index=${source.index}
                  selectionUse=${fact.selectionUse} />
              </li>
            `)}
          </ul>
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
  const label = source.kind === 'lookup' ? WORLD_MEMORY_LABEL : WORLD_RECALL_LABEL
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
