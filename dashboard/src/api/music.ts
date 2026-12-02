import { signal } from '@preact/signals'
import { useEffect } from 'preact/hooks'
import {
  activeWorkspaceId,
  workspaceTargets,
  authSession,
  canUseSingleUserTokenAdmin,
  currentSessionEpoch,
  sessionEpoch,
} from '../core/auth'
import { apiGet, apiMutate } from '../core/transport'

type Installation = 'loading' | 'installed' | 'absent' | 'unavailable'
const receipt = signal<{ epoch: number; state: Installation; revision?: string } | null>(null)
let pending: { epoch: number; promise: Promise<void> } | null = null

function isLocalMusicOrigin(): boolean {
  const configured = workspaceTargets.value.find((t) => t.id === activeWorkspaceId.value)?.baseUrl
  if (!configured) return true
  try {
    return new URL(configured, location.origin).origin === location.origin
  } catch {
    return false
  }
}

export function refreshMusicInstallation(epoch: number): Promise<void> {
  if (!canUseSingleUserTokenAdmin(authSession.peek()) || !isLocalMusicOrigin()) return Promise.resolve()
  if (pending?.epoch === epoch) return pending.promise
  const promise = apiGet<{ installed: boolean; protocol: number; revision?: string }>(
    '/api/v1/music/capabilities',
  )
    .then((res) => {
      if (epoch !== currentSessionEpoch()) return
      if (!res.ok || typeof res.value?.installed !== 'boolean' || res.value.protocol !== 1) {
        receipt.value = { epoch, state: 'unavailable' }
      } else if (!res.value.installed) {
        receipt.value = { epoch, state: 'absent' }
      } else if (typeof res.value.revision === 'string' && /^[0-9a-f]{64}$/.test(res.value.revision)) {
        receipt.value = { epoch, state: 'installed', revision: res.value.revision }
      } else receipt.value = { epoch, state: 'unavailable' }
    })
    .finally(() => {
      if (pending?.epoch === epoch) pending = null
    })
  pending = { epoch, promise }
  return promise
}

export function useMusicInstallation(): Installation {
  const epoch = sessionEpoch.value
  const session = authSession.value
  const local = canUseSingleUserTokenAdmin(session) && isLocalMusicOrigin()
  useEffect(() => {
    if (local && receipt.peek()?.epoch !== epoch) void refreshMusicInstallation(epoch)
  }, [epoch, local])
  const seen = receipt.value
  return local ? (seen?.epoch === epoch ? seen.state : 'loading') : 'unavailable'
}

export function musicRevision(): string | undefined {
  const current = receipt.value
  return current?.epoch === currentSessionEpoch() ? current.revision : undefined
}

type Reply<T> = { ok: true; value: T } | { ok: false; code: string; error: string }
export async function bindMusicCommands(signal?: AbortSignal) {
  const epoch = currentSessionEpoch()
  if (!isLocalMusicOrigin()) throw new Error('선택한 작업공간의 Dashboard에서 Music을 여세요.')
  const { readWorkspacePrecondition, toExpectedWorkspaceBody } = await import('../workspaces/work/types')
  if (epoch !== currentSessionEpoch()) throw new Error('작업공간이 바뀌었습니다.')
  const observed = await readWorkspacePrecondition(signal)
  if (!observed.ok) throw new Error(observed.error.message)
  const expected_workspace = toExpectedWorkspaceBody(observed.value)
  return async <T>(body: Record<string, unknown>): Promise<T> => {
    if (signal?.aborted || epoch !== currentSessionEpoch()) throw new Error('작업공간이 바뀌었습니다.')
    return musicCommand<T>({ ...body, expected_workspace }, signal)
  }
}

async function musicCommand<T>(body: unknown, signal?: AbortSignal): Promise<T> {
  const res = await apiMutate<Reply<T>>('POST', '/api/v1/music/command', body, { signal })
  if (!res.ok) throw Object.assign(new Error(res.error.message), { code: res.error.code ?? res.error.kind })
  if (res.value?.ok === false) throw Object.assign(new Error(res.value.error), { code: res.value.code })
  if (res.value?.ok !== true) throw new Error('Music 응답을 읽을 수 없습니다.')
  return res.value.value
}

export function musicBytesToBase64(bytes: Uint8Array): string {
  let result = ''
  for (let offset = 0; offset < bytes.length; offset += 0x6000) {
    result += btoa(String.fromCharCode(...bytes.subarray(offset, offset + 0x6000)))
  }
  return result
}
