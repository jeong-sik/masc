/** Start, stop, pause, interrupt, clear and delete a Keeper. */

import { sessionEpoch } from '../../core/auth'
import { err } from '../../lib/result'
import { apiMutate, type ApiError } from '../../core/transport'
import { decodeKeeperPurgeResponse, type KeeperPurgeResponse } from '../../api/keeper-deletions'
import { isUuid, randomUuid } from '../../lib/uuid'
import { failureOutcome } from '../runtime/write-outcome'
import { decodeKeeperReceipt, type KeeperCommand, type KeeperReceipt } from './keeper-lifecycle-receipt'

// Keep the original operation through lost replies and header remounts.
// Late answers cannot retire a newer request for the same name.
const resumes = new Map<string, string>()
sessionEpoch.subscribe(() => resumes.clear())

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

async function change(name: string, command: KeeperCommand) {
  const pinned = resumes.get(name)
  const action = command.action
  const path = action === 'interrupt'
    ? '/api/v1/keepers/turn/interrupt'
    : `/api/v1/keepers/${encodeURIComponent(name)}/${action === 'resume' || action === 'pause' ? 'directive' : action}`
  const result = await apiMutate<KeeperReceipt>('POST', path, payload(name, command), {
    decode: (raw, status) => decodeKeeperReceipt(raw, status, name, command),
  })
  if (pinned && resumes.get(name) === pinned && action !== 'interrupt'
    && (result.ok || (action === 'resume' && failureOutcome(result.error.kind) === 'refused'))) {
    resumes.delete(name)
  }
  return result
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
  const operation = resumes.get(name) ?? `dashboard-resume-${randomUuid()}`
  resumes.set(name, operation)
  return change(name, { action: 'resume', operation })
}

export async function interruptKeeperTurnAction(name: string, token: string) {
  // The name-only endpoint can stop a successor. Never let JSON omit
  // an absent token and silently turn this command into that operation.
  if (!isUuid(token)) {
    return err<ApiError>({ kind: 'validation', code: 'missing_turn_token', status: null,
      message: '화면에 보인 턴의 식별자를 확인할 수 없습니다.', retryable: false })
  }
  return change(name, { action: 'interrupt', token })
}

export function deleteKeeperAction(name: string) {
  return apiMutate<KeeperPurgeResponse>('POST', '/api/v1/dashboard/agents/purge', {
    agent_name: name,
    expected_target_kind: 'keeper',
  }, { decode: raw => decodeKeeperPurgeResponse(raw, name) })
}

export function clearKeeperHistoryAction(name: string, reason: string) {
  return change(name, { action: 'clear', reason })
}

export function resetKeeperAction(name: string) {
  return change(name, { action: 'reset' })
}
