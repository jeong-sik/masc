/** Start, stop, pause, interrupt, clear and delete a Keeper. */

import { apiMutate } from '../../core/transport'
import { randomUuid } from '../../lib/uuid'

export function bootKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/boot`, {})
}

export function shutdownKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/shutdown`, {})
}

export function pauseKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/directive`, {
    action: 'pause',
  })
}

export function resumeKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/directive`, {
    action: 'resume',
    operator_operation_id: `dashboard-resume-${randomUuid()}`,
  })
}

export function interruptKeeperTurnAction(name: string, operationId?: string) {
  return apiMutate<Record<string, unknown>>('POST', '/api/v1/keepers/turn/interrupt', {
    name,
    ...(operationId ? { request_id: operationId } : {}),
  })
}

export function deleteKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', '/api/v1/dashboard/agents/purge', {
    agent_name: name,
  })
}

export function clearKeeperHistoryAction(name: string, reason: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/clear`, {
    reason,
  })
}

export function resetKeeperAction(name: string) {
  return apiMutate<Record<string, unknown>>('POST', `/api/v1/keepers/${encodeURIComponent(name)}/reset`, {})
}
