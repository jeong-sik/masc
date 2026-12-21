import { html } from '../../lib/html'
import { useEffect, useId, useRef, useState } from 'react'
import { decodeCapturedWorldFactVersion, type CapturedWorldFactVersion } from '../../api/dashboard-provider-input'
import { fetchKeeperTurnTranscript, isMemoryOsMemoryId, type TurnTranscript } from '../../api/dashboard-turn-records'
import { isRecord } from '../../components/common/normalize'
import { apiGet } from '../../core/transport'
import { decodeChronology, FormationChronology } from './keeper-reply-memory-formation'

interface SourceRequest {
  readonly endpoint: string
  readonly turnRef: string
  readonly replyId?: string
  readonly index: number
  readonly fact: CapturedWorldFactVersion
  readonly eventSeq: number
  readonly keeper: string
}

interface SourceFact {
  readonly key: string
  readonly claim: string | null
  readonly formation: ReturnType<typeof decodeChronology>
  readonly pinnedTurns: readonly string[]
}

function decodeSource(raw: unknown, { turnRef, replyId, index, fact, eventSeq, keeper }: SourceRequest): readonly SourceFact[] {
  const received = decodeCapturedWorldFactVersion(raw)
  if (!isRecord(raw) || raw.schema !== 'masc.reply-world-promotion-source.v1'
    || raw.turn_ref !== turnRef || raw.reply_id !== replyId || raw.index !== index || raw.event_seq !== eventSeq || raw.keeper_id !== keeper
    || received === null || received.factId !== fact.factId || received.revision !== fact.revision
    || received.updatedSeq !== fact.updatedSeq || !Array.isArray(raw.facts) || raw.facts.length === 0) {
    throw new Error('world memory source does not match the selected version')
  }
  return raw.facts.map((item: unknown) => {
    if (!isRecord(item) || !isMemoryOsMemoryId(item.memory_id) || !isMemoryOsMemoryId(item.fact_version)
      || (item.claim !== null && typeof item.claim !== 'string')
      || !Array.isArray(item.source_turn_refs)
      || !item.source_turn_refs.every((ref: unknown): ref is string => typeof ref === 'string' && ref.trim().length > 0)) {
      throw new Error('invalid world memory source fact')
    }
    const formation = decodeChronology(item)
    const liveTurns = new Set(formation.events.flatMap(event => event.turnRefs))
    return {
      key: `${item.memory_id}:${item.fact_version}`,
      claim: item.claim,
      formation,
      pinnedTurns: [...new Set(item.source_turn_refs)].filter(ref => !liveTurns.has(ref)),
    }
  })
}

const TRANSCRIPT_ROLE = { user: '요청', assistant: 'Keeper 응답', request_failure: '요청 실패' } as const

function SourceTranscript({ keeper, turnRef, onClose }: {
  readonly keeper: string
  readonly turnRef: string
  readonly onClose: () => void
}) {
  const headingId = useId()
  const panelRef = useRef<HTMLElement>(null)
  const [record, setRecord] = useState<TurnTranscript | 'failed' | null>(null)
  useEffect(() => {
    const controller = new AbortController()
    panelRef.current?.focus()
    void fetchKeeperTurnTranscript(keeper, turnRef, { signal: controller.signal }).then(
      (transcript) => { if (!controller.signal.aborted) setRecord(transcript) },
      () => { if (!controller.signal.aborted) setRecord('failed') },
    )
    return () => controller.abort()
  }, [keeper, turnRef])
  return html`
    <section ref=${panelRef} className="kpt-world-source-transcript" aria-labelledby=${headingId} tabIndex="-1">
      <div className="kpt-world-source-heading">
        <strong id=${headingId}>원자료 대화 · ${keeper}</strong>
        <button type="button" className="btn-ghost kpt-formation-trigger" onClick=${onClose}>대화 닫기</button>
      </div>
      ${record === null
        ? html`<p className="kpt-formation-note" role="status">대화를 불러오는 중…</p>`
        : (record === 'failed' || !record.found
          ? html`<p className="kpt-formation-note" role="status">이 대화를 열 수 없습니다.</p>`
          : [...record.user, ...record.assistant].sort((a, b) => a.ts - b.ts).map((line, index) => html`
            <div key=${index} className="kpt-world-source-turn">
              <span>${TRANSCRIPT_ROLE[line.role]}</span>
              <p>${line.content}</p>
            </div>`))}
    </section>
  `
}

type SourceRead =
  | { readonly state: 'loading' }
  | { readonly state: 'failed'; readonly retryable: boolean }
  | { readonly state: 'ready'; readonly facts: readonly SourceFact[] }

function SourceDetails({ endpoint, turnRef, replyId, index, fact, eventSeq, keeper }: SourceRequest) {
  const [read, setRead] = useState<SourceRead>({ state: 'loading' })
  const [attempt, setAttempt] = useState(0)
  const [sourceTurn, setSourceTurn] = useState<string | null>(null)
  const sourceTrigger = useRef<HTMLElement | null>(null)
  const openSourceTurn = (ref: string) => {
    if (document.activeElement instanceof HTMLElement) sourceTrigger.current = document.activeElement
    setSourceTurn(ref)
  }
  const closeSourceTurn = () => {
    setSourceTurn(null)
    sourceTrigger.current?.focus()
  }

  useEffect(() => {
    const controller = new AbortController()
    const params = new URLSearchParams({
      view: 'source', fact_id: fact.factId, event_seq: String(eventSeq),
    })
    void apiGet(`${endpoint}&${params}`, {
      signal: controller.signal,
      decode: raw => decodeSource(raw, { endpoint, turnRef, replyId, index, fact, eventSeq, keeper }),
    }).then(result => {
      if (controller.signal.aborted) return
      setRead(result.ok ? { state: 'ready', facts: result.value }
        : { state: 'failed', retryable: result.error.retryable })
    })
    return () => controller.abort()
  }, [endpoint, turnRef, replyId, index, fact, eventSeq, keeper, attempt])

  if (read.state === 'loading') return html`<p className="kpt-formation-note" role="status">승격 근거를 불러오는 중…</p>`
  if (read.state === 'failed') return html`
    <p className="kpt-formation-note" role="status">승격 근거를 열 수 없습니다.</p>
    ${read.retryable && html`<button type="button" className="btn-ghost kpt-formation-trigger" onClick=${() => {
      setRead({ state: 'loading' })
      setAttempt(value => value + 1)
    }}>다시 시도</button>`}
  `
  return html`
    <ul className="kpt-formation-facts kpt-world-source-facts" role="list" aria-label="승격 당시 Keeper가 읽은 기억">
      ${read.facts.map(({ key, claim, formation, pinnedTurns }) => html`
        <li key=${key}>
          ${claim !== null && html`<p className="kpt-formation-claim">${claim}</p>`}
          <${FormationChronology} formation=${formation} onOpenSourceTurn=${openSourceTurn} />
          ${pinnedTurns.length > 0 && html`
            <div className="kpt-formation-sources">
              ${pinnedTurns.map((ref, index) => html`
                <button key=${ref} type="button" className="btn-ghost kpt-formation-source"
                  onClick=${() => openSourceTurn(ref)}>
                  ${pinnedTurns.length === 1 ? '보존된 원자료 대화' : `보존된 원자료 대화 ${index + 1}`}
                </button>`)}
            </div>`}
        </li>
      `)}
    </ul>
    ${sourceTurn !== null && html`<${SourceTranscript} key=${sourceTurn}
      keeper=${keeper} turnRef=${sourceTurn} onClose=${closeSourceTurn} />`}
  `
}

export function WorldPromotionSource(props: SourceRequest) {
  const id = useId()
  const [open, setOpen] = useState(false)
  return html`
    <div className="kpt-world-promotion-source">
      <button type="button" className="btn-ghost kpt-formation-trigger"
        aria-expanded=${open} aria-controls=${id} onClick=${() => setOpen(!open)}>승격 근거</button>
      <div id=${id} hidden=${!open} role="region" aria-label="승격 근거">
        ${open && html`<${SourceDetails} ...${props} />`}
      </div>
    </div>
  `
}
