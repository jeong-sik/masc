import { batch, signal } from '@preact/signals-react'
import { addonAsks, addonAskKey, loadAddonAsks, submitAddonAnswers } from '../../api/addon-asks'
import { authSession, canManageWorkspaceContent, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import { answersOf, EMPTY_ASK_DRAFT, withAnswer, type AskAnswerDraft, type AskDraft } from '../work/ask-answer'
import type { LaneAddonAskRow } from './types'
import type { StudyTarget } from './study-results'

type StudyWindow =
  | { readonly kind: 'question'; readonly ask: LaneAddonAskRow }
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

// Only the package log survives a switch of accounts or workspaces.
sessionEpoch.subscribe(() => {
  progress.value = new Map()
  studyWindow.value = null
  lastStudy.value = null
  deferredAsks.value = new Set()
})

export function openQuestion(ask: LaneAddonAskRow) {
  const key = addonAskKey(ask)
  if (deferredAsks.peek().has(key)) {
    const next = new Set(deferredAsks.peek())
    next.delete(key)
    deferredAsks.value = next
  }
  studyWindow.value = { kind: 'question', ask }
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

export function progressOf(ask: LaneAddonAskRow): Progress {
  return progress.value.get(addonAskKey(ask)) ?? start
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

export function putAnswer(ask: LaneAddonAskRow, id: string, answer: AskAnswerDraft | null) {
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

export async function sendRound(ask: LaneAddonAskRow, onRecorded?: (note: string | null) => void) {
  const epoch = currentSessionEpoch()
  const now = progressOf(ask)
  const current = currentQuestion(ask)
  if (!current || now.sending || !canManageWorkspaceContent(authSession.peek())) return
  const complete = answersOf(current.questions, now.draft)
  if (complete.kind !== 'complete') return
  change(ask, { sending: true, error: null })
  const reply = await submitAddonAnswers(current, complete.answers)
  if (!isEpochCurrent(epoch)) return
  const active = studyWindow.peek()
  const stillHere = active?.kind === 'question' && addonAskKey(active.ask) === addonAskKey(ask)
  if (!reply.ok) {
    change(ask, { sending: false, error: reply.error.message })
    if (!stillHere) pushShellToast(reply.error.message, 'error')
    void loadAddonAsks('manual')
    return
  }
  batch(() => {
    const remaining = new Map(progress.peek())
    remaining.delete(addonAskKey(ask))
    progress.value = remaining
    const notice = reply.value === null ? null
      : `답을 기록했지만 Keeper ${reply.value.keeper}에게 전하지 못했습니다. ${reply.value.detail}`
    onRecorded?.(notice)
    if (notice !== null) pushShellToast(notice, 'error')
    if (current.study) {
      const target = { declarationId: current.declaration_id, title: current.title, askId: current.ask_id, address: current.study }
      lastStudy.value = target
      if (stillHere) openFeedback(target)
    } else {
      if (stillHere) closeStudy()
      if (reply.value === null) pushShellToast('답을 기록했습니다.', 'success')
    }
    void loadAddonAsks('manual')
  })
}
