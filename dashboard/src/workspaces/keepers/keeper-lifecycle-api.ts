/** Start, stop, pause, interrupt, clear and delete a Keeper. */

import { activeWorkspaceId, authSession, canManageWorkspaceContent, canWriteWorkspaceContent, sessionEpoch } from '../../core/auth'
import { err, ok, type Result } from '../../lib/result'
import { fetchDashboardShellPaths } from '../../api/dashboard-shell-paths'
import type { ExpectedWorkspace } from '../work/types'
import { apiMutate, type ApiError } from '../../core/transport'
import { decodeKeeperPurgeResponse, type KeeperPurgeResponse } from '../../api/keeper-deletions'
import { isUuid, randomUuid } from '../../lib/uuid'
import { failureOutcome } from '../runtime/write-outcome'
import type { KeeperRosterItem } from './types'
import { decodeKeeperReceipt, type KeeperCommand, type KeeperReceipt } from './keeper-lifecycle-receipt'

// Keep the original operation through lost replies and header remounts.
// Late answers cannot retire a newer request for the same name.
const resumes = new Map<string, { operation: string; scope: string }>()
sessionEpoch.subscribe(() => resumes.clear())

interface ControlTarget {
  readonly epoch: number
  readonly actor: string
  readonly workspaceId: string
  readonly sessionWorkspaceId: string
  readonly reportedWorkspaceId: string | undefined
  readonly workspace: ExpectedWorkspace
}

export interface KeeperDeletionTarget extends ControlTarget {
  readonly name: string
  readonly phase: KeeperRosterItem['phase']
}

// Keep the final session check and the send in the same turn. A read failure
// here means no write was submitted, even when the read itself timed out.
async function inWorkspace<T>(
  send: (target: ControlTarget) => Promise<Result<T, ApiError>>,
): Promise<Result<T, ApiError>> {
  const unavailable = () => err<ApiError>({
    kind: 'validation', code: 'workspace_unavailable', status: null, retryable: false,
    message: '현재 계정과 작업 공간을 확인할 수 없어 요청을 보내지 않았습니다. 화면을 새로 고쳐 주세요.',
  })
  const epoch = sessionEpoch.peek()
  const workspaceId = activeWorkspaceId.peek()
  const before = authSession.peek()
  if (before.kind !== 'signed_in' || !canWriteWorkspaceContent(before)) return unavailable()
  // Confirming a purge needs the effective paths again, even before a
  // workspace notice arrives. Skip the shared precondition's cache.
  const target = await fetchDashboardShellPaths().catch(() => null)
  const live = authSession.peek()
  if (!target?.ok || !target.value.effective_base_path.startsWith('/') || !target.value.effective_masc_root.startsWith('/')
    || workspaceId !== activeWorkspaceId.peek()
    || epoch !== sessionEpoch.peek() || live.kind !== 'signed_in' || !canWriteWorkspaceContent(live)
    || before.accountId !== live.accountId || before.workspaceId !== live.workspaceId
    || before.reportedWorkspaceId !== live.reportedWorkspaceId || before.role !== live.role) return unavailable()
  return send({
    epoch, workspaceId, actor: live.accountId,
    sessionWorkspaceId: live.workspaceId, reportedWorkspaceId: live.reportedWorkspaceId,
    workspace: { base_path: target.value.effective_base_path, masc_root: target.value.effective_masc_root },
  })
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
  return inWorkspace(async ({ workspace, actor }) => {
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

export function prepareKeeperDeletion(name: string, phase: KeeperRosterItem['phase']) {
  return inWorkspace<KeeperDeletionTarget>(async target => ok({ ...target, name, phase }))
}

export function deleteKeeperAction(target: KeeperDeletionTarget, stillConfirmed: () => boolean) {
  return inWorkspace<KeeperPurgeResponse>(async current => {
    if (!stillConfirmed() || !canManageWorkspaceContent(authSession.peek())
      || current.actor !== target.actor || current.epoch !== target.epoch
      || current.workspaceId !== target.workspaceId || current.sessionWorkspaceId !== target.sessionWorkspaceId
      || current.reportedWorkspaceId !== target.reportedWorkspaceId
      || current.workspace.base_path !== target.workspace.base_path
      || current.workspace.masc_root !== target.workspace.masc_root) {
      return err({ kind: 'validation', code: 'target_changed', status: null, retryable: false,
        message: '삭제 대상이나 작업 공간이 바뀌었습니다. 대상을 다시 확인해 주세요.' })
    }
    return apiMutate<KeeperPurgeResponse>('POST', '/api/v1/dashboard/agents/purge', {
      agent_name: target.name,
      expected_target_kind: 'keeper',
      expected_workspace: target.workspace,
    }, { decode: raw => decodeKeeperPurgeResponse(raw, target.name) })
  })
}

export function clearKeeperHistoryAction(name: string, reason: string) {
  return change(name, { action: 'clear', reason })
}

export function resetKeeperAction(name: string) {
  return change(name, { action: 'reset' })
}
