/** Start, stop, pause, interrupt, clear and delete a Keeper. */

import { authSession, canWriteWorkspaceContent, sessionEpoch } from '../../core/auth'
import { err, type Result } from '../../lib/result'
import { readWorkspacePrecondition, type ExpectedWorkspace } from '../work/types'
import { apiMutate, type ApiError } from '../../core/transport'
import { decodeKeeperPurgeResponse, type KeeperPurgeResponse } from '../../api/keeper-deletions'
import { isUuid, randomUuid } from '../../lib/uuid'
import { failureOutcome } from '../runtime/write-outcome'
import { decodeKeeperReceipt, type KeeperCommand, type KeeperReceipt } from './keeper-lifecycle-receipt'

// Keep the original operation through lost replies and header remounts.
// Late answers cannot retire a newer request for the same name.
const resumes = new Map<string, { operation: string; scope: string }>()
sessionEpoch.subscribe(() => resumes.clear())

// Keep the final session check and the send in the same turn. A read failure
// here means no write was submitted, even when the read itself timed out.
async function inWorkspace<T>(
  send: (workspace: ExpectedWorkspace, actor: string) => Promise<Result<T, ApiError>>,
): Promise<Result<T, ApiError>> {
  const unavailable = () => err<ApiError>({
    kind: 'validation', code: 'workspace_unavailable', status: null, retryable: false,
    message: '현재 계정과 작업 공간을 확인할 수 없어 요청을 보내지 않았습니다. 화면을 새로 고쳐 주세요.',
  })
  const epoch = sessionEpoch.peek()
  const before = authSession.peek()
  if (before.kind !== 'signed_in' || !canWriteWorkspaceContent(before)) return unavailable()
  const target = await readWorkspacePrecondition().catch(() => null)
  const live = authSession.peek()
  if (!target?.ok || !target.value.base_path.startsWith('/') || !target.value.masc_root.startsWith('/')
    || epoch !== sessionEpoch.peek() || live.kind !== 'signed_in' || !canWriteWorkspaceContent(live)
    || before.accountId !== live.accountId || before.workspaceId !== live.workspaceId
    || before.reportedWorkspaceId !== live.reportedWorkspaceId || before.role !== live.role) return unavailable()
  return send(target.value, live.accountId)
}

function payload(name: string, command: KeeperCommand) {
  switch (command.action) {
    case 'boot':
    case 'reset':
    case 'shutdown':
      return {}
    case 'clear':
      return { reason: command.reason }
    case 'pause':
      return { action: command.action }
    case 'resume':
      return { action: command.action, operator_operation_id: command.operation }
    case 'interrupt':
      return { name, interrupt_token: command.token }
  }
}

type Change = Exclude<KeeperCommand, { action: 'interrupt' | 'resume' }> | { action: 'resume' }

function change(name: string, requested: Change) {
  const prior = resumes.get(name)
  return inWorkspace(async (workspace, actor) => {
    const scope = JSON.stringify([actor, workspace.base_path, workspace.masc_root])
    let pinned = prior
    let command: KeeperCommand
    if (requested.action === 'resume') {
      const current = resumes.get(name)
      pinned = current?.scope === scope ? current : { scope, operation: `dashboard-resume-${randomUuid()}` }
      resumes.set(name, pinned)
      command = { action: 'resume', operation: pinned.operation }
    } else {
      command = requested
    }
    const action = command.action
    const path = `/api/v1/keepers/${encodeURIComponent(name)}/${action === 'resume' || action === 'pause' ? 'directive' : action}`
    const result = await apiMutate<KeeperReceipt>('POST', path, {
      ...payload(name, command), expected_workspace: workspace,
    }, { decode: (raw, status) => decodeKeeperReceipt(raw, status, name, command) })
    // A different workspace cannot settle a lost operation in this one.
    const settled = result.ok || (action === 'resume' && failureOutcome(result.error.kind) === 'refused'
      && result.error.code !== 'workspace_precondition_failed' && result.error.code !== 'workspace_mismatch'
      && result.error.code !== 'invalid_workspace_precondition')
    if (settled && pinned?.scope === scope && resumes.get(name) === pinned) {
      resumes.delete(name)
    }
    return result
  })
}

export function bootKeeperAction(name: string) {
  return change(name, { action: 'boot' })
}

export function shutdownKeeperAction(name: string) {
  return change(name, { action: 'shutdown' })
}

export function pauseKeeperAction(name: string) {
  return change(name, { action: 'pause' })
}

export function resumeKeeperAction(name: string) {
  return change(name, { action: 'resume' })
}

export async function interruptKeeperTurnAction(name: string, token: string) {
  // The name-only endpoint can stop a successor. Never let JSON omit
  // an absent token and silently turn this command into that operation.
  if (!isUuid(token)) {
    return err<ApiError>({ kind: 'validation', code: 'missing_turn_token', status: null,
      message: '화면에 보인 턴의 식별자를 확인할 수 없습니다.', retryable: false })
  }
  const command = { action: 'interrupt', token } as const
  return apiMutate<KeeperReceipt>('POST', '/api/v1/keepers/turn/interrupt', payload(name, command), {
    decode: (raw, status) => decodeKeeperReceipt(raw, status, name, command),
  })
}

export function deleteKeeperAction(name: string) {
  return inWorkspace(workspace => apiMutate<KeeperPurgeResponse>('POST', '/api/v1/dashboard/agents/purge', {
    agent_name: name,
    expected_target_kind: 'keeper',
    expected_workspace: workspace,
  }, { decode: raw => decodeKeeperPurgeResponse(raw, name) }))
}

export function clearKeeperHistoryAction(name: string, reason: string) {
  return change(name, { action: 'clear', reason })
}

export function resetKeeperAction(name: string) {
  return change(name, { action: 'reset' })
}
