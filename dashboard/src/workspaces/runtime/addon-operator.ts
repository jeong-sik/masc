import { authSession, canManageWorkspaceContent, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { apiMutate, apiReadOnce, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'

const port = '/api/v1/lane-addons/operator'
export function currentAdmin(epoch: number) {
  return isEpochCurrent(epoch) && canManageWorkspaceContent(authSession.peek())
    && new URL(resolveWorkspaceUrl(port), location.href).origin === location.origin
}

export type OperatorAddress = { instance_id: string; expected_incarnation: string }
export async function callOperator(
  epoch: number, signal: AbortSignal, address: OperatorAddress, body: Record<string, unknown>,
) {
  const result = await operatorResult(epoch, signal, address, body)
  return result?.ok && isRecord(result.value) ? result.value : null
}

/** An explicit rejection before dispatch can be edited. A lost response
 * can only be inspected, so callers making a decision need the HTTP status. */
export async function operatorResult(
  epoch: number, signal: AbortSignal, address: OperatorAddress, body: Record<string, unknown>,
  timeoutMs = 0,
) {
  if (signal.aborted || !currentAdmin(epoch)) return null
  const result = await apiMutate<unknown>('POST', port, { ...body, ...address }, { signal, cache: 'no-store', timeoutMs })
  return !signal.aborted && currentAdmin(epoch) ? result : null
}

/** What the server says to a call that reads the plugin, or changes nothing outside it. `null` when this session may not
 *  ask any more. A cancellable read can pass its signal. Calls that can edit the plugin finish once sent. */
export async function askOperator(
  epoch: number, address: OperatorAddress, body: Record<string, unknown>, signal?: AbortSignal,
): Promise<Result<unknown, ApiError> | null> {
  if (signal?.aborted || !currentAdmin(epoch)) return null
  const result = await apiReadOnce<unknown>({ method: 'POST', path: port, body: { ...body, ...address }, cache: 'no-store' }, { signal })
  return !signal?.aborted && currentAdmin(epoch) ? result : null
}
