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
/** Whichever worker serves this installation now, as long as it is one of this plugin. It may be another one than answered
 *  before, so this is for a plugin that keeps on the disk whatever its calls refer to. */
export type InstallationAddress = { installation_id: string; addon_id: string }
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
  const result = await apiMutate<unknown>('POST', port, { ...body, ...address }, {
    signal, cache: 'no-store', timeoutMs,
    decode(raw, status) {
      if (status !== 200) throw new Error('운영자 요청의 완료를 확인하지 못했습니다.')
      return raw
    },
  })
  return !signal.aborted && currentAdmin(epoch) ? result : null
}

/** What the server says to a call that reads the plugin, or changes nothing outside it. `null` when this session may not
 *  ask any more. A cancellable read can pass its signal. Calls that can edit the plugin finish once sent. */
export async function askOperator(
  epoch: number, address: OperatorAddress | InstallationAddress, body: Record<string, unknown>, signal?: AbortSignal,
): Promise<Result<unknown, ApiError> | null> {
  if (signal?.aborted || !currentAdmin(epoch)) return null
  const result = await apiReadOnce<unknown>({ method: 'POST', path: port, body: { ...body, ...address }, cache: 'no-store' }, { signal })
  return !signal?.aborted && currentAdmin(epoch) ? result : null
}
