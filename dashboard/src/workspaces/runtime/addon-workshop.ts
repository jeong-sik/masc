import { useId, useLayoutEffect, useMemo, useRef, useState, type FormEvent, type KeyboardEvent, type ReactNode, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import { formatTimestampKo } from '../../lib/format-time'
import { ModelWaitNotice } from './addon-host-status'
import { costNote, matchesQuestion, sameTopic, steps, submissionNote, workshopRuns, type Progress, type WorkshopRun } from './addon-workshop-model'
import { BriefEditor, BriefSummary, PlanReader, briefProblem, freshBrief, preparedBrief } from './addon-workshop-brief'
import { WorkshopFollowUp } from './addon-workshop-followup'
import { HoldRunOrder } from './addon-workshop-replan'
import { WorkshopJournal } from './addon-workshop-journal'
import { catalogOf, sameBrief, type Brief, type Catalog } from './addon-workshop-contract'
import { requestKey, useQuestionRequest, useWriting, type Draft, type QuestionTarget } from './addon-workshop-request'
import { LibraryPanel, libraryOf, matches, type Library } from './addon-library'
import { ShelfPanel, shelfOf } from './addon-shelf'
import './addon-workshop.css'
import { OriginalPreview, WorkshopDeliverySteps, WorkshopLinks, WorkshopPreviews } from './addon-workshop-preview'
import type { LaneAddonAskRow, LaneAddonInstanceRow } from './types'
import { addonAskKey } from './addon-asks-read'
import { askCardId, focusAskCard } from './addon-ask-focus'
import { configurationOf } from './addon-rack'
import { Connections, type ConnectionTarget } from './addon-setup'

const stepNames = { intake: '접수', plan: '기획', make: '제작', review: '검수', result: '결과' }
const stageNames = { waiting: '대기', assigned: '배정됨', processing: '처리 중', checking: '검수 중',
  repair: '수정 중', blocked: '확인 필요', closed: '작업 종료' }
const milestones = { started: '접수', review: '검수', repair: '수정', filed: '결과' }
const deliveries = { pending: '알림 대기', reserved: '발송 확인 전', queued: '전송 대기열 접수', posted: '발송 확인' }

function statusLabel({ step, kind, delivery, modelWait }: Progress) {
  if (modelWait) return modelWait.atRisk ? '기한 초과 위험' : modelWait.label
  if (kind !== 'checking') return stageNames[kind]
  if (step === 'plan') return '조사·설계 검토 중'
  if (step === 'make') return '초안 검사 중'
  if (step === 'review' && delivery) return delivery.gate === 'passed' ? '완성본 검수 중' : '자동 검사 중'
  return stageNames[kind]
}

export type WorkshopReply = 'choose' | 'choose_local' | 'visibility' | 'directions'

/** The message shown before answering is only a promise made by this
 * revision of the worker. Never infer it from a label or a question ID. */
export function workshopReply(ask: LaneAddonAskRow, run: WorkshopRun): WorkshopReply | undefined {
  const { progress } = run
  const [q] = ask.questions
  if (!progress.saveAndPause || ask.ask_id !== progress.askId || ask.keeper || ask.study
    || ask.questions.length !== 1 || !q || q.mode !== 'single') return
  const ids = q.choices.map(choice => choice.choiceId)
  const has = (...expected: string[]) => ids.length === expected.length && expected.every(id => ids.includes(id))
  if (q.questionId === 'approach' && progress.plans?.choice === null && has('recommended', 'alternative'))
    return progress.delivery?.service === 'enabled' ? 'choose' : 'choose_local'
  if (q.questionId !== 'visibility' || progress.step !== 'result' || progress.delivery?.service !== 'enabled') return
  if (has('public', 'private')) return 'visibility'
  return progress.controls?.canCompare && has('public', 'private', 'compare') ? 'directions' : undefined
}

interface Decision {
  readonly run: WorkshopRun
  readonly original?: WorkshopRun
  readonly reply?: WorkshopReply
  readonly anchor: string
}
type Decisions = ReadonlyMap<string, Decision>

type AnswerWorker = Pick<LaneAddonInstanceRow, 'instance_id' | 'addon_id'>

/** Questions and observations can refresh on either side of a worker replacement. */
export function matchesAnswerWorker(ask: LaneAddonAskRow, worker?: AnswerWorker): boolean {
  return (ask.addon_id === undefined || ask.addon_id === worker?.addon_id)
    && (ask.answer_instance_id === undefined || ask.answer_instance_id === worker?.instance_id)
}

/** Bind a live card only to one explicitly identified run of this installation. Two runs may have identical titles. */
export function workshopDecisions(
  installation: string, asks: readonly LaneAddonAskRow[], runs: readonly WorkshopRun[], worker?: AnswerWorker,
): Decisions {
  const matches = new Map<string, WorkshopRun | null>()
  for (const run of runs) {
    const key = run.progress.askId
    if (key) matches.set(key, matches.has(key) ? null : run)
  }
  const decisions = new Map<string, Decision>()
  for (const ask of asks) {
    if (!matchesAnswerWorker(ask, worker)) continue
    const run = matches.get(ask.ask_id)
    if (run?.progress.plans?.choice === null) {
      const [q] = ask.questions
      if (ask.questions.length !== 1 || q?.questionId !== 'approach' || q.mode !== 'single' || q.choices.length !== 2
        || !['recommended', 'alternative'].every(id => q.choices.some(c => c.choiceId === id))) continue
    }
    if (run && ask.declaration_id === installation) {
      // A shared title is insufficient to link two private pages. Both
      // observations must identify one another, on this installation.
      const originalId = run.progress.original?.run
      const original = originalId && originalId !== run.id && run.progress.plans?.originalMove && run.progress.plans.choice === null
        ? runs.find(item => item.id === originalId && item.progress.comparisonRun === run.id
          && (item.progress.preview || (item.progress.opinionSaved && item.progress.journal))
          && !item.progress.deliveryConflict && !item.progress.deliveryUnreadable)
        : undefined
      decisions.set(ask.ask_id, { run, original, reply: workshopReply(ask, run), anchor: askCardId(ask) })
    }
  }
  return decisions
}

function RunHistory({ rounds }: Pick<Progress, 'rounds'>) {
  if (!rounds?.length) return null
  return html`
    <details className="lw-rounds">
      <summary>검사와 검수 이력</summary>
      <ol>${rounds.map((row, index) => html`
        <li key=${index} data-passed=${row.ok}>
          <span>${row.kind === 'gate' ? '자동 검사' : '완성본 검수'}</span>
          <b>${row.ok ? '통과' : '수정 요청'}</b>
          <small>${row.ok ? row.steps > 0 && `${row.steps}개 항목` : row.failed > 0 && `${row.failed}개 항목`}</small>
        </li>`)}
      </ol>
    </details>`
}

interface WorkshopTarget extends QuestionTarget {
  readonly wiring?: ConnectionTarget
  readonly decisions?: Decisions
  readonly catalog?: Catalog | null
  readonly library?: Library | null
}
function MoreForRun({ target, run, subject, progress }: { target: WorkshopTarget; run: string; subject: string; progress: Progress }) {
  const { journal, controls, brief, plans, awaiting } = progress
  // The run still owns its question when the list of open questions is unavailable.
  const installation = configurationOf(target.instance)
  const askKey = progress.askId && installation
    ? addonAskKey({ declaration_id: installation.id, ask_id: progress.askId }) : undefined
  const outlet = awaiting && target.catalog?.outlets.find(item => item.port === awaiting.port)
  const sameScope = progress.delivery?.service === (target.offer.scope === 'external_review_and_submit' ? 'enabled' : 'disabled')
  return html`
    ${awaiting && outlet && target.wiring && html`<${Connections} key=${JSON.stringify([run, outlet.port, awaiting.since, target.wiring])}
      epoch=${target.epoch} target=${target.wiring} outlets=${[outlet]} since=${awaiting.since} />`}
    ${plans && html`<details className="lw-plans">
      <summary>${plans.choice ? '선택한 기획 · ' + plans[plans.choice].label
        : plans.originalMove ? '원안과 두 기획의 차이' : '두 기획안과 추천 이유'}</summary>
      ${plans.originalMove && html`<p className="lw-original-move"><b>원안에서</b> ${plans.originalMove}</p>`}
      <div className="lw-pair">${(['recommended', 'alternative'] as const).map(id => html`
        <section className="lw-reader" key=${id} data-chosen=${id === plans.choice || undefined}>
          <small>${id === 'recommended' ? '추천' : '대안'}${id === plans.choice ? ' · 선택됨' : ''}</small>
          <b>${plans[id].label}</b>
          ${plans[id].move && html`<strong className="lw-move">${plans[id].move}</strong>`}
          <p>${plans[id].approach}</p>
          ${plans[id].reader && html`<${PlanReader} reader=${plans[id].reader}
            catalog=${target.catalog?.revision === brief?.revision ? target.catalog : null} />`}
        </section>`)}
      </div>
      <p>추천 이유 · ${plans.reason}</p>
    </details>`}
    ${brief && html`<details><summary>맡긴 조건과 이해 목표</summary>
      <${BriefSummary} brief=${brief} catalog=${target.catalog ?? null} library=${target.library ?? null} /></details>`}
    <${WorkshopFollowUp} target=${target} run=${run} subject=${subject} controls=${controls} sameScope=${sameScope}
      catalogRevision=${target.catalog?.revision}
      askKey=${askKey} journal=${journal} suggested=${progress.suggested} opinionSaved=${progress.opinionSaved} />
  `
}

export function observedWorkshop(id: string, coverage?: readonly Record<string, unknown>[]) {
  const observations = coverage?.filter(item => item.source_id === id && item.incarnation === id)
  return observations?.length === 1 && observations[0]?.complete === true
}

export function DecisionPreview({ target, run, original }: { target: WorkshopTarget; run: WorkshopRun; original?: WorkshopRun }) {
  return html`
    <${WorkshopPreviews} target=${target} runs=${original ? [run, original] : [run]} current=${run.id} progress=${run.progress}>
      <div className="lw-decision">
        ${original && html`<div className="lw-baseline">
          <span>원안 · ${run.progress.original?.title}</span>
          <${OriginalPreview} run=${original.id} progress=${original.progress} />
        </div>`}
        ${original?.progress.opinionSaved && original.progress.journal && run.progress.original && html`
          <${WorkshopJournal} key=${JSON.stringify([original.id, original.progress.journal, run.progress.original.attempt])}
            target=${target} run=${original.id} sequence=${original.progress.journal}
            opinionForAttempt=${run.progress.original.attempt} />`}
        <${WorkshopLinks} progress=${run.progress} run=${run.id} />
        <${RunHistory} rounds=${run.progress.rounds} />
        <${MoreForRun} target=${target} run=${run.id} subject=${questionTitle(run.topic)} progress=${run.progress} />
      </div>
    <//>`
}

function ProgressCard({ progress, target, run, subject, receiptId = run }: {
  progress: Progress; target: WorkshopTarget; run: string | null; subject: string; receiptId?: string | null
}) {
  const { discord, delivery } = progress
  const decision = progress.askId ? target.decisions?.get(progress.askId) : undefined
  return html`
    <section className="lw-progress" data-state=${progress.failed ? 'failed' : progress.modelWait?.atRisk ? 'blocked' : progress.kind} aria-label="진행 상황">
      <div className="lw-row" role="status" aria-live="polite" aria-atomic="true">
        <b>${progress.headline}</b>
        <span className="sr-only"> · 현재 단계 ${stepNames[progress.step]} · </span>
        <span className="lw-status">${statusLabel(progress)}</span>
      </div>
      ${delivery ? html`<${WorkshopDeliverySteps} delivery=${delivery} failed=${progress.failed} closed=${progress.kind === 'closed'} />`
      : progress.deliveryUnreadable ? html`<p className="lw-warning" role="status">업로드·게시 상태를 읽지 못했습니다.</p>`
      : html`<ol className="lw-steps" aria-label="현재 단계">
        ${steps.map((step, i) => html`
          <li key=${step} aria-current=${step === progress.step ? 'step' : undefined}>
            <span aria-hidden="true">${i + 1}</span>${stepNames[step]}
          </li>
        `)}
      </ol>`}
      ${progress.modelWait
        ? html`<${ModelWaitNotice} wait=${progress.modelWait} />`
        : html`<p>${progress.detail}</p>`}
      ${decision && decision.run.id === run && html`
        <button type="button" className="btn-primary lw-choose" aria-controls=${decision.anchor}
          onClick=${() => focusAskCard(decision.anchor)}>답변 선택하기 ↑</button>`}
      ${receiptId && (progress.deliveryUnreadable || progress.deliveryConflict) && html`
        <details><summary>서버 기록과 대조할 작업 번호</summary><code>${receiptId}</code></details>`}
      ${delivery?.service === 'disabled' && progress.kind !== 'closed' && html`
        <p className="lw-warning">이 작업은 서버 제출이 꺼져 있습니다. 진행 기록과 결과를 서버에 전송하지 않습니다.</p>`}
      <${WorkshopLinks} progress=${progress} run=${receiptId} />
      <${RunHistory} rounds=${progress.rounds} />
      ${run && html`<${MoreForRun} progress=${progress} run=${run} subject=${subject} target=${target} />`}
      ${discord && html`<p className="lw-delivery">Discord · ${milestones[discord.milestone]} ${deliveries[discord.delivery]}</p>`}
    </section>
  `
}

// Native details hide their contents without unmounting them. Closing either history level
// must release private records and cancel any read still in flight.
function HistoryDetails({ summary, children }: { summary: ReactNode; children: ReactNode }) {
  const [open, setOpen] = useState(false)
  const toggle = (event: SyntheticEvent<HTMLDetailsElement>) => {
    if (event.target === event.currentTarget) setOpen(event.currentTarget.open)
  }
  return html`<details onToggle=${toggle}>${summary}${open && children}</details>`
}

// The receipt and the confirmation always use the original text. Only a
// question already in the work list gets a short heading.
function questionTitle(topic: string) {
  return topic.trim().split(/\r?\n|(?<=[?？])\s+/u, 1)[0]!
}

function OriginalQuestion({ topic }: { topic: string }) {
  if (questionTitle(topic) === topic.trim()) return null
  return html`
    <details className="lw-original">
      <summary>질문 전체</summary>
      <p>${topic}</p>
    </details>
  `
}

// Keep the work number off unique summaries. The observation time changes
// on refresh and cannot distinguish two questions reliably.
function workNumbers(runs: readonly WorkshopRun[]) {
  const groups = new Map<string, string[]>()
  for (const { topic, progress, id } of runs) {
    const key = JSON.stringify([questionTitle(topic), progress.kind, progress.headline]).normalize('NFC').replace(/\s+/gu, ' ')
    const ids = groups.get(key)
    if (ids) ids.push(id)
    else groups.set(key, [id])
  }
  const labels = new Map<string, string>()
  for (const ids of groups.values()) {
    if (ids.length < 2) continue
    const ends = ids.map(id => Array.from(id).slice(-8).join(''))
    const distinct = new Set(ends).size === ends.length
    ids.forEach((id, i) => labels.set(id, distinct && ends[i] !== id ? `…${ends[i]}` : id))
  }
  return labels
}

function workSubject(topic: string, label: string | undefined) {
  const title = questionTitle(topic)
  return label ? `작업 ${label} · ${title}` : title
}

function WorkNumber({ label }: { label?: string }) {
  return label ? html`<small>작업 번호 · ${label}</small>` : null
}

function RunList({ runs, target, numbers }: {
  runs: readonly WorkshopRun[]; target: QuestionTarget; numbers: ReadonlyMap<string, string>
}) {
  return html`
    <ul className="lw-list lw-runs">
      ${runs.map(({ id, topic, progress }) => html`
        <li key=${id}>
          <${HistoryDetails} summary=${html`
            <summary className="lw-run-summary">
              <b>${questionTitle(topic)}</b>
              <small data-attention=${progress.failed || progress.kind === 'blocked' || progress.modelWait?.atRisk || undefined}>
                ${statusLabel(progress)} · ${progress.headline}${progress.preview && ' · 제작본 있음'}
              </small>
              <${WorkNumber} label=${numbers.get(id)} />
            </summary>
          `}>
            <${OriginalQuestion} topic=${topic} />
            <${ProgressCard} progress=${progress} target=${target} run=${id} subject=${workSubject(topic, numbers.get(id))} />
          <//>
        </li>
      `)}
    </ul>
  `
}

function RecentRuns({ runs, current, target }: { runs: readonly WorkshopRun[]; current: string | null; target: QuestionTarget }) {
  const [held, setHeld] = useState<{ order: Map<string, number>; featured?: string; editors: number } | null>(null)
  const others = runs.filter(run => run.id !== current)
  if (!others.length) return null
  if (held) others.sort((a, b) => (held.order.get(a.id) ?? Infinity) - (held.order.get(b.id) ?? Infinity))
  const numbers = workNumbers(others)
  const active = others.filter(run => run.progress.kind !== 'closed')
  const featured = current !== null ? null : held
    ? others.find(run => run.id === held.featured) : active[0] ?? others[0]
  function holdOrder() {
    setHeld(previous => previous ? { ...previous, editors: previous.editors + 1 }
      : { order: new Map(others.map((run, i) => [run.id, i])), featured: featured?.id, editors: 1 })
    return () => setHeld(previous => previous && previous.editors > 1 ? { ...previous, editors: previous.editors - 1 } : null)
  }
  const pending = active.filter(run => run !== featured)
  const closed = others.filter(run => run !== featured && run.progress.kind === 'closed')
  const saved = closed.filter(run => run.progress.preview).length
  return html`
    <${HoldRunOrder.Provider} value=${holdOrder}>
    <div className="lw-recent">
      ${featured && html`
        <div className="lw-row">
          <h3>${active.length ? '진행 중인 작업' : '최근 종료한 작업'}</h3>
          <small>${formatTimestampKo(featured.observedAt)} 기준</small>
        </div>
        <div key=${`topic:${featured.id}`}>
          <b className="lw-topic">${questionTitle(featured.topic)}</b>
          <${WorkNumber} label=${numbers.get(featured.id)} />
          <${OriginalQuestion} topic=${featured.topic} />
        </div>
        <${ProgressCard} key=${`progress:${featured.id}`} progress=${featured.progress} target=${target}
          run=${featured.id} subject=${workSubject(featured.topic, numbers.get(featured.id))} />
      `}
      ${pending.length > 0 && html`
        ${!featured && html`<h3>진행 중인 다른 작업</h3>`}
        <${RunList} numbers=${numbers} runs=${pending} target=${target} />
      `}
      ${closed.length > 0 && html`
        <${HistoryDetails} summary=${html`<summary>종료한 작업 ${closed.length}건${saved > 0 && ` · 제작본 ${saved}건`}</summary>`}>
          <${RunList} numbers=${numbers} runs=${closed} target=${target} />
        <//>
      `}
    </div>
    <//>
  `
}

interface Props extends QuestionTarget {
  readonly wiring?: ConnectionTarget
  readonly decisions?: Decisions
  readonly rows: readonly Record<string, unknown>[]
  readonly coverage?: readonly Record<string, unknown>[]
  readonly unavailable: string | null
  readonly showSettings: () => void
}
export function AddonWorkshop(props: Props) {
  return html`<${WorkshopSession} key=${requestKey(props)} ...${props} />`
}

function WorkshopSession(props: Props) {
  const inputId = useId()
  const textarea = useRef<HTMLTextAreaElement>(null)
  const confirm = useRef<HTMLHeadingElement>(null)
  const status = useRef<HTMLHeadingElement>(null)
  const { draft: writing, setDraft, pausedDrafts, setPausedDrafts, page, setPage, query, setQuery } = useWriting(props)
  const [reviewing, setReviewing] = useState(false)
  const { offer, instance, enabled } = props
  const library = useMemo(() => libraryOf(instance.instance_id, props.rows), [instance.instance_id, props.rows])
  const shelf = useMemo(() => shelfOf(instance.instance_id, props.rows), [instance.instance_id, props.rows])
  const { attempt, submit, reading, check, clear, unresolved, restore } = useQuestionRequest(props)
  const draft = writing.text
  const catalog = useMemo(() => offer.planning ? catalogOf(instance.instance_id, props.rows) : null,
    [offer.planning, instance.instance_id, props.rows])
  const brief = writing.brief ?? (!reviewing && catalog ? freshBrief(catalog) : undefined)
  const problem = brief ? briefProblem(brief, catalog) : null
  const count = offer.planning ? draft.length : Array.from(draft).length
  const canReview = enabled && draft.trim().length > 0 && count <= offer.max && !problem
  const observed = observedWorkshop(instance.instance_id, props.coverage)
  const runs = workshopRuns(instance.instance_id, props.rows, observed && !props.unavailable ? instance : undefined)
  const receipt = attempt?.receipt
  const runId = receipt?.state === 'confirmed' || receipt?.state === 'unknown' ? receipt.run : null
  const current = runId ? runs.find(row => row.id === runId) : undefined
  const conflict = !!current && !!attempt && !matchesQuestion(current, attempt.request)
  // A conflicting receipt cannot resolve the request. The same question's
  // local work can still be inspected without presenting a transfer or link.
  const localOnly = conflict && current && attempt && sameTopic(current.topic, attempt.request.action.topic) &&
    (current.progress.deliveryUnreadable || current.progress.deliveryConflict)
  const progress = conflict && !localOnly ? null : current?.progress ?? (receipt?.state === 'confirmed' ? receipt.archived : null)
  const ended = progress?.kind === 'closed'
  const recovered = receipt?.state === 'confirmed' && receipt.reused && receipt.ended
    && receipt.archived?.kind === 'closed' && !!receipt.archived.brief && !!receipt.archived.controls
  const editing = !attempt && !reviewing
  const browsing = page === 'library'
  const own = page === 'own'
  const sources = props.coverage?.filter(item => item.incarnation === library?.origin)
  const stale = library && (!sources || sources.length !== 1 || sources[0]?.complete !== true)
  // The snapshot also includes other installations and their input sources.
  // Only the host's status for this instance describes its last observation.
  const workshop: WorkshopTarget = { ...props, catalog, library, wiring: observed ? props.wiring : undefined, enabled: enabled && observed }
  const history = page === 'history'
  const composing = page === 'make'
  const related = library && draft.trim() && editing ? matches(library, draft).filter(item => item.href).slice(0, 3) : []
  const focusInput = useRef(false)
  useLayoutEffect(() => {
    if (composing && reviewing && !attempt) confirm.current?.focus()
    if (composing && editing && focusInput.current) {
      focusInput.current = false
      textarea.current?.focus()
    }
    if (attempt?.receipt.state === 'sending') status.current?.focus()
  }, [composing, editing, reviewing, attempt?.receipt.state])
  function edit(reset: boolean) {
    if (reset) {
      setDraft(pausedDrafts[0] ?? { text: '' })
      setPausedDrafts(pausedDrafts.slice(1))
    } else if (attempt) setDraft({ text: attempt.request.action.topic, brief: attempt.request.action.brief })
    clear(ended, conflict)
    focusInput.current = true
    setPage('make')
    setReviewing(false)
  }

  function swapDraft(next: Draft) {
    const same = (a: Draft, b: Draft) => a.text === b.text && sameBrief(a.brief, b.brief)
    setPausedDrafts(current => {
      const rest = current.filter(item => !same(item, next) && !same(item, writing))
      return (draft.trim() || writing.brief) && !same(next, writing) ? [...rest, writing] : rest
    })
    setDraft(next)
  }

  function receiptText() {
    if (conflict) return '작업 번호는 같지만 질문이나 제출 범위를 확인할 수 없습니다. 기존 요청을 먼저 확인해 주세요.'
    switch (receipt?.state) {
      case 'sending': return '접수 결과를 기다리고 있습니다.'
      case 'queued': return '서버가 요청을 받았습니다. Add-on이 처리할 차례를 기다립니다.'
      case 'running': return 'Add-on이 요청을 확인하고 있습니다. 아직 제작 시작은 확인되지 않았습니다.'
      case 'unverified': return '접수 응답을 확인하지 못했습니다. 같은 요청을 다시 보내지 않고 결과만 조회할 수 있습니다.'
      case 'unknown': return ended ? null : '접수 결과가 불분명합니다. 담당자가 작업 번호를 확인할 때까지 같은 질문을 다시 의뢰하지 마세요.'
      case 'rejected': return receipt.reason
      case 'confirmed': {
        if (receipt.reused) return '같은 질문의 기존 작업을 찾았습니다. 새로 의뢰하지 않았습니다.'
        if (progress) return null
        return receipt.ended ? '작업이 종료되었습니다. 자세한 결과를 확인해 주세요.' : '작업이 등록되었습니다. 진행 기록을 기다리고 있습니다.'
      }
      case undefined: return null
    }
  }
  const message = receiptText()
  const rejected = receipt?.state === 'rejected'
  function begin(topic: string) {
    swapDraft({ text: topic })
    focusInput.current = true
    setPage('make')
  }
  function workRecord(id: string) {
    const run = runs.find(item => item.id === id)
    return run ? html`
      <${HistoryDetails} summary=${html`<summary><span className="sr-only">${questionTitle(run.topic)} </span>작업 기록</summary>`}>
        <${OriginalQuestion} topic=${run.topic} />
        <${ProgressCard} progress=${run.progress} target=${workshop} run=${id} subject=${questionTitle(run.topic)} />
      <//>` : null
  }
  const pending = runs.filter(run => run.progress.kind !== 'closed').length
  return html`
    <section className="lw-shell" aria-label="질문 작업실" data-testid="addon-workshop">
      <${WorkshopPreviews} target=${props} current=${conflict ? null : runId} progress=${progress} runs=${runs}>
      <div className="lw-hero">
        <div className="lw-row">
          <div className="lw-name">${instance.title}
            <small data-disabled=${offer.scope === 'external_review_only' || undefined}>
              ${offer.scope === 'external_review_only' ? '새 의뢰 · 서버 제출 꺼짐' : '새 의뢰 · 서버 제출 켜짐'}
            </small>
          </div>
          <button type="button" className="lw-link" onClick=${props.showSettings}>${catalog?.outlets.length ? '담당 Keeper·연결 확인 ↓' : '연결과 설정 ↓'}</button>
        </div>
        <div role="group" aria-label="작업실 메뉴" className="lw-switch">
          ${(library || browsing) && html`<button type="button" aria-pressed=${browsing} onClick=${() => setPage('library')}>찾아보기</button>`}
          ${(shelf || own) && html`<button type="button" aria-pressed=${own} onClick=${() => setPage('own')}>내 페이지</button>`}
          <button type="button" aria-pressed=${composing}
            onClick=${() => setPage('make')}>${attempt ? '내 질문' : '새로 만들기'}</button>
          <button type="button" aria-pressed=${history} onClick=${() => setPage('history')}>진행 상황
            ${observed && pending > 0 && html`<span className="lw-count">${pending}</span>`}
          </button>
        </div>
        ${props.unavailable && html`<p className="lw-warning" role="status">${props.unavailable}</p>`}
        ${stale && (browsing || own || related.length > 0) && html`<p role="status" className="lw-warning">최근 문서를 모두 확인하지 못했습니다. 이전 목록을 표시합니다.</p>`}
        ${!browsing && !observed && (history || !attempt || !!current || (!library && runs.length > 0)) && html`
          <div className="lw-row">
            <p className="lw-warning" aria-live="polite">${runs.length
              ? '최신 작업 목록을 확인하지 못했습니다. 마지막으로 확인한 기록만 표시합니다.'
              : '작업 목록을 확인하지 못했습니다. 같은 질문을 다시 의뢰하기 전에 목록을 다시 읽어 주세요.'}</p>
            ${!history && html`<button type="button" className="btn-ghost" onClick=${props.refresh}>작업 목록 다시 불러오기</button>`}
          </div>`}
        ${browsing ? html`<${LibraryPanel} library=${library} query=${query} change=${setQuery}
          refresh=${props.refresh} draft=${enabled && editing ? begin : null} target=${props}
          select=${enabled && editing && brief && !problem ? (reference: string) => {
            setDraft({ text: draft, brief: { ...brief, reference } })
            focusInput.current = true
            setPage('make')
          } : null} />`
        : own ? html`<${ShelfPanel} shelf=${shelf} library=${library} target=${props} refresh=${props.refresh} detail=${workRecord} />`
        : history ? html`
          <div className="lw-row">
            <h2>진행 상황</h2>
            <button type="button" className="btn-ghost" onClick=${props.refresh}>다시 불러오기</button>
          </div>
          ${observed && runs.length > 0 ? html`<p>진행·확인 대기 ${pending}건 · 종료 ${runs.length - pending}건</p>`
            : observed && html`<p>이번 조회에 표시할 작업 기록이 없습니다.</p>`}
        ` : editing ? html`
          <form onSubmit=${(e: FormEvent) => {
            e.preventDefault()
            if (!canReview) return
            setDraft({ text: draft, brief: brief && preparedBrief(brief) })
            setReviewing(true)
          }}>
            <h2><label htmlFor=${inputId}>${offer.title}</label></h2>
            <div className="lw-row">
              <p>${offer.intro}</p>
              ${enabled && !draft && offer.example && Array.from(offer.example).length <= offer.max && html`
                <button type="button" className="lw-link" onClick=${() => {
                  setDraft({ ...writing, text: offer.example ?? '' })
                  textarea.current?.focus()
                }}>예시 질문 넣기</button>
              `}
            </div>
            ${pausedDrafts.map((item, index) => html`<button type="button" key=${index} className="lw-link" onClick=${() => {
              swapDraft(item)
              textarea.current?.focus()
            }}>작성하던 다른 질문 이어 쓰기 · ${item.text || '제작 설정'}</button>`)}
            <div className="lw-compose">
              <textarea id=${inputId} ref=${textarea} rows=${3} value=${draft} disabled=${!enabled}
                placeholder=${offer.example ?? '궁금한 내용을 입력하세요'} required
                aria-invalid=${count > offer.max} aria-describedby=${`${inputId}-hint`}
                onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => setDraft({ ...writing, text: e.currentTarget.value })}
                onKeyDown=${(e: KeyboardEvent<HTMLTextAreaElement>) => {
                  if (!isImeComposing(e) && !e.repeat && (e.metaKey || e.ctrlKey) && e.key === 'Enter' && canReview) {
                    e.preventDefault()
                    e.currentTarget.form?.requestSubmit()
                  }
                }} />
              ${related.length > 0 && html`<div className="lw-related">
                <small>이미 공개된 문서</small>
                ${related.map(item => html`<a key=${item.key} href=${item.href}
                  target="_blank" rel="noopener noreferrer">${item.title} ↗</a>`)}
              </div>`}
              ${offer.planning && !catalog && html`<p className="lw-warning" role="status">
                제작 선택지를 읽지 못했습니다. 기본 의뢰는 접수 후 기획안을 먼저 확인합니다.
              </p>`}
              ${catalog && brief && brief.revision === catalog.revision && html`
                <${BriefEditor} value=${brief} catalog=${catalog} library=${library} target=${props} disabled=${!enabled}
                  change=${(next: Brief) => setDraft({ text: draft, brief: next })} />
              `}
              ${problem && html`<p role="alert" className="lw-warning">${problem}</p>`}
              ${brief && brief.revision !== catalog?.revision && html`<div className="lw-stale">
                <${BriefSummary} brief=${brief} catalog=${null} library=${library} />
                <button type="button" className="btn-ghost" onClick=${() => setDraft({ text: draft })}>질문은 두고 제작 선택 초기화</button>
              </div>`}
              <div className="lw-row">
                <small id=${`${inputId}-hint`}>${count > offer.max
                  ? `${count - offer.max}자를 줄여 주세요.` : '다음 화면에서 비용과 제출 범위를 확인합니다.'}</small>
                <button type="submit" className="btn-primary" disabled=${!canReview}>의뢰 내용 확인 →</button>
              </div>
            </div>
          </form>
        ` : !attempt ? html`
          <section className="lw-confirm" aria-label="의뢰 확인">
            <h2 ref=${confirm} tabIndex=${-1}>이 질문으로 시작하시겠습니까?</h2>
            <b className="lw-topic">${draft.trim()}</b>
            ${brief && html`<${BriefSummary} brief=${brief} catalog=${catalog} library=${library} />`}
            ${problem && html`<p className="lw-warning" role="alert">${problem}</p>`}
            <div className="lw-scope"><strong>모델 비용</strong><p>${costNote}</p>
              <strong>제출과 공개</strong><p>${offer.planning && offer.scope === 'external_review_and_submit'
                ? '제작을 시작하면 제목과 작업 상태가 서버에 보이고, 반려 기록과 미리보기도 전송될 수 있습니다. 통과한 완성본과 조사·설계 자료는 관리자가 공개를 선택한 뒤 보냅니다.'
                : submissionNote(offer.scope)}</p>
              <strong>결과 받기</strong><p>이 작업실에서 확인합니다. Discord로는 보내지 않습니다.</p>
            </div>
            <div className="lw-row">
              <button type="button" className="btn-ghost" onClick=${() => edit(false)}>돌아가서 수정</button>
              <button type="button" className="btn-primary" disabled=${!canReview}
                onClick=${() => { if (canReview) void submit(draft, brief) }}>${offer.scope === 'external_review_and_submit' ? '비용·제출 동의하고 의뢰' : '비용 동의하고 의뢰'}</button>
            </div>
          </section>
        ` : html`
          <h2 ref=${status} tabIndex=${-1}>${rejected ? '의뢰 확인 필요' : '내가 맡긴 질문'}</h2>
          <b className="lw-topic">${attempt.request.action.topic}</b>
          <div role="status" aria-atomic="true">
            ${message && html`<p>${message}</p>`}
          </div>
          ${progress && html`<${ProgressCard} progress=${progress} target=${workshop} receiptId=${runId} subject=${questionTitle(attempt.request.action.topic)}
            run=${(current || recovered) && !conflict ? runId : null} />`}
          <details><summary>요청 번호 확인</summary><code>${attempt.request.request_id}</code>
            ${runId && html`<div>작업 <code>${runId}</code></div>`}
          </details>
          <div className="lw-row">
            ${receipt?.state !== 'sending' && !rejected && html`
              <button type="button" className="btn-ghost" onClick=${check} disabled=${reading}>
                ${reading ? '조회 중…' : '진행 상황 새로고침'}
              </button>
            `}
            ${receipt?.state !== 'sending' &&
              html`<button type="button" className="btn-primary"
                onClick=${() => edit(!rejected)}>${rejected ? '다시 확인하기' : '새 질문'}</button>`}
          </div>
        `}
      </div>
      ${!browsing && !own && editing && unresolved.length > 0 && html`<section className="lw-recent">
        <h3>접수 확인이 필요한 질문</h3>
        <ul className="lw-list">${unresolved.map(item => html`<li key=${item.request.request_id}>
          <button type="button" onClick=${() => {
            swapDraft({ text: item.request.action.topic, brief: item.request.action.brief })
            restore(item)
            setPage('make')
          }}>
            <span>${item.request.action.topic}</span>
            <small>기존 요청 확인 · ${item.request.request_id}</small>
          </button>
        </li>`)}</ul>
      </section>`}
      ${!browsing && !own && (history || !library) && html`<${RecentRuns} runs=${runs} current=${history ? null : runId} target=${workshop} />`}
      <//>
    </section>
  `
}
