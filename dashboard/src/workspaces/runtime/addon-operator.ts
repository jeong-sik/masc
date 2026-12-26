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
  if (signal.aborted || !currentAdmin(epoch)) return null
  const result = await apiMutate<unknown>('POST', port, { ...body, ...address }, { signal, cache: 'no-store' })
  return !signal.aborted && currentAdmin(epoch) && result.ok && isRecord(result.value) ? result.value : null
}

/** What the server says to a call that reads the plugin, or changes nothing outside it. `null` when this session may not
 *  ask any more. The call is not given up once it is sent, and it leaves the pending reads of other screens as they are. */
export async function askOperator(
  epoch: number, address: OperatorAddress, body: Record<string, unknown>,
): Promise<Result<unknown, ApiError> | null> {
  if (!currentAdmin(epoch)) return null
  const result = await apiReadOnce<unknown>({ method: 'POST', path: port, body: { ...body, ...address }, cache: 'no-store' })
  return currentAdmin(epoch) ? result : null
}
