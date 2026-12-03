import { useEffect } from 'preact/hooks'
import {
  activeWorkspaceId,
  workspaceTargets,
  authSession,
  canAccessAdmin,
  currentSessionEpoch,
  sessionEpoch,
} from '../core/auth'
import { apiGet, apiMutate } from '../core/transport'
import { resourceCache, type FetchReason } from '../core/resource-cache'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../core/observer'

type Installation = 'loading' | 'active' | 'inactive' | 'absent' | 'unavailable'
type MusicLane = { instance_id: string; incarnation: string }
type Capability = { state: 'absent' | 'inactive' } | { state: 'active'; revision: string; lane: MusicLane }
const capabilityKey = 'music:capabilities'
const laneTopics = ['lanes', 'lane_addon', 'lane_addon_exports_changed']

function decodeCapability(raw: unknown): Capability {
  if (!raw || typeof raw !== 'object') throw new Error('Music capability is unreadable')
  const wire = raw as Record<string, unknown>
  if (wire.protocol !== 1 || !Array.isArray(wire.lanes)) throw new Error('Music Lane capability is unreadable')
  if (wire.installed === false && wire.lanes.length === 0) return { state: 'absent' }
  if (wire.installed !== true || typeof wire.revision !== 'string' || !/^[0-9a-f]{64}$/.test(wire.revision))
    throw new Error('Music companion revision is unreadable')
  if (wire.lanes.length === 0) return { state: 'inactive' }
  const lane: unknown = wire.lanes[0]
  if (wire.lanes.length !== 1 || !lane || typeof lane !== 'object'
      || !('instance_id' in lane) || typeof lane.instance_id !== 'string' || !lane.instance_id
      || !('incarnation' in lane) || typeof lane.incarnation !== 'string' || !lane.incarnation)
    throw new Error('Music Lane identity is unreadable')
  return { state: 'active', revision: wire.revision, lane: { instance_id: lane.instance_id, incarnation: lane.incarnation } }
}

function isLocalMusicOrigin(): boolean {
  const configured = workspaceTargets.value.find((t) => t.id === activeWorkspaceId.value)?.baseUrl
  if (!configured) return true
  try {
    return new URL(configured, location.origin).origin === location.origin
  } catch {
    return false
  }
}

export async function refreshMusicInstallation(epoch: number, reason: FetchReason = 'manual'): Promise<void> {
  if (epoch !== currentSessionEpoch() || !canAccessAdmin(authSession.peek()) || !isLocalMusicOrigin()) return
  await resourceCache.fetch<Capability>(capabilityKey, (signal) => apiGet('/api/v1/music/capabilities', {
    signal, decode: decodeCapability,
  }), { topics: laneTopics, reason })
}

export function useMusicInstallation(observeLifecycle = false): Installation {
  const epoch = sessionEpoch.value
  const local = canAccessAdmin(authSession.value) && isLocalMusicOrigin()
  useEffect(() => {
    if (!local) return
    void refreshMusicInstallation(epoch, 'mount')
    if (!observeLifecycle) return
    const refresh = () => { void refreshMusicInstallation(epoch, 'manual') }
    const unsubscribe = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).some((topic) => laneTopics.includes(topic)))
        void refreshMusicInstallation(epoch, 'sse')
    })
    const reconnect = subscribeObserverReconnect(refresh)
    const resync = subscribeObserverResync(refresh)
    return () => { unsubscribe(); reconnect(); resync() }
  }, [epoch, local, observeLifecycle])
  const seen = resourceCache.observe<Capability>(capabilityKey).value
  if (!local) return 'unavailable'
  if (seen.kind === 'loading') return 'loading'
  return seen.kind === 'value' ? seen.data.state : 'unavailable'
}

function activeCapability() {
  const current = resourceCache.observe<Capability>(capabilityKey).value
  return current.kind === 'value' && current.data.state === 'active' ? current.data : undefined
}

export function musicRevision(): string | undefined {
  return activeCapability()?.revision
}

export function isActiveMusicLane(row: MusicLane): boolean {
  const lane = activeCapability()?.lane
  return lane?.instance_id === row.instance_id && lane.incarnation === row.incarnation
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
  return async <T>(body: Record<string, unknown>, requestSignal?: AbortSignal): Promise<T> => {
    if (signal?.aborted || epoch !== currentSessionEpoch()) throw new Error('작업공간이 바뀌었습니다.')
    const lifetime = signal && requestSignal ? AbortSignal.any([signal, requestSignal]) : signal ?? requestSignal
    return musicCommand<T>({ ...body, expected_workspace }, lifetime)
  }
}

async function musicCommand<T>(body: unknown, signal?: AbortSignal): Promise<T> {
  const res = await apiMutate<Reply<T>>('POST', '/api/v1/music/command', body, { signal })
  if (!res.ok) throw Object.assign(new Error(res.error.message), { code: res.error.code ?? res.error.kind, status: res.error.status })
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
