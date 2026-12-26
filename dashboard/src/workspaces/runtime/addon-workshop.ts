import { useId, useLayoutEffect, useMemo, useRef, useState, type FormEvent, type ReactNode, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { formatTimestampKo } from '../../lib/format-time'
import { costNote, matchesQuestion, sameTopic, steps, submissionNote, workshopRuns, type Progress, type WorkshopRun } from './addon-workshop-model'
import { requestKey, useQuestionRequest, useWriting, type QuestionTarget } from './addon-workshop-request'
import { LibraryPanel, libraryOf, matches } from './addon-library'
import './addon-workshop.css'
import { WorkshopDeliverySteps, WorkshopLinks, WorkshopPreviews } from './addon-workshop-preview'
import type { LaneAddonAskRow } from './types'
import { addonAskKey } from './addon-asks-read'

const stepNames = { intake: '접수', plan: '기획', make: '제작', review: '검수', result: '결과' }
const stageNames = { waiting: '대기', assigned: '배정됨', processing: '처리 중', checking: '검수 중',
  repair: '수정 중', blocked: '확인 필요', closed: '작업 종료' }
const milestones = { started: '접수', review: '검수', repair: '수정', filed: '결과' }
const deliveries = { pending: '알림 대기', reserved: '발송 확인 전', queued: '전송 대기열 접수', posted: '발송 확인' }

function statusLabel({ step, kind, delivery }: Progress) {
  if (kind !== 'checking') return stageNames[kind]
  if (step === 'plan') return '조사·설계 검토 중'
  if (step === 'make') return '초안 검사 중'
  if (step === 'review' && delivery) return delivery.gate === 'passed' ? '완성본 검수 중' : '자동 검사 중'
  return stageNames[kind]
}

interface Decision {
  readonly run: WorkshopRun
  readonly anchor: string
}
type Decisions = ReadonlyMap<string, Decision>

/** Bind a live card only to one explicitly identified run of this installation. Two runs may have identical titles. */
export function workshopDecisions(installation: string, asks: readonly LaneAddonAskRow[], runs: readonly WorkshopRun[]): Decisions {
  const matches = new Map<string, WorkshopRun | null>()
  for (const run of runs) {
    const key = run.progress.askId
    if (key) matches.set(key, matches.has(key) ? null : run)
  }
  const decisions = new Map<string, Decision>()
  for (const ask of asks) {
    const run = matches.get(ask.ask_id)
    if (run && ask.declaration_id === installation) {
      decisions.set(ask.ask_id, { run, anchor: 'lw-ask-' + encodeURIComponent(addonAskKey(ask)) })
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

export function DecisionPreview({ target, run }: { target: QuestionTarget; run: WorkshopRun }) {
  return html`
    <${WorkshopPreviews} target=${target} runs=${[run]} current=${run.id} progress=${run.progress}>
      <div className="lw-decision">
        <${WorkshopLinks} progress=${run.progress} run=${run.id} />
        <${RunHistory} rounds=${run.progress.rounds} />
      </div>
    <//>`
}

function ProgressCard({ progress, target, run }: {
  progress: Progress; target: QuestionTarget & { decisions?: Decisions }; run: string | null
}) {
  const { discord, delivery } = progress
  const decision = progress.askId ? target.decisions?.get(progress.askId) : undefined
  const showDecision = (anchor: string) => {
    const card = document.getElementById(anchor)
    card?.focus({ preventScroll: true })
    card?.scrollIntoView({ block: 'center' })
  }
  return html`
    <section className="lw-progress" data-state=${progress.failed ? 'failed' : progress.kind} aria-label="진행 상황">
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
      <p>${progress.detail}</p>
      ${decision && decision.run.id === run && html`
        <button type="button" className="btn-primary lw-choose" aria-controls=${decision.anchor}
          onClick=${() => showDecision(decision.anchor)}>답변 선택하기 ↑</button>`}
      ${run && (progress.deliveryUnreadable || progress.deliveryConflict) && html`
        <details><summary>서버 기록과 대조할 작업 번호</summary><code>${run}</code></details>`}
      ${delivery?.service === 'disabled' && progress.kind !== 'closed' && html`
        <p className="lw-warning">이 작업은 서버 제출이 꺼져 있습니다. 진행 기록과 결과를 서버에 전송하지 않습니다.</p>`}
      <${WorkshopLinks} progress=${progress} run=${run} />
      <${RunHistory} rounds=${progress.rounds} />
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
              <small data-attention=${progress.failed || progress.kind === 'blocked' || undefined}>
                ${statusLabel(progress)} · ${progress.headline}${progress.preview && ' · 제작본 있음'}
              </small>
              <${WorkNumber} label=${numbers.get(id)} />
            </summary>
          `}>
            <${OriginalQuestion} topic=${topic} />
            <${ProgressCard} progress=${progress} target=${target} run=${id} />
          <//>
        </li>
      `)}
    </ul>
  `
}

function RecentRuns({ runs, current, target }: { runs: readonly WorkshopRun[]; current: string | null; target: QuestionTarget }) {
  const others = runs.filter(run => run.id !== current)
  if (!others.length) return null
  const numbers = workNumbers(others)
  const active = others.filter(run => run.progress.kind !== 'closed')
  const featured = current === null ? active[0] ?? others[0] : null
  const pending = active.filter(run => run !== featured)
  const closed = others.filter(run => run !== featured && run.progress.kind === 'closed')
  const saved = closed.filter(run => run.progress.preview).length
  return html`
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
        <${ProgressCard} key=${`progress:${featured.id}`} progress=${featured.progress} target=${target} run=${featured.id} />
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
  `
}

interface Props extends QuestionTarget {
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
  const { draft, setDraft, pausedDrafts, setPausedDrafts, page, setPage, query, setQuery } = useWriting(props)
  const [reviewing, setReviewing] = useState(false)
  const { offer, instance, enabled } = props
  const library = useMemo(() => libraryOf(instance.instance_id, props.rows), [instance.instance_id, props.rows])
  const { attempt, submit, reading, check, clear, unresolved, restore } = useQuestionRequest(props)
  const count = Array.from(draft).length
  const canReview = enabled && draft.trim().length > 0 && count <= offer.max
  const runs = workshopRuns(instance.instance_id, props.rows)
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
  const editing = !attempt && !reviewing
  const browsing = page === 'library'
  const sources = props.coverage?.filter(item => item.incarnation === library?.origin)
  const stale = library && (!sources || sources.length !== 1 || sources[0]?.complete !== true)
  // The snapshot also includes other installations and their input sources.
  // Only the host's status for this instance describes its last observation.
  const observations = props.coverage?.filter(item =>
    item.source_id === instance.instance_id && item.incarnation === instance.instance_id)
  const observed = observations?.length === 1 && observations[0]?.complete === true
  const history = page === 'history'
  const composing = !browsing && !history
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
      setDraft(pausedDrafts[0] ?? '')
      setPausedDrafts(pausedDrafts.slice(1))
    } else if (attempt) setDraft(attempt.request.action.topic)
    clear(ended, conflict)
    focusInput.current = true
    setPage('make')
    setReviewing(false)
  }

  function swapDraft(next: string) {
    setPausedDrafts(current => [...new Set([...current, draft])].filter(text => text.trim() && text !== next))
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
    swapDraft(topic)
    focusInput.current = true
    setPage('make')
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
          <button type="button" className="lw-link" onClick=${props.showSettings}>연결과 설정 ↓</button>
        </div>
        <div role="group" aria-label="작업실 메뉴" className="lw-switch">
          ${(library || browsing) && html`<button type="button" aria-pressed=${browsing} onClick=${() => setPage('library')}>찾아보기</button>`}
          <button type="button" aria-pressed=${composing}
            onClick=${() => setPage('make')}>${attempt ? '내 질문' : '새로 만들기'}</button>
          <button type="button" aria-pressed=${history} onClick=${() => setPage('history')}>진행 상황
            ${observed && pending > 0 && html`<span className="lw-count">${pending}</span>`}
          </button>
        </div>
        ${props.unavailable && html`<p className="lw-warning" role="status">${props.unavailable}</p>`}
        ${stale && (browsing || related.length > 0) && html`<p role="status" className="lw-warning">최근 문서를 모두 확인하지 못했습니다. 이전 목록을 표시합니다.</p>`}
        ${!browsing && !observed && (history || !attempt || !!current || (!library && runs.length > 0)) && html`
          <div className="lw-row">
            <p className="lw-warning" aria-live="polite">${runs.length
              ? '최신 작업 목록을 확인하지 못했습니다. 마지막으로 확인한 기록만 표시합니다.'
              : '작업 목록을 확인하지 못했습니다. 같은 질문을 다시 의뢰하기 전에 목록을 다시 읽어 주세요.'}</p>
            ${!history && html`<button type="button" className="btn-ghost" onClick=${props.refresh}>작업 목록 다시 불러오기</button>`}
          </div>`}
        ${browsing ? html`<${LibraryPanel} library=${library} query=${query} change=${setQuery}
          refresh=${props.refresh} draft=${enabled && editing ? begin : null} />`
        : history ? html`
          <div className="lw-row">
            <h2>진행 상황</h2>
            <button type="button" className="btn-ghost" onClick=${props.refresh}>다시 불러오기</button>
          </div>
          ${observed && runs.length > 0 ? html`<p>진행·확인 대기 ${pending}건 · 종료 ${runs.length - pending}건</p>`
            : observed && html`<p>이번 조회에 표시할 작업 기록이 없습니다.</p>`}
        ` : editing ? html`
          <form onSubmit=${(e: FormEvent) => { e.preventDefault(); if (canReview) setReviewing(true) }}>
            <h2><label htmlFor=${inputId}>${offer.title}</label></h2>
            <div className="lw-row">
              <p>${offer.intro}</p>
              ${enabled && !draft && offer.example && Array.from(offer.example).length <= offer.max && html`
                <button type="button" className="lw-link" onClick=${() => {
                  setDraft(offer.example ?? '')
                  textarea.current?.focus()
                }}>예시 질문 넣기</button>
              `}
            </div>
            ${pausedDrafts.map(text => html`<button type="button" key=${text} className="lw-link" onClick=${() => {
              swapDraft(text)
              textarea.current?.focus()
            }}>작성하던 다른 질문 이어 쓰기 · ${text}</button>`)}
            <div className="lw-compose">
              <textarea id=${inputId} ref=${textarea} rows=${3} value=${draft} disabled=${!enabled}
                placeholder=${offer.example ?? '궁금한 내용을 입력하세요'} required
                aria-invalid=${count > offer.max} aria-describedby=${`${inputId}-hint`}
                onInput=${(e: SyntheticEvent<HTMLTextAreaElement>) => setDraft(e.currentTarget.value)} />
              ${related.length > 0 && html`<div className="lw-related">
                <small>이미 공개된 문서</small>
                ${related.map(item => html`<a key=${item.key} href=${item.href}
                  target="_blank" rel="noopener noreferrer">${item.title} ↗</a>`)}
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
            <div className="lw-scope"><strong>모델 비용</strong><p>${costNote}</p>
              <strong>제출과 공개</strong><p>${submissionNote(offer.scope)}</p>
              <strong>결과 받기</strong><p>이 작업실에서 확인합니다. Discord로는 보내지 않습니다.</p>
            </div>
            <div className="lw-row">
              <button type="button" className="btn-ghost" onClick=${() => edit(false)}>돌아가서 수정</button>
              <button type="button" className="btn-primary" disabled=${!canReview}
                onClick=${() => void submit(draft)}>${offer.scope === 'external_review_and_submit' ? '비용·제출 동의하고 의뢰' : '비용 동의하고 의뢰'}</button>
            </div>
          </section>
        ` : html`
          <h2 ref=${status} tabIndex=${-1}>${rejected ? '의뢰 확인 필요' : '내가 맡긴 질문'}</h2>
          <b className="lw-topic">${attempt.request.action.topic}</b>
          <div role="status" aria-atomic="true">
            ${message && html`<p>${message}</p>`}
          </div>
          ${progress && html`<${ProgressCard} progress=${progress} target=${props} run=${runId} />`}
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
      ${!browsing && editing && unresolved.length > 0 && html`<section className="lw-recent">
        <h3>접수 확인이 필요한 질문</h3>
        <ul className="lw-list">${unresolved.map(item => html`<li key=${item.request.request_id}>
          <button type="button" onClick=${() => {
            swapDraft(item.request.action.topic)
            restore(item)
            setPage('make')
          }}>
            <span>${item.request.action.topic}</span>
            <small>기존 요청 확인 · ${item.request.request_id}</small>
          </button>
        </li>`)}</ul>
      </section>`}
      ${!browsing && (history || !library) && html`<${RecentRuns} runs=${runs} current=${history ? null : runId} target=${props} />`}
      <//>
    </section>
  `
}
