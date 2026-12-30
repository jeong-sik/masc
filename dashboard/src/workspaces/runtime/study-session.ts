import { batch, signal } from '@preact/signals-react'
import { answerLaneAddonAsk, findStudyAddress } from '../../api/addon-asks'
import { addonAsks, addonAskKey, readLaneAddonAsks } from './addon-asks-read'
import { decisionPending } from './addon-workshop-receipts'
import { authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { holdUnsaved } from '../../core/unsaved'
import { accessLost } from '../../core/transport'
import { pushShellToast } from '../../shell/shell-state'
import { answersOf, EMPTY_ASK_DRAFT, withAnswer, type AskAnswerDraft, type AskDraft } from '../work/ask-answer'
import type { LaneAddonAskRow, StudyAddress } from './types'
import type { StudyTarget } from './study-results'

type StudyWindow =
  | { readonly kind: 'question'; readonly ask: LaneAddonAskRow; readonly initial?: 'notes' }
  | { readonly kind: 'feedback'; readonly target: StudyTarget }

interface Progress {
  readonly draft: AskDraft
  readonly index: number
  readonly sending: boolean
  readonly error: string | null
}
const start: Progress = { draft: EMPTY_ASK_DRAFT, index: 0, sending: false, error: null }
const progress = signal<ReadonlyMap<string, Progress>>(new Map())
export const studyWindow = signal<StudyWindow | null>(null)
export const lastStudy = signal<StudyTarget | null>(null)
export const deferredAsks = signal<ReadonlySet<string>>(new Set())

function hasDraft(draft: AskDraft): boolean {
  return [...draft.values()].some(answer => answer.isSkipped || answer.choiceIds.length > 0 || answer.text.trim() !== '')
}

export function studyButton(ask: LaneAddonAskRow): string {
  const { draft, sending } = progressOf(ask)
  if (sending) return '기록 중…'
  if (ask.study) return hasDraft(draft) ? '이어 풀기' : '바로 풀기'
  return hasDraft(draft) ? '이어 답하기' : '답하기'
}

holdUnsaved({
  isHeld: () => {
    const read = addonAsks.peek()
    const open = read.kind === 'value' && !read.stale ? new Set(read.data.asks.map(addonAskKey)) : null
    return [...progress.peek()].some(([key, { draft }]) => (open === null || open.has(key)) && hasDraft(draft))
  },
  forget: () => {
    progress.value = new Map()
    studyWindow.value = null
    lastStudy.value = null
    deferredAsks.value = new Set()
  },
})

export function openQuestion(ask: LaneAddonAskRow, initial?: 'notes') {
  const key = addonAskKey(ask)
  if (deferredAsks.peek().has(key)) {
    const next = new Set(deferredAsks.peek())
    next.delete(key)
    deferredAsks.value = next
  }
  studyWindow.value = { kind: 'question', ask, initial }
}

export function openFeedback(target: StudyTarget) {
  studyWindow.value = { kind: 'feedback', target }
}

export function closeStudy() {
  studyWindow.value = null
}

export function deferQuestion(ask: LaneAddonAskRow) {
  deferredAsks.value = new Set(deferredAsks.peek()).add(addonAskKey(ask))
}

/** A workshop can change the decision while its answer is being recorded.
 *  Both views address the same submission by installation and question. */
export function answerInFlight(askKey: string): boolean {
  return progress.value.get(askKey)?.sending === true
}

export function progressOf(ask: LaneAddonAskRow): Progress {
  return progress.value.get(addonAskKey(ask)) ?? start
}

/** A saved draft may hold whitespace while a person is composing text.
 *  Count the answers the submission would actually contain. */
export function studySteps(ask: LaneAddonAskRow, draft: AskDraft) {
  return ask.questions.map(question => {
    const response = answersOf([question], draft)
    const mark = response.kind === 'missing' ? null
      : draft.get(question.questionId)?.isSkipped
        ? { kind: 'skip' as const, label: '건너뜀', sign: '↷' }
        : { kind: 'answer' as const, label: '응답함', sign: '✓' }
    return { question, mark }
  })
}

function change(ask: LaneAddonAskRow, patch: Partial<Progress>) {
  const key = addonAskKey(ask)
  const saved = new Map(progress.peek())
  saved.set(key, { ...(saved.get(key) ?? start), ...patch })
  progress.value = saved
}

export function goToQuestion(ask: LaneAddonAskRow, index: number) {
  if (ask.questions[index]) change(ask, { index })
}

export function putAnswer(ask: LaneAddonAskRow, id: string, answer: Partial<AskAnswerDraft>) {
  const now = progressOf(ask)
  if (!now.sending) change(ask, { draft: withAnswer(now.draft, id, answer), error: null })
}

/** A live read can remove this Ask, never replace the question the person
 *  has in front of them. The server fixes the question at the first record. */
export function currentQuestion(ask: LaneAddonAskRow): LaneAddonAskRow | undefined {
  const read = addonAsks.value
  if (read.kind !== 'value' || read.stale) return undefined
  return read.data.asks.find((row) => row.declaration_id === ask.declaration_id && row.ask_id === ask.ask_id)
}

function viewing(ask: LaneAddonAskRow) {
  const active = studyWindow.peek()
  return active?.kind === 'question' && addonAskKey(active.ask) === addonAskKey(ask)
}

function forgetDraft(ask: LaneAddonAskRow) {
  const remaining = new Map(progress.peek())
  remaining.delete(addonAskKey(ask))
  progress.value = remaining
}

function showRecorded(ask: LaneAddonAskRow, address: StudyAddress | null) {
  const target = { declarationId: ask.declaration_id, title: ask.title, askId: ask.ask_id, address }
  lastStudy.value = target
  if (viewing(ask)) openFeedback(target)
}

/** Reconcile a closed question without sending its draft a second time.
 *  The answer could also have come from the terminal. */
export async function checkClosedRound(ask: LaneAddonAskRow) {
  if (!ask.study || !canManageWorkspaceContent(authSession.peek()) || progressOf(ask).sending) return
  const epoch = currentSessionEpoch()
  change(ask, { sending: true })
  const reply = await findStudyAddress(ask.declaration_id, ask.ask_id)
  if (!isEpochCurrent(epoch)) return
  batch(() => {
    if (reply.ok && reply.value.state === 'answered') {
      forgetDraft(ask)
      showRecorded(ask, reply.value.address)
    } else if (!reply.ok) {
      change(ask, { sending: false, error: reply.error.message })
    } else {
      const error = reply.value.state === 'open'
        ? '아직 답이 기록되지 않았습니다. 질문을 다시 읽고 초안을 확인한 뒤 제출하세요.'
        : reply.value.state === 'withdrawn'
          ? '확인할 수 있는 풀이가 없습니다. 질문이 철회됐습니다.'
          : '확인할 수 있는 풀이가 없습니다. 질문 기록을 찾지 못했습니다.'
      change(ask, { sending: false, error })
    }
  })
}

export async function sendRound(ask: LaneAddonAskRow, onRecorded?: (note: string | null) => void) {
  const epoch = currentSessionEpoch()
  const now = progressOf(ask)
  const current = currentQuestion(ask)
  if (!current || now.sending || decisionPending(addonAskKey(current)) || !canManageWorkspaceContent(authSession.peek())) return
  // A worker can stop while the operator is typing. Keep the open
  // quiz's intent, but take its address only from a current worker.
  const study = current.study ? current : ask.study && current.addon_id === undefined ? ask : null
  const complete = answersOf(current.questions, now.draft)
  if (complete.kind !== 'complete') return
  change(ask, { sending: true, error: null })
  const reply = await answerLaneAddonAsk(current, complete.answers)
  if (!isEpochCurrent(epoch)) return
  if (!reply.ok) {
    change(ask, { error: reply.error.message })
    if (!viewing(ask)) pushShellToast(reply.error.message, 'error')
    const fresh = await readLaneAddonAsks('manual')
    if (!isEpochCurrent(epoch)) return
    change(ask, { sending: false })
    // One unreadable installation can break the global list. The scoped
    // receipt still answers for this question unless access was revoked.
    const missing = fresh.kind === 'value' && !fresh.stale && !currentQuestion(ask)
    const unavailable = fresh.kind === 'failed' && !accessLost(fresh.error)
    if (study && !accessLost(reply.error) && (missing || unavailable)) {
      await checkClosedRound(study)
    }
    return
  }
  batch(() => {
    forgetDraft(ask)
    const notice = reply.value === null || reply.value.delivered ? null
      : `답을 기록했지만 Keeper ${reply.value.keeper}에게 전하지 못했습니다. ${reply.value.detail}`
    onRecorded?.(notice)
    if (notice !== null) pushShellToast(notice, 'error')
    if (study) {
      if (notice === null && !viewing(study)) pushShellToast('답을 기록했습니다.', 'success')
      showRecorded(study, current.study && 'instance_id' in current.study ? current.study : null)
    } else {
      if (viewing(ask)) closeStudy()
      if (notice === null) pushShellToast('답을 기록했습니다.', 'success')
    }
    void readLaneAddonAsks('manual')
  })
}
