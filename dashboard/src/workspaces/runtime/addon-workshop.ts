import { useId, useLayoutEffect, useMemo, useRef, useState, type FormEvent, type ReactNode, type RefObject, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { formatTimestampKo } from '../../lib/format-time'
import { costNote, matchesQuestion, steps, submissionNote, workshopRuns, type Progress, type WorkshopRun } from './addon-workshop-model'
import { requestKey, useQuestionRequest, useWriting, type QuestionTarget } from './addon-workshop-request'
import { LibraryPanel, libraryOf, matches } from './addon-library'
import './addon-workshop.css'

const stepNames = { intake: '접수', plan: '기획', make: '제작', review: '검수', result: '결과' }
const stageNames = { waiting: '대기', assigned: '배정됨', processing: '처리 중', checking: '검수 중',
  repair: '수정 중', blocked: '확인 필요', closed: '작업 종료' }
const milestones = { started: '접수', review: '검수', repair: '수정', filed: '결과' }
const deliveries = { pending: '알림 대기', reserved: '발송 확인 전', queued: '전송 대기열 접수', posted: '발송 확인' }

export function WorkshopDetails({ folded, settings, panel, guide, power, children }: {
  readonly folded: boolean
  readonly settings: boolean
  readonly panel: RefObject<HTMLDetailsElement | null>
  readonly guide: ReactNode
  readonly power: ReactNode
  readonly children: ReactNode
}) {
  if (!folded && !settings) return children
  const advanced = html`
    <details className=${settings ? 'lw-guide lw-advanced' : 'lw-advanced'}>
      <summary>고급 설정과 실행 기록</summary>
      <div className="lw-stack">${children}</div>
    </details>
  `
  if (settings) return advanced
  return html`
    <details className="lw-guide" ref=${panel}>
      <summary>연결과 설정</summary>
      <div className="lw-shell">
        ${guide}
        ${power}
        ${advanced}
      </div>
    </details>
  `
}

function ProgressCard({ progress }: { readonly progress: Progress }) {
  const discord = progress.discord
  return html`
    <section className="lw-progress" data-state=${progress.kind} aria-label="진행 상황">
      <div className="lw-row">
        <b>${progress.headline}</b>
        <span className="lw-status">${stageNames[progress.kind]}</span>
      </div>
      <ol className="lw-steps" aria-label="현재 단계">
        ${steps.map((step, i) => html`
          <li key=${step} aria-current=${step === progress.step ? 'step' : undefined}>
            <span aria-hidden="true">${i + 1}</span>${stepNames[step]}
          </li>
        `)}
      </ol>
      <p>${progress.detail}</p>
      ${progress.href && html`
        <a className="lw-link" href=${progress.href} target="_blank" rel="noopener noreferrer">
          공개 페이지 열기 · ${new URL(progress.href).hostname} ↗
        </a>
      `}
      ${discord && html`<p className="lw-delivery">Discord · ${milestones[discord.milestone]} ${deliveries[discord.delivery]}</p>`}
    </section>
  `
}

function RecentRuns({ runs, current }: { readonly runs: readonly WorkshopRun[]; readonly current: string | null }) {
  const others = runs.filter(run => run.id !== current)
  if (!others.length) return null
  const active = others.find(run => run.progress.kind !== 'closed') ?? others[0]!
  const showCurrent = current === null
  const list = others.filter(run => !showCurrent || run.id !== active.id)
  return html`
    <div className="lw-recent">
      ${showCurrent && html`
        <div className="lw-row"><h3>최근 작업</h3><small>${formatTimestampKo(active.observedAt)} 기준</small></div>
        <b className="lw-topic">${active.topic}</b>
        <${ProgressCard} progress=${active.progress} />
      `}
      ${list.length > 0 && html`
        <details>
          <summary>${showCurrent ? '다른 작업' : '최근 작업'} ${list.length}건</summary>
          <ul className="lw-list">
            ${list.map(run => html`<li key=${run.id}>
              <details>
                <summary><b>${run.topic}</b><small>${run.progress.headline}</small></summary>
                <${ProgressCard} progress=${run.progress} />
              </details>
            </li>`)}
          </ul>
        </details>
      `}
    </div>
  `
}

interface Props extends QuestionTarget {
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
  const progress = conflict ? null : current?.progress ?? (receipt?.state === 'confirmed' ? receipt.archived : null)
  const ended = progress?.kind === 'closed'
  const editing = !attempt && !reviewing
  const browsing = page === 'library'
  const sources = props.coverage?.filter(item => item.incarnation === library?.origin)
  const stale = library && (!sources || sources.length !== 1 || sources[0]?.complete !== true)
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
    if (conflict) return '작업 번호는 같지만 질문이나 제출 범위를 확인할 수 없어요. 기존 요청을 먼저 확인해 주세요.'
    switch (receipt?.state) {
      case 'sending': return '접수 결과를 기다리고 있어요.'
      case 'queued': return '서버가 요청을 받았어요. 플러그인이 처리할 차례를 기다려요.'
      case 'running': return '플러그인이 요청을 확인하고 있어요. 아직 제작 시작은 확인되지 않았어요.'
      case 'unverified': return '접수 응답을 확인하지 못했어요. 같은 요청을 다시 보내지 않고 결과만 조회할 수 있어요.'
      case 'unknown': return ended ? null : '접수 결과가 불분명해요. 담당자가 작업 번호를 확인할 때까지 같은 질문을 다시 의뢰하지 마세요.'
      case 'rejected': return receipt.reason
      case 'confirmed': {
        if (receipt.reused) return '같은 질문의 기존 작업을 찾았어요. 새로 의뢰하지 않았어요.'
        if (progress) return null
        return receipt.ended ? '작업이 종료됐어요. 자세한 결과를 확인해 주세요.' : '작업이 등록됐어요. 진행 기록을 기다리고 있어요.'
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
      <div className="lw-hero">
        <div className="lw-row">
          <span className="lw-name">${instance.title}</span>
          <button type="button" className="lw-link" onClick=${props.showSettings}>연결과 설정 ↓</button>
        </div>
        <div role="group" aria-label="작업실 메뉴" className="lw-switch">
          ${(library || browsing) && html`<button type="button" aria-pressed=${browsing} onClick=${() => setPage('library')}>찾아보기</button>`}
          <button type="button" aria-pressed=${composing}
            onClick=${() => setPage('make')}>${attempt ? '내 질문' : '새로 만들기'}</button>
          <button type="button" aria-pressed=${history} onClick=${() => setPage('history')}>진행 상황
            ${pending > 0 && html`<span className="lw-count">${pending}</span>`}
          </button>
        </div>
        ${props.unavailable && html`<p className="lw-warning" role="status">${props.unavailable}</p>`}
        ${stale && (browsing || related.length > 0) && html`<p role="status" className="lw-warning">최근 문서를 모두 확인하지 못했어요. 이전 목록을 표시합니다.</p>`}
        ${browsing ? html`<${LibraryPanel} library=${library} query=${query} change=${setQuery}
          refresh=${props.refresh} draft=${enabled && editing ? begin : null} />`
        : history && !attempt ? html`
          <div className="lw-row">
            <h2>진행 상황</h2>
            <button type="button" className="btn-ghost" onClick=${props.refresh}>다시 읽기</button>
          </div>
          <p>${runs.length ? `진행·확인 대기 ${pending}건 · 종료 ${runs.length - pending}건`
            : '지금 표시할 작업이 없어요. 새로 만들기에서 질문을 작성하세요.'}</p>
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
                  ? `${count - offer.max}자를 줄여 주세요.` : '다음 화면에서 비용과 제출 범위를 확인해요.'}</small>
                <button type="submit" className="btn-primary" disabled=${!canReview}>의뢰 내용 확인 →</button>
              </div>
            </div>
          </form>
        ` : !attempt ? html`
          <section className="lw-confirm" aria-label="의뢰 확인">
            <h2 ref=${confirm} tabIndex=${-1}>이 질문으로 시작할까요?</h2>
            <b className="lw-topic">${draft.trim()}</b>
            <div className="lw-scope"><strong>모델 비용</strong><p>${costNote}</p>
              <strong>제출과 공개</strong><p>${submissionNote(offer.scope)}</p>
              <strong>결과 받기</strong><p>이 작업실에서 확인해요. Discord로는 보내지 않아요.</p>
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
            ${progress && html`<${ProgressCard} progress=${progress} />`}
          </div>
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
      ${!browsing && (history || !library) && html`<${RecentRuns} runs=${runs} current=${runId} />`}
    </section>
  `
}
