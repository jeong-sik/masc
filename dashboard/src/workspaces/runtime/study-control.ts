import { Suspense, useEffect, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { decodeStudyLanes } from '../../api/addon-asks'
import { readLaneAddonAsks } from './addon-asks-read'
import { fetchLaneAddonActionStatusRelay } from './lane-addons-relay'
import { sameJson } from '../../lib/json-equality'
import { actionReply, refusalResult, workerInputRefusal } from './lane-action-response'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { ShellPart } from '../../shell/shell-part'
import { isRecord } from '../../lib/type-guards'
import { AddonSchedulesCard } from './addon-schedules-card'
import { configurationOf } from './addon-rack'
import { StudyTotals } from './study-feedback'
import { fileVersionLabel, installationVersions, offersFileVersions } from './study-file-versions'
import { studyJobs } from './study-model-orders'
import { starterPlan, storedPlan, studyAction, StudyPlanFields, type StudyPlan } from './study-plan'
import { openFeedback } from './study-session'
import { readStudyRows, type StudyResults, type StudyTarget } from './study-results'
import { studyPages, type StudyPages } from './study-pages'
import type { LaneAddonInstanceRow, StudyAddress } from './types'
import type { ActionResult } from './addon-action-receipts'

const ModelSetup = createPreloadableLazy(async () => (await import('./study-models')).StudyModels).Component

export type StudyInstallation =
  | { readonly kind: 'unreadable'; readonly message: string }
  | { readonly kind: 'study'; readonly target: StudyTarget & { readonly address: StudyAddress }
      readonly results: StudyResults; readonly pages: StudyPages | null
      readonly schedule: { readonly zone: string; readonly operatorOnly: boolean } }

export function studyInstallation(
  instance: LaneAddonInstanceRow, declarationId: string, rows: readonly unknown[],
): StudyInstallation | null {
  const study = instance.package?.presentation?.study
  if (study === undefined || instance.runtime_presence !== 'live' || instance.stopping !== false
    || configurationOf(instance)?.id !== declarationId) return null
  try {
    const address = { ...decodeStudyLanes(study), instance_id: instance.instance_id }
    const binding = instance.binding
    if (!isRecord(binding) || typeof binding.timezone !== 'string') throw new Error('학습 시간대를 확인할 수 없습니다.')
    return {
      kind: 'study', results: readStudyRows(rows, address), pages: studyPages(instance.package, rows, address),
      schedule: {
        zone: binding.timezone,
        operatorOnly: Object.hasOwn(binding, 'records') || (isRecord(instance.visibility) && instance.visibility.kind === 'operator'),
      },
      target: { address, declarationId, title: instance.title, askId: null },
    }
  } catch (error) {
    return { kind: 'unreadable', message: error instanceof Error ? error.message : '학습 기록을 읽지 못했습니다.' }
  }
}

interface Request {
  readonly id: string
  readonly instance: string
  readonly incarnation: string
  readonly action: Record<string, unknown>
}
type Answer =
  | { readonly kind: 'pending' | 'unknown' | 'outcome_unknown' | 'empty' }
  | { readonly kind: 'started'; readonly session: string }
  | { readonly kind: 'failed'; readonly detail: string }

/** A confirmed command starts a session. Only an Ask means there is a question. */
export function readStudyReceipt(raw: unknown, request: Request): Answer {
  const unknown = { kind: 'unknown' } as const
  const plan = storedPlan(request.action)
  if (!plan || !actionReply(raw) || raw.instance_id !== request.instance || raw.incarnation !== request.incarnation
    || !request.id.trim() || raw.request_id !== request.id || !sameJson(raw.action, request.action)) return unknown
  const result = isRecord(raw.result) ? raw.result : null
  const inputRefused = result !== null && workerInputRefusal(raw.state, result)
  if (raw.result != null && (!result || ('request_id' in result && result.request_id !== request.id && !inputRefused))) return unknown
  switch (raw.state) {
    case 'queued': case 'running': return result == null ? { kind: 'pending' } : unknown
    case 'outcome_unknown': return { kind: 'outcome_unknown' }
    case 'failed_before_effect':
      if (result && !inputRefused && !refusalResult(result, { request_id: request.id })) return unknown
      return { kind: 'failed', detail: typeof result?.reason === 'string' && result.reason.trim() ? result.reason
        : typeof raw.detail === 'string' && raw.detail.trim() ? raw.detail : '출제 요청을 시작하지 못했습니다.' }
    case 'confirmed': {
      // Operator_quiz_worker_state.compose has three outcomes. A review
      // with nothing due never opens a session, even on a replay.
      if (!result || Object.keys(result).some(key => key !== 'session_id' && key !== 'review' && key !== 'request_id')) return unknown
      if (plan.mode === 'review') {
        if (result.review === 'empty') return 'session_id' in result ? unknown : { kind: 'empty' }
        if (result.review !== 'asked') return unknown
      } else if ('review' in result) return unknown
      const id = result.session_id
      return typeof id === 'string' && id.length > 0 && id === id.trim()
        ? { kind: 'started', session: id } : unknown
    }
    default: return unknown
  }
}

function message(answer: Answer) {
  switch (answer.kind) {
    case 'pending': return '출제를 요청했습니다. 질문이 오면 화면 위에 알려 드립니다.'
    case 'outcome_unknown': return '실행은 끝났지만 결과가 불확실합니다. 이미 도착한 문제와 실행 기록을 확인하세요.'
    case 'unknown': return '요청 결과를 확인하지 못했습니다. 다시 보내기 전에 실행 기록을 확인하세요.'
    case 'empty': return '지금 다시 낼 수 있는 문제가 없습니다.'
    case 'started': return '회차를 열었습니다. 문제가 준비되면 어디서든 풀 수 있습니다.'
    case 'failed': return answer.detail
  }
}

function sessionNote(session: NonNullable<StudyResults['latestSession']>) {
  switch (session.failure) {
    case null: return session.title
    case 'no_material': return '이번에 읽을 새 자료가 없습니다. 처음 읽는 자료라면 기간을 늘려 보세요.'
    case 'no_note_passed': return '근거를 확인할 수 있는 정리 노트가 없어 출제하지 않았습니다. 자료와 읽을 기간을 확인하세요.'
    case 'no_question_passed': return '정리 노트에서 출제 조건에 맞는 문제를 만들지 못했습니다.'
    case 'author_invalid_output': return '노트 정리나 출제 단계에서 모델 응답을 사용할 수 없었습니다. 실행 기록을 확인하세요.'
    case 'not_allowed': return '기록 권한과 출제 모델 설정을 확인하세요.'
    default: return `${session.title} · ${session.failure}`
  }
}

interface Actions {
  readonly study: Extract<StudyInstallation, { kind: 'study' }>
  readonly instance: LaneAddonInstanceRow
  readonly unavailable: string | null
  readonly send: (action: Record<string, unknown>) => Promise<ActionResult>
  readonly refresh: () => void
}

interface ControlProps extends Actions {
  readonly canAdmin: boolean
  readonly onChanged: () => void
}

// A plan belongs to this account and installation. Only a live command
// receipt belongs to the worker that accepted it.
export function StudyControl(props: ControlProps) {
  const key = JSON.stringify([sessionEpoch.value, props.study.target.declarationId])
  return html`<${StudySetup} key=${key} ...${props} />`
}

function StudySetup({ canAdmin, onChanged, ...actions }: ControlProps) {
  const [plan, setPlan] = useState(starterPlan)
  const { study, instance } = actions
  return html`
    <${StudyRound} key=${JSON.stringify([instance.instance_id, instance.incarnation])}
      ...${actions} plan=${plan} onPlan=${setPlan} />
    <div className="la-schedule">
      <${AddonSchedulesCard} installationId=${study.target.declarationId} canAdmin=${canAdmin}
        studySchedule=${ { ...study.schedule, plan } } onChanged=${onChanged} />
    </div>
  `
}

function StudyRound({ study, instance, unavailable, send, refresh, plan, onPlan }: Actions & {
  readonly plan: StudyPlan
  readonly onPlan: (next: StudyPlan) => void
}) {
  const [sending, setSending] = useState<'read' | 'review' | null>(null)
  const busy = sending !== null
  const lock = useRef(false)
  const [problem, setProblem] = useState<string | null>(null)
  const [attempt, setAttempt] = useState<{ request: Request; answer: Answer; admissionIssue?: string } | null>(null)
  const [check, setCheck] = useState(0)
  const [unresolved, setUnresolved] = useState<readonly string[]>([])
  const { results, target } = study
  const jobs = studyJobs(target.declarationId, instance.package?.exact_outputs)
  const read = plan.mode === 'review' ? null : studyAction(plan)
  const review = studyAction({ ...plan, mode: 'review' })
  const command = read ?? review
  const needsRead = attempt?.answer.kind === 'pending' || attempt?.answer.kind === 'unknown'
  const uncertain = attempt?.answer.kind === 'unknown' || attempt?.answer.kind === 'outcome_unknown'
  const pending = needsRead || uncertain
  const request = attempt?.request
  const reload = useRef(refresh)
  reload.current = refresh
  useEffect(() => {
    if (!request || !needsRead) return
    const epoch = currentSessionEpoch()
    const controller = new AbortController()
    void fetchLaneAddonActionStatusRelay(
      { instanceId: request.instance, requestId: request.id },
      { signal: controller.signal },
    ).then((result) => {
      if (!isEpochCurrent(epoch) || controller.signal.aborted) return
      const answer = result.ok ? readStudyReceipt(result.value, request) : { kind: 'unknown' } as const
      setAttempt((prev) => prev?.request === request ? { ...prev, answer } : prev)
    })
    return () => controller.abort()
  }, [needsRead, request, check, instance.observation_seq])
  useEffect(() => {
    if (attempt?.answer.kind === 'started') {
      reload.current()
      void readLaneAddonAsks('manual')
    }
  }, [attempt])

  async function compose(kind: 'read' | 'review') {
    const action = kind === 'review' ? review : read
    if (!action?.ok || lock.current || unavailable || pending) return
    const epoch = currentSessionEpoch()
    lock.current = true
    setSending(kind)
    setProblem(null)
    setAttempt(null)
    try {
      const result = await send(action.value)
      if (!isEpochCurrent(epoch) || result.kind === 'dropped') return
      if (result.kind === 'refused') { setProblem(result.reason); return }
      const request = { instance: instance.instance_id, incarnation: instance.incarnation, id: result.requestId, action: action.value }
      const answer = result.kind === 'accepted' ? readStudyReceipt(result.receipt, request) : { kind: 'unknown' } as const
      setAttempt({ request, answer, ...(result.kind === 'unconfirmed' && result.reason && { admissionIssue: result.reason }) })
    } finally {
      lock.current = false
      setSending(null)
    }
  }

  const latest = results.latestSession
  const recentFiles = latest && results.rounds.get(latest.id)?.fileVersions
  const nextFiles = read && offersFileVersions(instance.package) ? installationVersions(instance.binding) : null
  const requested = attempt?.answer.kind === 'started' ? attempt.answer.session : null
  const disabled = !!unavailable || busy || pending
  return html`
    <section className="ap-card study-control" aria-label="World 학습">
      <div className="study-line">
        <h2 className="ap-card-title">World 학습</h2>
        <button type="button" className="btn-ghost" onClick=${() => openFeedback(target)}>학습 기록과 복습</button>
      </div>
      ${jobs === null ? html`<p role="alert">이 설치가 요청한 모델 작업을 읽지 못했습니다.</p>`
        : jobs.length > 0 && html`
          <${ShellPart} name="출제·채점 모델" resetKey=${target.declarationId}>
            <${Suspense} fallback=${html`<p role="status">모델 설정을 여는 중…</p>`}>
              <${ModelSetup} jobs=${jobs} />
            <//>
          <//>
        `}
      <${StudyTotals} data=${results} />
      ${latest && html`<p role="status">${sessionNote(latest)}${recentFiles && html`<br />이 회차의 저장소 파일 · ${fileVersionLabel(recentFiles)}`}</p>`}
      ${nextFiles && html`<p className="study-file-scope">새 회차의 저장소 파일 · ${fileVersionLabel(nextFiles)}</p>`}
      ${unavailable && html`<p role="status">${unavailable}</p>`}
      <${StudyPlanFields} plan=${plan} disabled=${busy || pending}
        onChange=${(next: StudyPlan) => { onPlan(next); setProblem(null) }} />
      ${!command.ok && html`<p role="alert" className="study-error">${command.error}</p>`}
      <div className="study-line">
        <button type="button" className=${read ? 'btn-ghost' : 'btn-primary'} disabled=${disabled || !review.ok}
          onClick=${() => void compose('review')}>${sending === 'review' ? '요청 중…' : '놓친 문제 다시 받기'}</button>
        ${read && html`<button type="button" className="btn-primary" disabled=${disabled || !read.ok}
          onClick=${() => void compose('read')}>${sending === 'read' ? '요청 중…' : '지금 출제'}</button>`}
      </div>
      ${problem && html`<p role="alert" className="study-error">${problem}</p>`}
      ${attempt && (!requested || latest?.id !== requested) && html`<div className="study-line" role="status">
        ${message(attempt.answer)}
        ${uncertain && attempt.admissionIssue && html`<span>접수 응답 · ${attempt.admissionIssue}</span>`}
        ${pending && html`
          <code>${attempt.request.id}</code>
          ${needsRead && html`<button type="button" className="btn-ghost" onClick=${() => setCheck(n => n + 1)}>요청 확인</button>`}
          ${uncertain && html`
            <button type="button" className="btn-ghost" onClick=${() => {
              setUnresolved((ids) => [...ids, attempt.request.id])
              setAttempt(null)
            }}>기록을 확인했습니다 · 새 회차 준비</button>
          `}
        `}
      </div>`}
      ${unresolved.length > 0 && html`<details>
        <summary>결과가 불확실한 요청 ${unresolved.length}개</summary>
        <ul>${unresolved.map((id) => html`<li key=${id}><code>${id}</code></li>`)}</ul>
      </details>`}
    </section>
  `
}
