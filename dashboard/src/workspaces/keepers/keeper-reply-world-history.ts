import { html } from '../../lib/html'
import { useEffect, useId, useRef, useState, type SyntheticEvent } from 'react'
import { decodeCapturedWorldFactVersion, type CapturedWorldFactVersion } from '../../api/dashboard-provider-input'
import { isRecord } from '../../components/common/normalize'
import { apiGet } from '../../core/transport'
import { worldMemoryReplyHref } from '../../routes/world-memory-link'
import { formationDay, FormationEventTime } from './keeper-reply-memory-formation'
import { WorldPromotionSource } from './keeper-reply-world-promotion-source'

const LABEL = '형성 기록'
const ACTION_LABELS = { recorded: '최초 기록', revised: '변경', retracted: '철회' } as const

interface HistoryEvent {
  readonly seq: number
  readonly revision: number
  readonly instant: Date
  readonly action: keyof typeof ACTION_LABELS
  readonly keeperId: string | null
  readonly claim: string | null
  readonly sourceAvailable: boolean
}

interface FactHistory {
  readonly status: 'complete' | 'partial' | 'unavailable'
  readonly events: readonly HistoryEvent[]
}

interface HistorySource {
  readonly endpoint: string
  readonly turnRef: string
  readonly replyId?: string
  readonly index: number
  readonly fact: CapturedWorldFactVersion & { readonly claim: string }
}

function decodeHistory(raw: unknown, { turnRef, replyId, index, fact }: HistorySource): FactHistory {
  const mismatch = () => new Error('world memory history does not match the selected capture')
  const version = decodeCapturedWorldFactVersion(raw)
  if (!isRecord(raw) || raw.schema !== 'masc.reply-world-fact-history.v1' || raw.turn_ref !== turnRef || raw.reply_id !== replyId || raw.index !== index
    || version === null || version.factId !== fact.factId || version.revision !== fact.revision
    || version.updatedSeq !== fact.updatedSeq || !Array.isArray(raw.events)) throw mismatch()
  const { status } = raw
  if (status === 'unavailable' && raw.events.length === 0) return { status, events: [] }
  if (status !== 'complete' && status !== 'partial') throw mismatch()

  let previousSeq = 0
  let previousRevision = 0
  let answerVersionFound = false
  const events: HistoryEvent[] = []
  for (const event of raw.events) {
    if (!isRecord(event)) throw mismatch()
    const { seq, revision, at_unix: atUnix, action, lifecycle, actor, keeper_id: keeperId, claim } = event
    const sourceAvailable = event.source_available
    if (typeof seq !== 'number' || !Number.isSafeInteger(seq) || seq <= previousSeq
      || typeof revision !== 'number' || !Number.isSafeInteger(revision) || revision <= previousRevision
      || (status === 'complete' && revision !== previousRevision + 1)
      || typeof atUnix !== 'number' || !Number.isFinite(atUnix)
      || (action !== 'recorded' && action !== 'revised' && action !== 'retracted')
      || (lifecycle !== 'working' && lifecycle !== 'consolidated' && lifecycle !== 'canonical'
        && lifecycle !== 'superseded' && lifecycle !== 'molted')
      || typeof actor !== 'string' || (keeperId !== null && (typeof keeperId !== 'string' || !keeperId.trim()))
      || (sourceAvailable !== undefined && typeof sourceAvailable !== 'boolean')
      || (sourceAvailable === true && (keeperId === null || action === 'retracted'))
      || (claim !== null && (typeof claim !== 'string' || !claim.trim() || claim === fact.claim))) throw mismatch()
    const instant = new Date(atUnix * 1000)
    if (!Number.isFinite(instant.getTime())) throw mismatch()
    if (seq === fact.updatedSeq) {
      answerVersionFound = revision === fact.revision && claim === null && action !== 'retracted'
        && lifecycle !== 'superseded' && lifecycle !== 'molted'
    }
    previousSeq = seq
    previousRevision = revision
    events.push({ seq, revision, instant, action, keeperId, claim, sourceAvailable: sourceAvailable === true })
  }
  if (!answerVersionFound) throw mismatch()
  return { status, events }
}

type HistoryRead =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed'; readonly retryable: boolean }
  | { readonly kind: 'ready'; readonly history: FactHistory }

function WorldWordingChange({ previous, next, captured }: {
  readonly previous: HistoryEvent
  readonly next: HistoryEvent
  readonly captured: string
}) {
  const [open, setOpen] = useState(false)
  return html`
    <details className="kpt-world-wording-change" onToggle=${(event: SyntheticEvent) => {
      setOpen((event.currentTarget as HTMLDetailsElement).open)
    }}>
      <summary>문구 비교 <span className="tnum">${previous.revision} → ${next.revision}</span></summary>
      ${open && html`
        <dl aria-label="이전과 변경된 문구">
          <div><dt>버전 ${previous.revision}</dt><dd>${previous.claim ?? captured}</dd></div>
          <div><dt>버전 ${next.revision}</dt><dd>${next.claim ?? captured}</dd></div>
        </dl>
      `}
    </details>
  `
}

function WorldHistoryReadout({ source }: { readonly source: HistorySource }) {
  const [read, setRead] = useState<HistoryRead>({ kind: 'loading' })
  const [attempt, setAttempt] = useState(0)
  const answerEvent = useRef<HTMLLIElement>(null)
  const { endpoint, index, turnRef, replyId, fact } = source

  useEffect(() => {
    const controller = new AbortController()
    const query = new URLSearchParams({ view: 'history', fact_id: fact.factId })
    void apiGet(`${endpoint}&${query}`, {
      signal: controller.signal,
      decode: raw => decodeHistory(raw, { endpoint, index, turnRef, replyId, fact }),
    }).then(result => {
      if (controller.signal.aborted) return
      setRead(result.ok ? { kind: 'ready', history: result.value } : { kind: 'failed', retryable: result.error.retryable })
    })
    return () => controller.abort()
  }, [endpoint, index, turnRef, replyId, fact, attempt])

  if (read.kind === 'loading') return html`<p className="kpt-formation-note" role="status">형성 기록을 불러오는 중…</p>`
  if (read.kind === 'failed') return html`
    <p className="kpt-formation-note" role="status">형성 기록을 읽지 못했습니다.</p>
    ${read.retryable && html`<button type="button" className="btn-ghost kpt-formation-trigger" onClick=${() => {
      setRead({ kind: 'loading' })
      setAttempt(value => value + 1)
    }}>다시 시도</button>`}
  `
  if (read.history.status === 'unavailable') {
    return html`<p className="kpt-formation-note" role="status">이 기억의 형성 기록을 확인할 수 없습니다.</p>`
  }

  let previousDay: string | null = null
  let previousEvent: HistoryEvent | null = null
  return html`
    ${read.history.status === 'partial'
      && html`<p className="kpt-formation-note" role="status">확인된 기록만 표시합니다.</p>`}
    ${read.history.events.length > 1 && html`
      <button type="button" className="btn-ghost kpt-formation-source kpt-world-history-jump" onClick=${() => {
        answerEvent.current?.focus({ preventScroll: true })
        answerEvent.current?.scrollIntoView?.({ block: 'nearest', behavior: 'instant' })
      }}>답변 당시 버전으로 이동</button>
    `}
    <ol className="kpt-formation-timeline" role="list" aria-label="월드 메모리 형성 연대기">
      ${read.history.events.map(event => {
        const { seq, revision, instant, action, keeperId, claim, sourceAvailable } = event
        const day = formationDay(instant)
        const dayChanged = day !== previousDay
        const isAnswerVersion = seq === fact.updatedSeq
        const startsLaterVersions = previousEvent?.seq === fact.updatedSeq
        const consecutive = previousEvent?.revision === revision - 1
        const previousClaim = previousEvent?.claim
        const repeatsWording = consecutive && previousClaim === claim
        const revertedToAnswer = consecutive && previousClaim !== null && claim === null && !isAnswerVersion
        const wording = revertedToAnswer ? fact.claim : repeatsWording ? null : claim
        const change = consecutive && !repeatsWording ? previousEvent : null
        previousDay = day
        previousEvent = event
        return html`
          <li key=${seq} className="kpt-formation-event" data-event-kind=${action} data-new-day=${dayChanged}
            aria-current=${isAnswerVersion || undefined}
            tabIndex=${isAnswerVersion ? -1 : undefined} ref=${isAnswerVersion ? answerEvent : undefined}>
            ${startsLaterVersions && html`<p className="kpt-world-history-later">입력에 포함된 버전 이후</p>`}
            <${FormationEventTime} instant=${instant} day=${day} showDay=${dayChanged} />
            <div className="kpt-world-history-event-label">
              <span>${ACTION_LABELS[action]} · 버전 ${revision}</span>
              ${isAnswerVersion && html`<strong>이 답변에 포함</strong>`}
              ${keeperId !== null && html`<span className="kpt-world-history-keeper">Keeper ${keeperId}</span>`}
              ${wording !== null && html`<p className="kpt-world-history-claim">${wording}</p>`}
            </div>
            ${change && html`<${WorldWordingChange} previous=${change} next=${event} captured=${fact.claim} />`}
            ${sourceAvailable && keeperId !== null && html`
              <${WorldPromotionSource} endpoint=${endpoint} turnRef=${turnRef} replyId=${replyId} index=${index}
                fact=${fact} eventSeq=${seq} keeper=${keeperId} />`}
          </li>
        `
      })}
    </ol>
  `
}

export function WorldFactActions({ source, claimId }: {
  readonly source: HistorySource
  readonly claimId: string
}) {
  const regionId = useId()
  const [open, setOpen] = useState(false)
  const href = worldMemoryReplyHref(source.fact)
  return html`
    <div className="kpt-world-evidence-actions">
      <button type="button" className="btn-ghost kpt-formation-trigger"
        aria-expanded=${open} aria-controls=${regionId} aria-describedby=${claimId} onClick=${() => setOpen(!open)}
      >${LABEL}</button>
      <a className="kpt-formation-trigger" href=${href} aria-describedby=${claimId}>현재 월드 메모리에서 같은 기록 보기</a>
    </div>
    <div id=${regionId} hidden=${!open} role="region" aria-label=${LABEL} aria-describedby=${claimId}>
      ${open && html`<${WorldHistoryReadout} source=${source} />`}
    </div>
  `
}
