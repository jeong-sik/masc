import { html } from '../../lib/html'
import { useEffect, useId, useLayoutEffect, useMemo, useRef, useState } from 'react'
import type { AutomaticMemoryDigest } from '../../api/dashboard-provider-input'
import { isRecord } from '../../components/common/normalize'
import { apiGet } from '../../core/transport'

export interface CapturedReply {
  readonly keeper: string
  readonly turnRef: string
  readonly replyId?: string
  readonly onOpenSourceTurn?: (turnRef: string) => void
}

type SearchIdentity = {
  readonly index: number
  readonly retrievalId: string
  readonly memoryId: string
  readonly factVersion: string
}

type FormationTarget = CapturedReply & SearchIdentity
type FormationSource = Pick<CapturedReply, 'keeper' | 'turnRef' | 'replyId'> & (
  | ({ readonly kind: 'search' } & SearchIdentity)
  | { readonly kind: 'automatic'; readonly digest: AutomaticMemoryDigest }
)

const EVENT_LABELS = {
  recorded: '기억에 기록',
  confirmed: '같은 내용 다시 확인',
  revised: '기억을 정정',
  merged: '기억을 합침',
} as const

interface FormationEvent {
  readonly kind: keyof typeof EVENT_LABELS
  readonly instant: Date
  readonly turnRefs: readonly string[]
}

interface Formation {
  readonly status: 'complete' | 'partial' | 'unavailable'
  readonly events: readonly FormationEvent[]
}

type FormationResult =
  | { readonly kind: 'search'; readonly formation: Formation }
  | { readonly kind: 'automatic'; readonly facts: readonly {
      readonly claim: string | null
      readonly formation: Formation
    }[] }

function isEventKind(value: unknown): value is FormationEvent['kind'] {
  return typeof value === 'string' && Object.hasOwn(EVENT_LABELS, value)
}

export function decodeChronology(raw: Record<string, unknown>): Formation {
  if ((raw.status !== 'complete' && raw.status !== 'partial' && raw.status !== 'unavailable') || !Array.isArray(raw.events)) {
    throw new Error('invalid memory formation chronology')
  }

  const events = raw.events.map((event: unknown): FormationEvent => {
    if (!isRecord(event)
      || !isEventKind(event.kind)
      || typeof event.at_unix !== 'number'
      || !Array.isArray(event.turn_refs)
      || !event.turn_refs.every((ref: unknown) => typeof ref === 'string' && ref.trim().length > 0)) {
      throw new Error('invalid memory formation event')
    }
    const instant = new Date(event.at_unix * 1000)
    if (!Number.isFinite(instant.getTime())) throw new Error('invalid memory formation date')
    return { kind: event.kind, instant, turnRefs: event.turn_refs }
  })

  return { status: raw.status, events: events.sort((a, b) => a.instant.getTime() - b.instant.getTime()) }
}

function decodeFormation(raw: unknown, source: FormationSource): FormationResult {
  if (!isRecord(raw) || raw.reply_id !== source.replyId) throw new Error('invalid memory formation response')
  if (source.kind === 'search') {
    if (raw.schema !== 'masc.reply-memory-formation.v1'
      || raw.retrieval_id !== source.retrievalId
      || raw.memory_id !== source.memoryId
      || raw.fact_version !== source.factVersion) {
      throw new Error('memory formation response does not match the selected capture')
    }
    return { kind: 'search', formation: decodeChronology(raw) }
  }
  const { partIndex, snapshotRevision, facts } = source.digest
  const received = raw.facts
  if (raw.schema !== 'masc.reply-automatic-memory-formation.v1'
    || raw.turn_ref !== source.turnRef
    || raw.part_index !== partIndex
    || raw.snapshot_revision !== snapshotRevision
    || !Array.isArray(received)
    || received.length !== facts.length) {
    throw new Error('automatic memory formation response does not match the selected capture')
  }
  return {
    kind: 'automatic',
    facts: facts.map((expected, index) => {
      const fact: unknown = received[index]
      if (!isRecord(fact)
        || fact.memory_id !== expected.memoryId
        || fact.fact_version !== expected.factVersion
        || (fact.claim !== null && typeof fact.claim !== 'string')) {
        throw new Error('automatic memory formation fact does not match the selected capture')
      }
      return { claim: fact.claim, formation: decodeChronology(fact) }
    }),
  }
}

function formationPath(source: FormationSource): string {
  const query = new URLSearchParams({ turn_ref: source.turnRef })
  if (source.replyId !== undefined) query.set('reply_id', source.replyId)
  if (source.kind === 'automatic') {
    query.set('origin', 'automatic_digest')
    query.set('index', String(source.digest.partIndex))
  } else {
    query.set('index', String(source.index))
    query.set('retrieval_id', source.retrievalId)
    query.set('memory_id', source.memoryId)
    query.set('fact_version', source.factVersion)
  }
  return `/api/v1/keepers/${encodeURIComponent(source.keeper)}/provider-input/memory-formation?${query}`
}

export const formationDay = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium' }).format
const TIME = new Intl.DateTimeFormat('ko-KR', {
  hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
})

export function FormationEventTime({ instant, day, showDay }: {
  readonly instant: Date
  readonly day: string
  readonly showDay: boolean
}) {
  const iso = instant.toISOString()
  const time = TIME.format(instant)
  return html`<time dateTime=${iso} title=${iso} aria-label=${`${day} ${time}`}>
    ${showDay && html`<span className="kpt-formation-day" aria-hidden="true">${day}</span>`}
    <span className="kpt-formation-time" aria-hidden="true">${time}</span>
  </time>`
}

export function FormationChronology({ formation, onOpenSourceTurn }: {
  readonly formation: Formation
  readonly onOpenSourceTurn?: CapturedReply['onOpenSourceTurn']
}) {
  let previousDay: string | null = null
  return html`
    ${formation.status === 'partial' && html`<p className="kpt-formation-note" role="status">형성 기록을 모두 확인할 수 없습니다.</p>`}
    ${formation.status === 'unavailable' && html`<p className="kpt-formation-note" role="status">이 기억의 형성 기록을 확인할 수 없습니다.</p>`}
    ${formation.status === 'complete' && formation.events.length === 0
      && html`<p className="kpt-formation-note" role="status">기록된 형성 사건이 없습니다.</p>`}
    ${formation.events.length > 0 && html`
      <ol className="kpt-formation-timeline" role="list" aria-label="기억 형성 연대기">
        ${formation.events.map(({ instant, kind, turnRefs }, index) => {
          const day = formationDay(instant)
          const dayChanged = day !== previousDay
          previousDay = day
          return html`
            <li key=${index} className="kpt-formation-event" data-event-kind=${kind} data-new-day=${dayChanged}>
              <${FormationEventTime} instant=${instant} day=${day} showDay=${dayChanged} />
              <div className="kpt-formation-event-body">
                <span>${EVENT_LABELS[kind]}</span>
                ${onOpenSourceTurn && turnRefs.length > 0 && html`
                  <div className="kpt-formation-sources">
                    ${turnRefs.map((turnRef, turnIndex) => html`
                      <button key=${turnRef} type="button" className="btn-ghost kpt-formation-source"
                        onClick=${() => onOpenSourceTurn(turnRef)}
                      >${turnRefs.length === 1 ? '근거 대화' : `근거 대화 ${turnIndex + 1}`}</button>
                    `)}
                  </div>
                `}
              </div>
            </li>
          `
        })}
      </ol>
    `}
  `
}

type FormationRead =
  | { readonly kind: 'loading' }
  | { readonly kind: 'failed' }
  | { readonly kind: 'ready'; readonly result: FormationResult }

function FormationReadout({ source, onOpenSourceTurn }: {
  readonly source: FormationSource
  readonly onOpenSourceTurn?: CapturedReply['onOpenSourceTurn']
}) {
  const [read, setRead] = useState<FormationRead>({ kind: 'loading' })
  const [attempt, setAttempt] = useState(0)

  useEffect(() => {
    const controller = new AbortController()
    void apiGet<FormationResult>(formationPath(source), {
      signal: controller.signal,
      decode: (raw) => decodeFormation(raw, source),
    }).then((result) => {
      if (controller.signal.aborted) return
      setRead(result.ok ? { kind: 'ready', result: result.value } : { kind: 'failed' })
    })
    return () => controller.abort()
  }, [source, attempt])

  if (read.kind === 'ready') {
    if (read.result.kind === 'search') return html`<${FormationChronology}
      formation=${read.result.formation} onOpenSourceTurn=${onOpenSourceTurn}
    />`
    return html`
      <ul className="kpt-formation-facts" role="list" aria-label="자동 기억의 형성 기록">
        ${read.result.facts.map(({ claim, formation }, index) => html`
          <li key=${index}>
            <p className="kpt-formation-claim">${claim ?? '내용을 확인할 수 없는 기억'}</p>
            <${FormationChronology} formation=${formation} onOpenSourceTurn=${onOpenSourceTurn} />
          </li>
        `)}
      </ul>
    `
  }
  if (read.kind === 'loading') return html`<p className="kpt-formation-note" role="status">형성 기록을 불러오는 중…</p>`
  return html`
    <p className="kpt-formation-note" role="alert">형성 기록을 읽지 못했습니다.</p>
    <button type="button" className="btn-ghost kpt-formation-trigger" onClick=${() => {
      setRead({ kind: 'loading' })
      setAttempt((value) => value + 1)
    }}>다시 시도</button>
  `
}

export interface MemoryOpenRequest {
  readonly index: number
}

export function useMemoryDisclosure(request?: MemoryOpenRequest) {
  const trigger = useRef<HTMLButtonElement>(null)
  const reached = useRef<MemoryOpenRequest | undefined>(undefined)
  const [open, setOpen] = useState(false)
  useEffect(() => {
    if (request !== undefined) setOpen(true)
  }, [request])
  useLayoutEffect(() => {
    if (!open || request === undefined || reached.current === request) return
    reached.current = request
    trigger.current?.focus({ preventScroll: true })
    trigger.current?.scrollIntoView?.({ block: 'start', behavior: 'instant' })
  }, [open, request])
  return { trigger, open, toggle: () => setOpen((current) => !current) }
}

function FormationDisclosure({ source, onOpenSourceTurn, openRequest }: {
  readonly source: FormationSource
  readonly onOpenSourceTurn?: CapturedReply['onOpenSourceTurn']
  readonly openRequest?: MemoryOpenRequest
}) {
  const regionId = useId()
  const { trigger, open, toggle } = useMemoryDisclosure(openRequest)
  return html`
    <div className="kpt-formation">
      <button
        ref=${trigger}
        type="button"
        className="btn-ghost kpt-formation-trigger"
        aria-expanded=${open}
        aria-controls=${regionId}
        onClick=${toggle}
      >형성 기록</button>
      <div id=${regionId} hidden=${!open} className="kpt-formation-detail">
        ${open && html`<${FormationReadout} source=${source} onOpenSourceTurn=${onOpenSourceTurn} />`}
      </div>
    </div>
  `
}

export function KeeperReplyMemoryFormation({ target }: { readonly target: FormationTarget }) {
  const { keeper, turnRef, replyId, index, retrievalId, memoryId, factVersion, onOpenSourceTurn } = target
  const source = useMemo<FormationSource>(
    () => ({ kind: 'search', keeper, turnRef, replyId, index, retrievalId, memoryId, factVersion }),
    [keeper, turnRef, replyId, index, retrievalId, memoryId, factVersion],
  )
  return html`<${FormationDisclosure} source=${source} onOpenSourceTurn=${onOpenSourceTurn} />`
}

export function KeeperAutomaticMemoryFormation({ capturedReply, digest, openRequest }: {
  readonly capturedReply: CapturedReply
  readonly digest: AutomaticMemoryDigest
  readonly openRequest?: MemoryOpenRequest
}) {
  const { keeper, turnRef, replyId, onOpenSourceTurn } = capturedReply
  const source = useMemo<FormationSource>(
    () => ({ kind: 'automatic', keeper, turnRef, replyId, digest }),
    [keeper, turnRef, replyId, digest],
  )
  return html`<${FormationDisclosure} source=${source} onOpenSourceTurn=${onOpenSourceTurn} openRequest=${openRequest} />`
}
