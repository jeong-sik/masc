import { signal } from '@preact/signals-react'
import {
  activeWorkspaceId, authSession, canWriteWorkspaceContent, currentSessionEpoch, sessionEpoch, workspacePrefix,
} from '../../core/auth'
import { currentOutboxAccountKey, mutationOutbox } from '../../core/mutation-outbox'
import { sameJson } from '../../lib/json-equality'
import { isUuid, randomUuid } from '../../lib/uuid'
import { readCreation } from './goal-creation-read'
import type { Draft, GoalEditorTarget } from './goal-editor-fields'
import type { GoalFields } from './goal-save'
import type { ExpectedWorkspace } from './types'

type Attempt = {
  key: string
  scope: string
  id: string
  workspace: ExpectedWorkspace | null
  draft: Draft | null
  expected: GoalFields | null
  phase: 'sending' | 'waiting' | 'checking' | 'absent' | 'different'
  storedTitle?: string
}

const held = signal<Attempt | null>(null)
sessionEpoch.subscribe(() => { held.value = null })

// The tab can remember an opaque ID across reloads. The contents of a draft
// and local paths live only in memory, within the active account and epoch.
function storageKey() {
  const session = authSession.peek()
  if (session.kind !== 'signed_in' || !canWriteWorkspaceContent(session)) return null
  return 'masc.goal.creation:' + JSON.stringify([
    session.accountId, session.role, session.workspaceId, session.reportedWorkspaceId,
    activeWorkspaceId.peek(), workspacePrefix(),
  ])
}

export function editorScope() {
  return JSON.stringify([currentSessionEpoch(), activeWorkspaceId.peek(), currentOutboxAccountKey()])
}

export function pendingGoalCreation(): Attempt | null {
  const key = storageKey()
  const current = held.value
  if (!key) return null
  const scope = editorScope()
  if (current?.key === key && current.scope === scope) return current
  try {
    const id = sessionStorage.getItem(key)
    if (id?.startsWith('goal-') && isUuid(id.slice(5))) {
      return { key, scope, id, workspace: null, draft: null, expected: null, phase: 'waiting' }
    }
  } catch { /* Storage can be unavailable in an embedded tab. */ }
  return null
}

export function newGoalTarget(): GoalEditorTarget {
  return { kind: 'create', id: pendingGoalCreation()?.id ?? `goal-${randomUuid()}` }
}

function active(attempt: Attempt) {
  return held.peek() === attempt && attempt.scope === editorScope() && attempt.key === storageKey()
}

function forget(attempt: Attempt) {
  if (!active(attempt)) return
  try {
    if (sessionStorage.getItem(attempt.key) === attempt.id) sessionStorage.removeItem(attempt.key)
  } catch { /* Only the in-memory copy is available. */ }
  held.value = null
}

// An absent read can race with the first POST. Dropping the words must
// keep the ID reserved for another check, even if the page is reloaded.
export function discardGoalText(id: string) {
  const attempt = held.peek()
  if (attempt?.id !== id || !active(attempt) || attempt.phase !== 'absent') return
  held.value = { ...attempt, draft: null, expected: null, phase: 'waiting' }
}

export function acknowledgeStoredGoal(id: string) {
  const attempt = held.peek()
  if (attempt?.id === id && attempt.phase === 'different') forget(attempt)
}

export function rememberChanges(id: string, draft: Draft) {
  const current = held.peek()
  if (current?.id === id && current.phase === 'absent' && active(current)) held.value = { ...current, draft }
}

/** Record the attempt before dispatch, including when the screen leaves while saving. */
export function startCreation(id: string, workspace: ExpectedWorkspace, draft: Draft, expected: GoalFields) {
  const key = storageKey()
  const prior = pendingGoalCreation()
  if (!key || (prior && (prior.id !== id || prior.phase !== 'absent'
    || !sameJson(prior.workspace, workspace)))) return null
  const attempt: Attempt = { key, scope: editorScope(), id, workspace, draft, expected, phase: 'sending' }
  held.value = attempt
  try { sessionStorage.setItem(key, id) } catch { /* Retain the attempt in this session. */ }
  return (outcome: 'saved' | 'failed' | 'unknown') => {
    if (!active(attempt)) return
    // A late first create can win the race with a retry's if_absent check.
    const refused = outcome === 'failed' && mutationOutbox.entryForTarget('goal', id)?.state.kind === 'rejected'
    if (outcome === 'saved' || (refused && !prior)) forget(attempt)
    else held.value = { ...attempt, phase: 'waiting' }
  }
}

export async function checkCreation(id: string, workspace: ExpectedWorkspace, wanted: () => boolean) {
  const prior = pendingGoalCreation()
  if (prior?.id !== id || prior.phase !== 'waiting'
    || (prior.workspace && !sameJson(prior.workspace, workspace))) return null
  const read = mutationOutbox.captureRead('goal', ['goal_create'])
  const checking: Attempt = { ...prior, workspace, phase: 'checking' }
  held.value = checking
  try {
    const answer = await readCreation(id, workspace, prior.expected)
    if (!answer || !wanted() || !active(checking)) return null
    read.release(['goal_create'], [id])
    if (answer.kind === 'absent') {
      held.value = { ...checking, phase: 'absent' }
    } else if (answer.matches) {
      forget(checking)
    } else {
      held.value = { ...checking, phase: 'different', storedTitle: answer.title }
    }
    return answer
  } finally {
    if (active(checking)) held.value = { ...checking, phase: 'waiting' }
  }
}
