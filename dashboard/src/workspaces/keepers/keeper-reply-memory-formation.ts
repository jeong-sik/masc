import { html } from 'htm/preact'
import { useEffect, useId, useState } from 'preact/hooks'
import { isRecord } from '../../components/common/normalize'
import { apiGet } from '../../core/transport'

export interface CapturedReply {
  readonly keeper: string
  readonly turnRef: string
  readonly onOpenSourceTurn?: (turnRef: string) => void
}

type FormationTarget = CapturedReply & {
  readonly index: number
  readonly retrievalId: string
  readonly memoryId: string
  readonly factVersion: string
}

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

function isEventKind(value: unknown): value is FormationEvent['kind'] {
  return typeof value === 'string' && Object.hasOwn(EVENT_LABELS, value)
}

function decodeFormation(raw: unknown, target: Pick<FormationTarget, 'retrievalId' | 'memoryId' | 'factVersion'>): Formation {
  if (!isRecord(raw)
    || raw.schema !== 'masc.reply-memory-formation.v1'
    || raw.retrieval_id !== target.retrievalId
    || raw.memory_id !== target.memoryId
    || raw.fact_version !== target.factVersion
    || (raw.status !== 'complete' && raw.status !== 'partial' && raw.status !== 'unavailable')
    || !Array.isArray(raw.events)) {
    throw new Error('memory formation response does not match the selected capture')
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

function formationPath(target: FormationTarget): string {
  const query = new URLSearchParams({
    turn_ref: target.turnRef,
    index: String(target.index),
    retrieval_id: target.retrievalId,
    memory_id: target.memoryId,
    fact_version: target.factVersion,
  })
  return `/api/v1/keepers/${encodeURIComponent(target.keeper)}/provider-input/memory-formation?${query}`
}

const DAY = new Intl.DateTimeFormat('ko-KR', { dateStyle: 'medium' })
const TIME = new Intl.DateTimeFormat('ko-KR', {
  hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
})

function FormationChronology({ formation, onOpenSourceTurn }: {
  readonly formation: Formation
  readonly onOpenSourceTurn?: CapturedReply['onOpenSourceTurn']
}) {
  let previousDay: string | null = null
  return html`
    ${formation.status === 'partial' && html`<p class="kpt-formation-note" role="status">형성 기록을 모두 확인할 수 없어요.</p>`}
    ${formation.status === 'unavailable' && html`<p class="kpt-formation-note" role="status">이 기억의 형성 기록을 확인할 수 없어요.</p>`}
    ${formation.status === 'complete' && formation.events.length === 0
      && html`<p class="kpt-formation-note" role="status">기록된 형성 사건이 없어요.</p>`}
    ${formation.events.length > 0 && html`
      <ol class="kpt-formation-timeline" role="list" aria-label="기억 형성 연대기">
        ${formation.events.map(({ instant, kind, turnRefs }, index) => {
          const day = DAY.format(instant)
          const dayChanged = day !== previousDay
          previousDay = day
          const iso = instant.toISOString()
          return html`
            <li key=${index} class="kpt-formation-event" data-new-day=${dayChanged}>
              <time datetime=${iso} title=${iso} aria-label=${`${day} ${TIME.format(instant)}`}>
                ${dayChanged && html`<span class="kpt-formation-day" aria-hidden="true">${day}</span>`}
                <span class="kpt-formation-time" aria-hidden="true">${TIME.format(instant)}</span>
              </time>
              <div class="kpt-formation-event-body">
                <span>${EVENT_LABELS[kind]}</span>
                ${onOpenSourceTurn && turnRefs.length > 0 && html`
                  <div class="kpt-formation-sources">
                    ${turnRefs.map((turnRef, turnIndex) => html`
                      <button key=${turnRef} type="button" class="btn-ghost kpt-formation-source"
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
  | { readonly kind: 'ready'; readonly formation: Formation }

function FormationReadout({ target }: { readonly target: FormationTarget }) {
  const [read, setRead] = useState<FormationRead>({ kind: 'loading' })
  const [attempt, setAttempt] = useState(0)
  const path = formationPath(target)
  const { retrievalId, memoryId, factVersion } = target

  useEffect(() => {
    const controller = new AbortController()
    void apiGet<Formation>(path, {
      signal: controller.signal,
      decode: (raw) => decodeFormation(raw, { retrievalId, memoryId, factVersion }),
    }).then((result) => {
      if (controller.signal.aborted) return
      setRead(result.ok ? { kind: 'ready', formation: result.value } : { kind: 'failed' })
    })
    return () => controller.abort()
  }, [path, retrievalId, memoryId, factVersion, attempt])

  if (read.kind === 'ready') return html`<${FormationChronology}
    formation=${read.formation} onOpenSourceTurn=${target.onOpenSourceTurn}
  />`
  if (read.kind === 'loading') return html`<p class="kpt-formation-note" role="status">형성 기록을 불러오는 중…</p>`
  return html`
    <p class="kpt-formation-note" role="alert">형성 기록을 읽지 못했어요.</p>
    <button type="button" class="btn-ghost kpt-formation-trigger" onClick=${() => {
      setRead({ kind: 'loading' })
      setAttempt((value) => value + 1)
    }}>다시 시도</button>
  `
}

export function KeeperReplyMemoryFormation({ target }: { readonly target: FormationTarget }) {
  const regionId = useId()
  const [open, setOpen] = useState(false)
  return html`
    <div class="kpt-formation">
      <button
        type="button"
        class="btn-ghost kpt-formation-trigger"
        aria-expanded=${open}
        aria-controls=${regionId}
        onClick=${() => setOpen(!open)}
      >형성 기록</button>
      <div id=${regionId} hidden=${!open} class="kpt-formation-detail">
        ${open && html`<${FormationReadout} target=${target} />`}
      </div>
    </div>
  `
}
