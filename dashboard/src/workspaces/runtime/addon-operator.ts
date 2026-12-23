import { authSession, canManageWorkspaceContent, isEpochCurrent, resolveWorkspaceUrl } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { isJsonRecord } from '../../lib/wire-decode'

const port = '/api/v1/lane-addons/operator'
export function currentAdmin(epoch: number) {
  return isEpochCurrent(epoch) && canManageWorkspaceContent(authSession.peek())
    && new URL(resolveWorkspaceUrl(port), location.href).origin === location.origin
}

type Address = { instance_id: string; expected_incarnation: string }
export async function callOperator(
  epoch: number, signal: AbortSignal, address: Address, body: Record<string, unknown>,
) {
  if (signal.aborted || !currentAdmin(epoch)) return null
  const result = await apiMutate<unknown>('POST', port, { ...body, ...address }, { signal, cache: 'no-store' })
  return !signal.aborted && currentAdmin(epoch) && result.ok && isJsonRecord(result.value) ? result.value : null
}
