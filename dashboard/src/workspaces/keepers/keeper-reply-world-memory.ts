import { html } from 'htm/preact'
import { useEffect, useId, useState } from 'preact/hooks'
import { isRecord } from '../../components/common/normalize'
import { apiGet } from '../../core/transport'
import type { CapturedReply } from './keeper-reply-memory-formation'

export interface CapturedWorldFact {
  readonly factId: string
  readonly claim: string
  readonly revision: number
  readonly updatedSeq: number
}

const WORLD_FACT_ID = /^(?:wf-[0-9a-f]{24}|wf_syn_[0-9a-f]{16})$/
const WORLD_MEMORY_LABEL = '답변 당시 월드 메모리'

function isSequence(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value > 0
}

function decodeWorldFact(value: unknown): CapturedWorldFact | null {
  if (!isRecord(value) || typeof value.fact_id !== 'string' || !WORLD_FACT_ID.test(value.fact_id)
    || typeof value.claim !== 'string' || !value.claim.trim()
    || !isSequence(value.revision) || !isSequence(value.updated_seq)) return null
  return { factId: value.fact_id, claim: value.claim, revision: value.revision, updatedSeq: value.updated_seq }
}

function sameWorldFact(first: CapturedWorldFact, second: CapturedWorldFact): boolean {
  return first.factId === second.factId && first.claim === second.claim
    && first.revision === second.revision && first.updatedSeq === second.updatedSeq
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
  return mirror !== null && sameWorldFact(visible, mirror) ? visible : null
}

type WorldCapture = Pick<CapturedReply, 'keeper' | 'turnRef'> & {
  readonly index: number
  readonly expected: CapturedWorldFact
}

type WorldRead =
  | { readonly kind: 'loading' }
  | { readonly kind: 'unavailable'; readonly retryable: boolean }
  | { readonly kind: 'ready'; readonly fact: CapturedWorldFact }

function decodeEvidence(raw: unknown, turnRef: string, index: number, expected: CapturedWorldFact): CapturedWorldFact {
  if (isRecord(raw) && raw.schema === 'masc.reply-world-fact.v1' && raw.turn_ref === turnRef && raw.index === index) {
    const fact = decodeWorldFact(raw.fact)
    if (fact !== null && sameWorldFact(expected, fact)) return fact
  }
  throw new Error('world memory evidence does not match the selected capture')
}

function WorldCaptureReadout({ keeper, turnRef, index, expected }: WorldCapture) {
  const { factId, claim, revision, updatedSeq } = expected
  const [read, setRead] = useState<WorldRead>({ kind: 'loading' })
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    const controller = new AbortController()
    const query = new URLSearchParams({ origin: 'world_fact', turn_ref: turnRef, index: String(index) })
    void apiGet(`/api/v1/keepers/${encodeURIComponent(keeper)}/provider-input/memory-formation?${query}`, {
      signal: controller.signal,
      decode: raw => decodeEvidence(raw, turnRef, index, { factId, claim, revision, updatedSeq }),
    }).then((result) => {
      if (controller.signal.aborted) return
      setRead(result.ok ? { kind: 'ready', fact: result.value } : { kind: 'unavailable', retryable: result.error.retryable })
    })
    return () => controller.abort()
  }, [keeper, turnRef, index, factId, claim, revision, updatedSeq, attempt])

  switch (read.kind) {
    case 'loading':
      return html`<p class="kpt-formation-note" role="status">월드 메모리 기록을 확인하는 중…</p>`
    case 'unavailable':
      return html`
        <p class="kpt-formation-note" role="status">답변 당시 기록을 확인할 수 없어요.</p>
        ${read.retryable && html`<button type="button" class="btn-ghost kpt-formation-trigger" onClick=${() => {
          setRead({ kind: 'loading' })
          setAttempt(value => value + 1)
        }}>다시 시도</button>`}
      `
    case 'ready': {
      const href = `#/knowledge/memory?${new URLSearchParams({ claim: read.fact.factId })}`
      return html`
        <div class="kpt-input-memory kpt-world-evidence">
          <span class="kpt-input-memory-label tnum">${`버전 ${read.fact.revision}`}</span>
          <p class="kpt-input-excerpt">${read.fact.claim}</p>
          <a class="kpt-formation-trigger" href=${href}>현재 월드 메모리에서 같은 기록 보기</a>
        </div>
      `
    }
  }
}

export function KeeperReplyWorldMemory({ keeper, turnRef, index, expected }: WorldCapture) {
  const regionId = useId()
  const [open, setOpen] = useState(false)
  return html`
    <div class="kpt-world-evidence-disclosure">
      <button type="button" class="btn-ghost kpt-formation-trigger"
        aria-expanded=${open} aria-controls=${regionId} onClick=${() => setOpen(!open)}
      >${WORLD_MEMORY_LABEL}</button>
      <div id=${regionId} hidden=${!open} class="kpt-formation-detail" role="region" aria-label=${WORLD_MEMORY_LABEL}>
        ${open && html`<${WorldCaptureReadout} keeper=${keeper} turnRef=${turnRef} index=${index} expected=${expected} />`}
      </div>
    </div>
  `
}
