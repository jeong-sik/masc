/**
 * Infra > Sandboxes: pure model and Relay decoder for `Query.sandboxes`.
 * `sandboxes-words.ts` holds the words the tab shows for it.
 *
 * The writer is `lib/graphql_sandboxes.ml` (backed by
 * `lib/server/server_dashboard_http_infra_sandboxes.ml`). Any enum or union
 * value this build does not know keeps its raw text as a warning-tone
 * `CodeRead`, never silently coerced into a known state.
 */

import type {
  SandboxesRelayFleetQuery$data,
  SandboxGuestPresence,
  SandboxNetworkMode,
  SandboxProbeKind,
  SandboxSshBindingState,
} from '../../__generated__/SandboxesRelayFleetQuery.graphql'
import { readCode, type CodeRead } from '../../lib/wire-decode'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber } from '../../lib/json-coerce'

// ── Codes the server writes ─────────────────────────────────────────────

const PROBE_KINDS = ['fresh', 'warming', 'stale', 'error'] as const
const SHIM_STATUSES = ['matched', 'mismatch', 'undeclared', 'unavailable'] as const
/** Where a guest stands in the backend's inventory, which keeps stopped
 *  guests. `present` is listed in a state the list does not name as
 *  running or stopped. */
const GUEST_PRESENCES = ['running', 'stopped', 'present', 'absent', 'probe_pending', 'unavailable'] as const
const SOCKET_STATUSES = ['socket_present', 'socket_absent', 'non_socket', 'unreadable'] as const
/** `Keeper_microvm_backend.to_string`, or `unresolved` when the host has no default backend. */
const MICROVM_BACKENDS = ['apple_container', 'microsandbox', 'nerdctl_kata', 'firecracker', 'unresolved'] as const
export const NETWORK_MODES = ['none', 'inherit', 'policy'] as const
const REACHABILITIES = ['probe_pending', 'reachable', 'unreachable'] as const
/** A catalog read error leaves the requested endpoint unresolved. */
const BINDING_STATES = ['unbound', 'endpoint_unknown', 'catalog_unavailable'] as const
const VOLUME_GC_OUTCOMES = ['reported', 'skipped', 'failed'] as const
/** A Keeper whose TOML would not load comes as `keeper:<name>`, one string.
 *  It reads as an unknown scope and shows as written. */
const UNOBSERVED_SCOPES = ['tool_metrics', 'apple_container', 'firecracker', 'remote_ssh_endpoints', 'remote_ssh_sessions'] as const

export type ProbeKind = typeof PROBE_KINDS[number]
export type ShimStatus = typeof SHIM_STATUSES[number]
export type GuestPresence = typeof GUEST_PRESENCES[number]
export type SocketStatus = typeof SOCKET_STATUSES[number]
export type MicroVmBackend = typeof MICROVM_BACKENDS[number]
export type NetworkMode = typeof NETWORK_MODES[number]
export type ReachabilityCode = typeof REACHABILITIES[number]
export type BindingState = typeof BINDING_STATES[number]
export type VolumeGcOutcome = typeof VOLUME_GC_OUTCOMES[number]
export type UnobservedScope = typeof UNOBSERVED_SCOPES[number]

/** Where the commands of a Keeper's sandbox have the internet from. */
export type SandboxInternet =
  /** The Keeper's own setting. `backend` is null for Docker. */
  | {
      readonly from: 'setting'
      readonly network: CodeRead<NetworkMode>
      readonly backend: CodeRead<MicroVmBackend> | null
    }
  /** The machine reached over SSH, whatever that one has. */
  | { readonly from: 'machine' }
  /** A managed Firecracker workspace, whose guests have no network card. */
  | { readonly from: 'nowhere' }

// ── The decoded read ────────────────────────────────────────────────────

export interface ProbeState {
  readonly kind: CodeRead<ProbeKind>
  /** Unix seconds. */
  readonly measuredAt: number | null
  readonly error: string | null
}

export interface ShimParity {
  readonly status: CodeRead<ShimStatus>
  readonly buildIdentity: string | null
  readonly shimIdentity: string | null
  readonly serverIdentity: string | null
  readonly detail: string | null
}

export interface AgentSocket {
  readonly status: CodeRead<SocketStatus>
  readonly pathBasename: string | null
  readonly fileKind: string | null
}

export interface MicroVmGuest {
  readonly keeper: string | null
  readonly guestName: string | null
  readonly presence: CodeRead<GuestPresence>
  /** Null when the row has no `agent_socket`. */
  readonly socket: AgentSocket | null
  /** Null when the row has no `shim_parity`. */
  readonly shim: ShimParity | null
  readonly backend: CodeRead<MicroVmBackend>
  readonly network: CodeRead<NetworkMode>
  readonly cpus: number | null
  readonly memoryMib: number | null
}

export interface Reachability {
  readonly status: CodeRead<ReachabilityCode>
  readonly rttMs: number | null
  readonly detail: string | null
}

/** What the shim on an SSH server last said of itself. The server asks when a
 *  Keeper first runs a command there. */
export type PoolShim =
  | { readonly kind: 'answered'; readonly parity: ShimParity; readonly observedAt: number | null }
  | { readonly kind: 'failed'; readonly detail: string | null }
  | { readonly kind: 'not_asked' }
  | { readonly kind: 'unknown'; readonly raw: string }

export interface SshPool {
  readonly name: string | null
  /** Declared channel, independent of the SSH probe and guest lifecycle. */
  readonly channel: RelayPool['channel']
  readonly host: string | null
  readonly port: number | null
  readonly user: string | null
  readonly remoteRoot: string | null
  readonly note: string | null
  readonly maxSessions: number | null
  /** Null when the row has no `reachability`. */
  readonly reachability: Reachability | null
  readonly shim: PoolShim
  /** The Keepers bound to the pool's endpoint, each once. Null when the row
   *  has no `keeper_sessions`. */
  readonly keepers: readonly string[] | null
  readonly lastDispatch: PoolDispatch
  readonly keeperDispatches: readonly (ObservedDispatch | UndatedDispatch)[]
}

/** A machine folder on this host that kept its old shim when the server
 *  started, with the server's own text for why. */
export interface ShimNotPlaced {
  readonly folder: string | null
  readonly reason: string | null
}

export interface UnboundKeeper {
  readonly keeper: string | null
  readonly binding: CodeRead<BindingState>
  readonly endpoint: string | null
}

export interface DockerKeeper {
  readonly keeper: string | null
  readonly network: CodeRead<NetworkMode>
}

export interface VolumeGcCounts {
  readonly kept: number | null
  readonly reclaimCandidates: number | null
  readonly reclaimed: number | null
  readonly reclaimFailed: number | null
}

export interface ObservedVolumes {
  readonly count: number
  /** Leaves out the volumes counted in `sizeUnknown`. */
  readonly sizeBytes: number
  readonly sizeUnknown: number
}

/** Only the records the server could read contribute to the observed count.
 * Another workspace may still use a volume, so only `masc_sandbox_old_volumes`
 * can say which can be deleted. */
export type LeftVolumes =
  | { readonly kind: 'counted'; readonly observed: ObservedVolumes }
  | { readonly kind: 'partial'; readonly recordsNotRead: number; readonly observed: ObservedVolumes | null }
  | { readonly kind: 'not_read'; readonly reason: string }

export interface VolumeGcReport {
  readonly outcome: CodeRead<VolumeGcOutcome>
  /** Unix seconds of the pass. */
  readonly observedAt: number | null
  /** Why a pass was skipped or failed, in the server's words. */
  readonly reason: string | null
  /** What a reported pass counted; null for any other outcome. */
  readonly counts: VolumeGcCounts | null
  /** Null when the pass could not ask for volumes. */
  readonly leftVolumes: LeftVolumes | null
}

export interface Unobserved {
  readonly scope: CodeRead<UnobservedScope>
  /** The server's own text for why. */
  readonly reason: string | null
}

export interface SandboxFleet {
  readonly probe: ProbeState
  readonly shim: ShimParity
  readonly guests: readonly MicroVmGuest[]
  readonly pools: readonly SshPool[]
  readonly shimsNotPlaced: readonly ShimNotPlaced[]
  readonly unbound: readonly UnboundKeeper[]
  readonly docker: readonly DockerKeeper[]
  readonly volumeGc: VolumeGcReport | null
  /** The report as the server sent it, for the raw view. */
  readonly volumeGcRaw: Record<string, unknown> | null
  /** What the storage cleanup last did for each Keeper. */
  readonly cleanup: KeeperCleanup
  /** Decoded by the host storage card. */
  readonly hostStorage: Record<string, unknown> | null
  readonly unobserved: readonly Unobserved[]
}

export type SandboxFleetRead = SandboxFleet | { readonly observation: 'pending' }

export type SandboxFleetRelayResult = SandboxesRelayFleetQuery$data['sandboxes']
export type KeeperCleanup = SandboxesRelayFleetQuery$data['keeperCleanup']

type FleetSnapshot = Extract<SandboxFleetRelayResult, { readonly __typename: 'SandboxFleetSnapshot' }>
type RelayShimParity = FleetSnapshot['shimParity']
type RelayGuest = FleetSnapshot['microvmGuests'][number]
type RelayPool = FleetSnapshot['sshPools'][number]
type Dispatch = NonNullable<RelayPool['keeperSessions'][number]['lastDispatch']>
type ObservedDispatch = {
  readonly kind: 'observed'
  readonly keeper: string
  readonly event: Exclude<Dispatch, { readonly __typename: '%other' }>
}
type UndatedDispatch = Omit<ObservedDispatch, 'kind'> & { readonly kind: 'undated' }
type PoolDispatch =
  | { readonly kind: 'unseen' }
  | { readonly kind: 'unknown'; readonly raw: string }
  | ObservedDispatch

// The per-Keeper process result is independent of the SSH and shim probes.
// A missing timestamp cannot be ordered against a known event in the pool.
function dispatchEvidence(sessions: RelayPool['keeperSessions']): Pick<SshPool, 'lastDispatch' | 'keeperDispatches'> {
  let latest: ObservedDispatch | undefined
  let unknown: string | undefined
  const byKeeper = new Map<string, ObservedDispatch>()
  const undated = new Map<string, UndatedDispatch>()
  for (const session of sessions) {
    const event = session.lastDispatch
    if (event == null) continue
    if (event.__typename !== 'SandboxPayloadFinished' && event.__typename !== 'SandboxDispatchFailed') {
      unknown ??= event.__typename
      continue
    }
    const keeper = text(session.keeper)
    if (!keeper) {
      unknown ??= '실행 기록의 Keeper를 확인할 수 없습니다.'
      continue
    }
    if (!Number.isFinite(event.atUnix) || event.atUnix <= 0) {
      unknown ??= '실행 기록의 시각을 확인할 수 없습니다.'
      undated.set(keeper, { kind: 'undated', keeper, event })
      continue
    }
    const observed: ObservedDispatch = { kind: 'observed', keeper, event }
    const previous = byKeeper.get(keeper)
    if (!previous || event.atUnix > previous.event.atUnix) byKeeper.set(keeper, observed)
    if (!latest || event.atUnix > latest.event.atUnix) latest = observed
  }
  return {
    lastDispatch: unknown === undefined ? latest ?? { kind: 'unseen' } : { kind: 'unknown', raw: unknown },
    keeperDispatches: [...byKeeper.values(), ...undated.values()],
  }
}

function text(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  return trimmed === '' ? null : trimmed
}

function record(raw: unknown): Record<string, unknown> | null {
  return isRecord(raw) ? raw : null
}

/** Each name once, in the order first seen; blank names dropped. */
function distinctNames(values: readonly unknown[]): readonly string[] {
  const seen = new Set<string>()
  for (const value of values) {
    const name = text(value)
    if (name !== null) seen.add(name)
  }
  return [...seen]
}

function knownCode<K extends string>(code: K): CodeRead<K> {
  return { kind: 'known', code }
}

function unknownCode(raw: string): CodeRead<never> {
  const trimmed = raw.trim()
  return trimmed === '' ? { kind: 'absent' } : { kind: 'unknown', raw: trimmed }
}

function decodeProbeKind(kind: SandboxProbeKind): CodeRead<ProbeKind> {
  switch (kind) {
    case 'FRESH':
      return knownCode('fresh')
    case 'WARMING':
      return knownCode('warming')
    case 'STALE':
      return knownCode('stale')
    case 'ERROR':
      return knownCode('error')
    case '%future added value':
      return unknownCode(kind)
    default: {
      const raw: string = kind
      return readCode(raw.toLowerCase(), PROBE_KINDS)
    }
  }
}

function decodeGuestPresence(presence: SandboxGuestPresence): CodeRead<GuestPresence> {
  switch (presence) {
    case 'RUNNING':
      return knownCode('running')
    case 'STOPPED':
      return knownCode('stopped')
    case 'PRESENT':
      return knownCode('present')
    case 'ABSENT':
      return knownCode('absent')
    case 'PROBE_PENDING':
      return knownCode('probe_pending')
    case 'UNAVAILABLE':
      return knownCode('unavailable')
    case '%future added value':
      return unknownCode(presence)
    default: {
      const raw: string = presence
      return readCode(raw.toLowerCase(), GUEST_PRESENCES)
    }
  }
}

export function decodeNetworkMode(mode: SandboxNetworkMode): CodeRead<NetworkMode> {
  switch (mode) {
    case 'NONE':
      return knownCode('none')
    case 'INHERIT':
      return knownCode('inherit')
    case 'POLICY':
      return knownCode('policy')
    case '%future added value':
      return unknownCode(mode)
    default: {
      const raw: string = mode
      return readCode(raw.toLowerCase(), NETWORK_MODES)
    }
  }
}

export function decodeMicroVmBackend(backend: string): CodeRead<MicroVmBackend> {
  return readCode(backend, MICROVM_BACKENDS)
}

function decodeBindingState(state: SandboxSshBindingState): CodeRead<BindingState> {
  switch (state) {
    case 'UNBOUND':
      return knownCode('unbound')
    case 'ENDPOINT_UNKNOWN':
      return knownCode('endpoint_unknown')
    case 'CATALOG_UNAVAILABLE':
      return knownCode('catalog_unavailable')
    case '%future added value':
      return unknownCode(state)
    default: {
      const raw: string = state
      return readCode(raw.toLowerCase(), BINDING_STATES)
    }
  }
}

function decodeShimParity(shim: RelayShimParity): ShimParity {
  switch (shim.__typename) {
    case 'SandboxShimMatched':
      return {
        status: knownCode('matched'),
        buildIdentity: text(shim.buildIdentity),
        shimIdentity: null,
        serverIdentity: null,
        detail: null,
      }
    case 'SandboxShimMismatch':
      return {
        status: knownCode('mismatch'),
        buildIdentity: null,
        shimIdentity: text(shim.shimIdentity),
        serverIdentity: text(shim.serverIdentity),
        detail: null,
      }
    case 'SandboxShimUndeclared':
      return {
        status: knownCode('undeclared'),
        buildIdentity: null,
        shimIdentity: null,
        serverIdentity: null,
        detail: null,
      }
    case 'SandboxShimUnavailable':
      return {
        status: knownCode('unavailable'),
        buildIdentity: null,
        shimIdentity: null,
        serverIdentity: null,
        detail: text(shim.detail),
      }
    case '%other':
      return {
        status: unknownCode(shim.__typename),
        buildIdentity: null,
        shimIdentity: null,
        serverIdentity: null,
        detail: null,
      }
    default: {
      const exhaustive: never = shim
      const raw = String((exhaustive as { readonly __typename?: unknown }).__typename ?? '')
      return {
        status: unknownCode(raw),
        buildIdentity: null,
        shimIdentity: null,
        serverIdentity: null,
        detail: null,
      }
    }
  }
}

function decodeAgentSocket(socket: RelayGuest['agentSocket']): AgentSocket {
  switch (socket.__typename) {
    case 'SandboxSocketPresent':
      return { status: knownCode('socket_present'), pathBasename: text(socket.pathBasename), fileKind: null }
    case 'SandboxSocketAbsent':
      return { status: knownCode('socket_absent'), pathBasename: text(socket.pathBasename), fileKind: null }
    case 'SandboxSocketNonSocket':
      return { status: knownCode('non_socket'), pathBasename: null, fileKind: text(socket.fileKind) }
    case 'SandboxSocketUnreadable':
      return { status: knownCode('unreadable'), pathBasename: null, fileKind: null }
    case '%other':
      return { status: unknownCode(socket.__typename), pathBasename: null, fileKind: null }
    default: {
      const exhaustive: never = socket
      const raw = String((exhaustive as { readonly __typename?: unknown }).__typename ?? '')
      return { status: unknownCode(raw), pathBasename: null, fileKind: null }
    }
  }
}

function decodeReachability(reach: RelayPool['reachability']): Reachability {
  switch (reach.__typename) {
    case 'SandboxSshProbePending':
      return { status: knownCode('probe_pending'), rttMs: null, detail: null }
    case 'SandboxSshReachable':
      return { status: knownCode('reachable'), rttMs: asFiniteNumber(reach.rttMs), detail: null }
    case 'SandboxSshUnreachable':
      return { status: knownCode('unreachable'), rttMs: null, detail: text(reach.detail) }
    case '%other':
      return { status: unknownCode(reach.__typename), rttMs: null, detail: null }
    default: {
      const exhaustive: never = reach
      const raw = String((exhaustive as { readonly __typename?: unknown }).__typename ?? '')
      return { status: unknownCode(raw), rttMs: null, detail: null }
    }
  }
}

function decodePoolShim(probe: RelayPool['shimProbe']): PoolShim {
  switch (probe.__typename) {
    case 'SandboxShimProbeAnswered':
      return { kind: 'answered', parity: decodeShimParity(probe.shimParity), observedAt: asFiniteNumber(probe.observedAtUnix) }
    case 'SandboxShimProbeFailed':
      return { kind: 'failed', detail: text(probe.detail) }
    case 'SandboxShimProbeNotAsked':
      return { kind: 'not_asked' }
    case '%other':
      return { kind: 'unknown', raw: probe.__typename }
    default: {
      const exhaustive: never = probe
      const raw = String((exhaustive as { readonly __typename?: unknown }).__typename ?? '')
      return { kind: 'unknown', raw }
    }
  }
}

function decodeLeftVolumes(raw: Record<string, unknown> | null): LeftVolumes | null {
  if (raw === null) return null
  const reason = text(raw.error)
  if (reason !== null) return { kind: 'not_read', reason }
  const count = asFiniteNumber(raw.count)
  const sizeBytes = asFiniteNumber(raw.size_bytes)
  const sizeUnknown = asFiniteNumber(raw.size_unknown)
  const recordsNotRead = asFiniteNumber(raw.records_not_read)
  if (count === null || sizeBytes === null || sizeUnknown === null || recordsNotRead === null) return null
  const observed = { count, sizeBytes, sizeUnknown }
  if (recordsNotRead > 0) return { kind: 'partial', recordsNotRead, observed: count === 0 ? null : observed }
  return count === 0 ? null : { kind: 'counted', observed }
}

function decodeVolumeGc(raw: Record<string, unknown>): VolumeGcReport {
  const outcome = readCode(raw.outcome, VOLUME_GC_OUTCOMES)
  const summary = record(record(raw.answer)?.summary)
  const reported = outcome.kind === 'known' && outcome.code === 'reported'
  return {
    outcome,
    observedAt: asFiniteNumber(raw.observed_at),
    reason: text(raw.reason),
    counts: reported && summary !== null
      ? {
          kept: asFiniteNumber(summary.kept),
          reclaimCandidates: asFiniteNumber(summary.reclaim_candidates),
          reclaimed: asFiniteNumber(summary.reclaimed),
          reclaimFailed: asFiniteNumber(summary.reclaim_failed),
        }
      : null,
    leftVolumes: decodeLeftVolumes(record(raw.left_volumes)),
  }
}

function parseOptionalJsonObject(raw: string | null | undefined, field: string): Record<string, unknown> | null {
  if (raw == null) return null
  let parsed: unknown
  try {
    parsed = JSON.parse(raw)
  } catch (cause) {
    const detail = cause instanceof Error ? cause.message : String(cause)
    throw new Error(`Query.sandboxes ${field} is not valid JSON: ${detail}`)
  }
  const obj = record(parsed)
  if (obj === null) {
    throw new Error(`Query.sandboxes ${field} must be a JSON object`)
  }
  return obj
}

function expectRelayObjectArray<T>(raw: readonly T[] | unknown, field: string): readonly T[] {
  if (!Array.isArray(raw)) {
    throw new Error(`Query.sandboxes ${field} must be an array`)
  }
  for (let i = 0; i < raw.length; i += 1) {
    if (!isRecord(raw[i])) {
      throw new Error(`Query.sandboxes ${field}[${i}] must be an object`)
    }
  }
  return raw as readonly T[]
}

export type DecodedSandboxFleetOutcome =
  | { readonly kind: 'ok'; readonly data: SandboxFleetRead }
  | { readonly kind: 'unavailable'; readonly message: string }
  | { readonly kind: 'decode_error'; readonly message: string }

/**
 * Decodes `Query.sandboxes` (`SandboxFleetResult!`), with the cleanup read
 * beside it, into the pure UI read model.
 */
export function decodeSandboxFleetResult(
  result: SandboxFleetRelayResult,
  cleanup: KeeperCleanup,
): DecodedSandboxFleetOutcome {
  switch (result.__typename) {
    case 'SandboxFleetPending':
      return { kind: 'ok', data: { observation: 'pending' } }
    case 'SandboxFleetUnavailable':
      return { kind: 'unavailable', message: text(result.message) ?? '샌드박스 상태를 확인할 수 없습니다.' }
    case 'SandboxFleetSnapshot': {
      let volumeGcRaw: Record<string, unknown> | null
      let hostStorage: Record<string, unknown> | null
      let rawGuests: readonly RelayGuest[]
      let rawPools: readonly RelayPool[]
      let rawShimsNotPlaced: FleetSnapshot['sshShimsNotPlaced']
      let rawUnbound: FleetSnapshot['sshUnboundKeepers']
      let rawDocker: FleetSnapshot['dockerKeepers']
      let rawUnobserved: FleetSnapshot['unobservedReasons']
      try {
        volumeGcRaw = parseOptionalJsonObject(result.volumeGcReportJson, 'volumeGcReportJson')
        hostStorage = parseOptionalJsonObject(result.hostStorageJson, 'hostStorageJson')
        rawGuests = expectRelayObjectArray(result.microvmGuests, 'microvmGuests')
        rawPools = expectRelayObjectArray(result.sshPools, 'sshPools')
        rawShimsNotPlaced = expectRelayObjectArray(result.sshShimsNotPlaced, 'sshShimsNotPlaced')
        rawUnbound = expectRelayObjectArray(result.sshUnboundKeepers, 'sshUnboundKeepers')
        rawDocker = expectRelayObjectArray(result.dockerKeepers, 'dockerKeepers')
        rawUnobserved = expectRelayObjectArray(result.unobservedReasons, 'unobservedReasons')
      } catch (cause) {
        return { kind: 'decode_error', message: cause instanceof Error ? cause.message : String(cause) }
      }
      return {
        kind: 'ok',
        data: {
          probe: {
            kind: decodeProbeKind(result.probeState.kind),
            measuredAt: asFiniteNumber(result.probeState.measuredAtUnix),
            error: text(result.probeState.error),
          },
          shim: decodeShimParity(result.shimParity),
          guests: rawGuests.map((guest) => ({
            keeper: text(guest.keeper),
            guestName: text(guest.guestName),
            presence: decodeGuestPresence(guest.presence),
            socket: decodeAgentSocket(guest.agentSocket),
            shim: decodeShimParity(guest.shimParity),
            backend: decodeMicroVmBackend(guest.backend),
            network: decodeNetworkMode(guest.networkMode),
            cpus: asFiniteNumber(guest.guestSize.cpus),
            memoryMib: asFiniteNumber(guest.guestSize.memoryMib),
          })),
          pools: rawPools.map((pool) => ({
            name: text(pool.poolName),
            channel: pool.channel,
            host: text(pool.host),
            port: asFiniteNumber(pool.port),
            user: text(pool.unixUser),
            remoteRoot: text(pool.remoteRoot),
            note: text(pool.note),
            maxSessions: asFiniteNumber(pool.maxSessions),
            reachability: decodeReachability(pool.reachability),
            shim: decodePoolShim(pool.shimProbe),
            keepers: distinctNames(pool.keeperSessions.map((session) => session.keeper)),
            ...dispatchEvidence(pool.keeperSessions),
          })),
          shimsNotPlaced: rawShimsNotPlaced.map((row) => ({
            folder: text(row.folder),
            reason: text(row.reason),
          })),
          unbound: rawUnbound.map((row) => ({
            keeper: text(row.keeper),
            binding: decodeBindingState(row.bindingState),
            endpoint: text(row.remoteEndpoint),
          })),
          docker: rawDocker.map((row) => ({
            keeper: text(row.keeper),
            network: decodeNetworkMode(row.networkMode),
          })),
          volumeGc: volumeGcRaw === null ? null : decodeVolumeGc(volumeGcRaw),
          volumeGcRaw,
          cleanup,
          hostStorage,
          unobserved: rawUnobserved.map((row) => ({
            scope: readCode(row.scope, UNOBSERVED_SCOPES),
            reason: text(row.reason),
          })),
        },
      }
    }
    case '%other':
      return { kind: 'decode_error', message: `Unsupported SandboxFleetResult variant: ${result.__typename}` }
    default: {
      const exhaustive: never = result
      return {
        kind: 'decode_error',
        message: `Unsupported SandboxFleetResult variant: ${String((exhaustive as { readonly __typename?: unknown }).__typename ?? 'unknown')}`,
      }
    }
  }
}
