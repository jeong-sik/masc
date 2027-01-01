import { signal } from '@preact/signals-react'
import { authSession, canWriteWorkspaceContent, currentSessionEpoch, isEpochCurrent, sessionEpoch, workspacePrefix } from '../../core/auth'
import { mutationOutbox, runOutboxMutation } from '../../core/mutation-outbox'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import { isCanonicalUuidV7, tryUuidV7 } from '../../lib/uuid'
import { matchesWorkspace, taskCall, taskErrorKind } from './task-call'
import type { taskArguments } from './task-draft'
import type { ExpectedWorkspace } from './types'

type Input = ReturnType<typeof taskArguments>
type Outcome =
  | { kind: 'created' | 'recorded'; taskId: string }
  | { kind: 'refused'; detail: string }
  | { kind: 'uncertain' }
  | { kind: 'stale' }
type Waiting = { id: string; busy: boolean; detail: string }
const held = signal<{ key: string; attempt: Waiting } | null>(null)
sessionEpoch.subscribe(() => { held.value = null })

function storageKey() {
  const user = authSession.peek()
  if (user.kind !== 'signed_in' || !canWriteWorkspaceContent(user)) return null
  return 'masc.task.creation:' + JSON.stringify([
    user.accountId, user.role, user.workspaceId, user.reportedWorkspaceId, workspacePrefix(),
  ])
}

// Store the opaque request id only. The draft, credentials, local paths
// and the Task contents do not belong in the browser's recovery record.
export function pendingCreation(): Waiting | null {
  const key = storageKey()
  const current = held.value
  if (!key) return null
  if (current?.key === key) return current.attempt
  try {
    const id = sessionStorage.getItem(key)
    if (isCanonicalUuidV7(id)) return { id, busy: false, detail: '이전 생성 요청의 결과가 확인되지 않았습니다.' }
  } catch { /* This tab may only have in-memory recovery. */ }
  return null
}

function stillCurrent(entry: { key: string; attempt: Waiting }): boolean {
  if (held.peek() !== entry) return false
  if (storageKey() === entry.key) return true
  held.value = { key: entry.key, attempt: { ...entry.attempt, busy: false, detail: '생성 기록을 다시 확인하세요.' } }
  return false
}

function target(id: string) { return JSON.stringify(['creation', id]) }

function finish(id: string, result: 'confirmed' | 'superseded') {
  const key = storageKey()
  if (!key || pendingCreation()?.id !== id) return
  const entry = mutationOutbox.entryForTarget('task', target(id))
  if (entry?.actionKind === 'task_create' && entry.state.kind === 'reconciling') {
    mutationOutbox.reconcileEntry(entry.fingerprint, result)
  }
  try {
    if (sessionStorage.getItem(key) === id) sessionStorage.removeItem(key)
  } catch { /* In-memory recovery is still available. */ }
  held.value = null
}

export function stopCheckingCreation(id: string) {
  const prior = pendingCreation()
  if (prior?.id === id && !prior.busy) finish(id, 'superseded')
}

function matchesRequest(value: unknown, id: string, workspace: ExpectedWorkspace): value is Record<string, unknown> {
  return isRecord(value) && value.ok === true && !('error' in value) && !('error_code' in value)
    && value.creation_request_id === id && matchesWorkspace(value.workspace, workspace)
}

async function send(args: Input, id: string, workspace: ExpectedWorkspace): Promise<Result<string, ApiError>> {
  const payload = { ...args, expected_workspace: workspace, creation_request_id: id }
  return runOutboxMutation<string>({
    domain: 'task', actionKind: 'task_create', targetId: target(id), payload,
    classifyError: error => taskErrorKind('masc_add_task', error),
  }, async () => {
    const reply = await taskCall('masc_add_task', payload)
    if (!reply.ok) return reply
    const { data } = reply.value
    if (!matchesRequest(data, id, workspace) || !isNonBlank(data.task_id)
      || data.title !== args.title || data.priority !== args.priority || data.description !== args.description
      || data.goal_id !== (args.goal_id ?? null) || data.predecessor_task_id !== null) {
      return err(decodeFailed('요청한 Task 생성 기록을 확인할 수 없습니다.'))
    }
    return ok(data.task_id)
  })
}

/** masc_add_task never deduplicates. Even reusing a request id would
 * create another Task, so the only follow-up operation is masc_tasks. */
async function lookup(key: string, id: string, workspace: ExpectedWorkspace): Promise<Outcome> {
  const checking = { key, attempt: { id, busy: true, detail: '생성 기록을 확인하고 있습니다.' } }
  held.value = checking
  const reply = await taskCall('masc_tasks', { expected_workspace: workspace, creation_request_id: id })
  if (!stillCurrent(checking)) return { kind: 'stale' }
  const wait = (detail: string): Outcome => {
    held.value = { key, attempt: { id, busy: false, detail } }
    return { kind: 'uncertain' }
  }
  const data = reply.ok ? reply.value.data : null
  const invalid = '이 작업공간에서 같은 요청의 생성 기록을 확인하지 못했습니다.'
  if (!matchesRequest(data, id, workspace) || !isRecord(data.creation_receipt)
    || !Number.isSafeInteger(data.backlog_version) || Number(data.backlog_version) < 0) return wait(invalid)
  const { state, task_ids: ids } = data.creation_receipt
  if (!Array.isArray(ids) || !ids.every(isNonBlank) || new Set(ids).size !== ids.length) return wait(invalid)
  if (state === 'recorded' && ids.length === 1) {
    finish(id, 'confirmed')
    return { kind: 'recorded', taskId: ids[0]! }
  }
  if (state === 'not_observed' && !ids.length) return wait('아직 생성 기록이 없습니다. 먼저 보낸 요청이 처리 중일 수 있습니다.')
  if (state === 'ambiguous' && ids.length > 1) return wait(`같은 요청에 여러 Task가 기록됐습니다. ${ids.join(', ')}`)
  return wait(invalid)
}

export async function checkCreation(id: string, workspace: ExpectedWorkspace): Promise<Outcome> {
  const key = storageKey()
  const prior = pendingCreation()
  if (!key || prior?.id !== id || prior.busy) return { kind: 'stale' }
  return lookup(key, id, workspace)
}

export async function createTask(args: Input, workspace: ExpectedWorkspace): Promise<Outcome> {
  const key = storageKey()
  const epoch = currentSessionEpoch()
  if (!key || pendingCreation()) return { kind: 'stale' }
  const id = tryUuidV7()
  if (!id) return { kind: 'refused', detail: '생성 요청 번호를 만들 수 없어 보내지 않았습니다.' }
  const start = { key, attempt: { id, busy: true, detail: 'Task를 만들고 있습니다.' } }
  held.value = start
  try { sessionStorage.setItem(key, id) } catch { /* Keep the in-memory lock. */ }
  const res = await send(args, id, workspace)
  if (!isEpochCurrent(epoch) || !stillCurrent(start)) return { kind: 'stale' }
  if (res.ok) {
    finish(id, 'confirmed')
    return { kind: 'created', taskId: res.value }
  }
  if (res.error.kind === 'epoch_stale' || taskErrorKind('masc_add_task', res.error) === 'reconciling') {
    return lookup(key, id, workspace)
  }
  finish(id, 'superseded')
  return { kind: 'refused', detail: res.error.message }
}
