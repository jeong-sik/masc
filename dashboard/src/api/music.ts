import { useEffect } from 'react'
import {
  activeWorkspaceId,
  workspaceTargets,
  authSession,
  canAccessAdmin,
  currentSessionEpoch,
  sessionEpoch,
} from '../core/auth'
import { apiGet, apiMutate } from '../core/transport'
import { isRecord, isStringArray } from '../lib/type-guards'
import type { ExpectedWorkspace } from '../workspaces/work/types'
import { resourceCache, type FetchReason } from '../core/resource-cache'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../core/observer'

type Installation = 'loading' | 'active' | 'inactive' | 'absent' | 'unavailable'
type MusicLane = { instance_id: string; incarnation: string }
/** Why the server could not read the revision of the companion on its PATH. */
export type CompanionUnread =
  | { readonly kind: 'not_on_path' }
  | { readonly kind: 'unresolved'; readonly detail: string }
  | { readonly kind: 'not_revisioned'; readonly detail: string }
/**
 * The companion on the server's PATH against the revision the server was
 * built from (#57537). Studio runs in every state; the state only reports
 * which music code it runs.
 */
export type CompanionRevision =
  | { readonly state: 'matches'; readonly revision: string }
  | { readonly state: 'differs'; readonly expected: string; readonly actual: string }
  | { readonly state: 'unknown'; readonly expected: string; readonly reason: CompanionUnread }
type ActiveMusic = {
  state: 'active'; revision: string; lane: MusicLane; workspace?: ExpectedWorkspace; companion: CompanionRevision
}
export type MusicCapability =
  | { readonly state: 'absent'; readonly workspace?: ExpectedWorkspace; readonly companion: CompanionRevision }
  | {
    readonly state: 'inactive'; readonly revision: string; readonly workspace?: ExpectedWorkspace
    readonly companion: CompanionRevision
  }
  | ActiveMusic
const capabilityKey = 'music:capabilities'
const laneTopics = ['lanes', 'lane_addon', 'lane_addon_exports_changed']

const isRevision = (value: unknown): value is string => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value)

function decodeCompanionUnread(wire: Record<string, unknown>): CompanionUnread {
  switch (wire.reason) {
    case 'not_on_path': return { kind: 'not_on_path' }
    case 'unresolved':
    case 'not_revisioned':
      if (typeof wire.detail === 'string') return { kind: wire.reason, detail: wire.detail }
      break
  }
  throw new Error('Music companion revision state is unreadable')
}

function decodeCompanionRevision(raw: unknown): CompanionRevision {
  if (!isRecord(raw)) throw new Error('Music companion revision state is unreadable')
  if (raw.state === 'matches' && isRevision(raw.revision)) return { state: 'matches', revision: raw.revision }
  if (raw.state === 'differs' && isRevision(raw.expected) && isRevision(raw.actual))
    return { state: 'differs', expected: raw.expected, actual: raw.actual }
  if (raw.state === 'unknown' && isRevision(raw.expected))
    return { state: 'unknown', expected: raw.expected, reason: decodeCompanionUnread(raw) }
  throw new Error('Music companion revision state is unreadable')
}

function decodeCapability(raw: unknown): MusicCapability {
  if (!raw || typeof raw !== 'object') throw new Error('Music capability is unreadable')
  const wire = raw as Record<string, unknown>
  if (wire.protocol !== 1 || !Array.isArray(wire.lanes)) throw new Error('Music Lane capability is unreadable')
  const scope = wire.workspace
  const workspace = isRecord(scope) && typeof scope.base_path === 'string' && typeof scope.masc_root === 'string'
    ? { base_path: scope.base_path, masc_root: scope.masc_root } : undefined
  const companion = decodeCompanionRevision(wire.companion_revision)
  if (wire.installed === false && wire.lanes.length === 0) return { state: 'absent', workspace, companion }
  if (wire.installed !== true || !isRevision(wire.revision))
    throw new Error('Music companion revision is unreadable')
  if (wire.lanes.length === 0) return { state: 'inactive', revision: wire.revision, workspace, companion }
  const lane: unknown = wire.lanes[0]
  if (wire.lanes.length !== 1 || !lane || typeof lane !== 'object'
      || !('instance_id' in lane) || typeof lane.instance_id !== 'string' || !lane.instance_id
      || !('incarnation' in lane) || typeof lane.incarnation !== 'string' || !lane.incarnation)
    throw new Error('Music Lane identity is unreadable')
  return {
    state: 'active', workspace, revision: wire.revision, companion,
    lane: { instance_id: lane.instance_id, incarnation: lane.incarnation },
  }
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
  await resourceCache.fetch<MusicCapability>(capabilityKey, (signal) => apiGet('/api/v1/music/capabilities', {
    signal, decode: decodeCapability,
  }), { topics: laneTopics, reason })
}

// Views that follow the Music lane's lifecycle share one subscription to the
// observer. Each view retains it while mounted and the last release drops it,
// so a page with many Music buttons still sends one read per reconnect.
let lifecycleViews = 0
let dropLifecycle: (() => void) | null = null

function retainMusicLifecycle(): () => void {
  lifecycleViews += 1
  if (dropLifecycle === null) {
    const refresh = (reason: FetchReason) => { void refreshMusicInstallation(currentSessionEpoch(), reason) }
    const unsubscribe = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).some((topic) => laneTopics.includes(topic))) refresh('sse')
    })
    const reconnect = subscribeObserverReconnect(() => refresh('manual'))
    const resync = subscribeObserverResync(() => refresh('manual'))
    dropLifecycle = () => { unsubscribe(); reconnect(); resync() }
  }
  return () => {
    lifecycleViews -= 1
    if (lifecycleViews === 0 && dropLifecycle !== null) {
      dropLifecycle()
      dropLifecycle = null
    }
  }
}

export function useMusicInstallation(observeLifecycle = false, enabled = true): Installation {
  const epoch = sessionEpoch.value
  const local = enabled && canAccessAdmin(authSession.value) && isLocalMusicOrigin()
  useEffect(() => {
    if (!local) return
    void refreshMusicInstallation(epoch, 'mount')
    return observeLifecycle ? retainMusicLifecycle() : undefined
  }, [epoch, local, observeLifecycle])
  const seen = resourceCache.observe<MusicCapability>(capabilityKey).value
  if (!local) return 'unavailable'
  if (seen.kind === 'loading') return 'loading'
  return seen.kind === 'value' ? seen.data.state : 'unavailable'
}

export function musicCapability(): MusicCapability | undefined {
  const current = resourceCache.observe<MusicCapability>(capabilityKey).value
  return current.kind === 'value' ? current.data : undefined
}

export function activeMusicCapability() {
  const current = musicCapability()
  return current?.state === 'active' ? current : undefined
}

export function isActiveMusicLane(row: MusicLane): boolean {
  const lane = activeMusicCapability()?.lane
  return lane?.instance_id === row.instance_id && lane.incarnation === row.incarnation
}

type Reply<T> = { ok: true; value: T } | { ok: false; code: string; error: string; save_disposition?: 'rejected' | 'unconfirmed' }
export async function bindMusicStudio(signal?: AbortSignal) {
  const capability = activeMusicCapability()
  const epoch = currentSessionEpoch()
  if (!isLocalMusicOrigin()) throw new Error('선택한 작업공간의 Dashboard에서 Music을 여세요.')
  const { readWorkspacePrecondition, toExpectedWorkspaceBody } = await import('../workspaces/work/types')
  if (epoch !== currentSessionEpoch()) throw new Error('작업공간이 바뀌었습니다.')
  const observed = await readWorkspacePrecondition(signal)
  if (!observed.ok) throw new Error(observed.error.message)
  const expected_workspace = toExpectedWorkspaceBody(observed.value)
  const lifetime = (requestSignal?: AbortSignal) => {
    if (signal?.aborted || epoch !== currentSessionEpoch()) throw new Error('작업공간이 바뀌었습니다.')
    return signal && requestSignal ? AbortSignal.any([signal, requestSignal]) : signal ?? requestSignal
  }
  const command = <T>(body: Record<string, unknown>, requestSignal?: AbortSignal) =>
    musicCommand<T>({ ...body, expected_workspace }, lifetime(requestSignal))
  // The private operator route addresses one exact incarnation. Tie that
  // identity to the workspace whose saved project is open in this editor.
  const scope = capability?.workspace
  const lane = scope?.base_path === expected_workspace.base_path && scope.masc_root === expected_workspace.masc_root ? capability?.lane : undefined
  const operator = lane && bindMusicOperator(lane, lifetime)
  const follow = lane && ((changed: () => void) => followMusicLane(lane, changed))
  return { command, keeperAccess: operator?.keeperAccess, recordDiagnostic: operator?.recordDiagnostic, follow }
}

// The server announces each observation of a lane, and it observes the lane
// after every action that can change it, such as a Keeper's edit of a song.
function followMusicLane(lane: MusicLane, changed: () => void): () => void {
  const stops = [
    subscribeObserverFrames(({ data }) => {
      if (isRecord(data) && data.dataset === 'lane_addons' && data.instance_id === lane.instance_id) changed()
    }),
    subscribeObserverReconnect(changed),
    subscribeObserverResync(changed),
  ]
  return () => stops.forEach((stop) => stop())
}

export async function bindMusicCommands(signal?: AbortSignal) {
  return (await bindMusicStudio(signal)).command
}

function bindMusicOperator(lane: MusicLane, lifetime: (signal?: AbortSignal) => AbortSignal | undefined) {
  const invoke = async (action: Record<string, unknown>, signal?: AbortSignal) => {
    const bound = lifetime(signal)
    const check = () => {
      if (bound?.aborted || !canAccessAdmin(authSession.peek()) || !isLocalMusicOrigin() || !isActiveMusicLane(lane))
        throw new Error('Music Lane 연결이 바뀌었습니다. 작업실을 다시 여세요.')
    }
    check()
    const res = await apiMutate<unknown>('POST', '/api/v1/lane-addons/operator', {
      mode: 'invoke', instance_id: lane.instance_id, expected_incarnation: lane.incarnation, arguments: { action },
    }, { signal: bound })
    check()
    if (!res.ok) throw new Error(res.error.message)
    const reply = res.value
    if (!isRecord(reply) || !isRecord(reply.result)) throw new Error('Music Lane의 처리 결과를 읽을 수 없습니다.')
    if (reply.status === 'outcome_unknown') throw new Error('Music Lane에서 요청의 처리 여부를 확인할 수 없습니다.')
    if (reply.status === 'failed_before_effect' && typeof reply.result.message === 'string') throw new Error(reply.result.message)
    if (reply.status !== 'confirmed') throw new Error('Music Lane이 처리를 확인하지 못했습니다.')
    return reply.result
  }
  const keeperAccess = {
    async list(project_id: string, offset: number, signal?: AbortSignal) {
      const result = await invoke({ kind: 'project_keepers', project_id, offset }, signal)
      const { items, total, next_offset } = result
      if (result.offset !== offset || typeof total !== 'number' || !Number.isSafeInteger(total) || total < 0
          || !isStringArray(items) || items.some(name => !name.trim())
          || (items.length && offset + items.length > total)
          || (next_offset === null ? offset + items.length < total : !items.length || next_offset !== offset + items.length || next_offset >= total))
        throw new Error('이 곡의 Keeper 권한 목록을 읽을 수 없습니다.')
      return { items, next_offset }
    },
    async set(project_id: string, keeper: string, enabled: boolean, signal?: AbortSignal) {
      const result = await invoke({ kind: 'set_keeper_access', project_id, keeper, enabled }, signal)
      if (result.project_id !== project_id || result.keeper !== keeper || result.enabled !== enabled)
        throw new Error('요청한 곡과 Keeper의 권한 변경을 확인할 수 없습니다.')
    },
  }
  return {
    keeperAccess,
    async recordDiagnostic(event: string, outcome: string, reason: string) {
      const receipt = await invoke({ kind: 'record_diagnostic', event, outcome, reason })
      if (receipt.recorded !== true) throw new Error('Music Lane 진단 기록을 확인할 수 없습니다.')
    },
  }
}

async function musicCommand<T>(body: unknown, signal?: AbortSignal): Promise<T> {
  const res = await apiMutate<Reply<T>>('POST', '/api/v1/music/command', body, { signal })
  if (!res.ok) throw Object.assign(new Error(res.error.message), { code: res.error.code ?? res.error.kind, status: res.error.status })
  if (res.value?.ok === false) throw Object.assign(new Error(res.value.error), {
    code: res.value.code, studioSaveDisposition: res.value.save_disposition,
  })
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
