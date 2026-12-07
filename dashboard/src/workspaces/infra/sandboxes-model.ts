/**
 * Infra > Sandboxes: what the tab reads from GET /api/v1/infra/sandboxes.
 * sandboxes-words.ts holds the words the tab shows for it.
 *
 * Everything here is pure. The writer is
 * lib/server/server_dashboard_http_infra_sandboxes.ml, and each code is read
 * into the set that file writes. A code this build does not know keeps its raw
 * text and is shown as that text in a warning tone, never as a known state.
 */

import {
  expectOptionalRecordArrayField,
  expectRequiredRecordField,
  expectWireRecord,
  isJsonRecord,
  readCode,
  type CodeRead,
} from '../../lib/wire-decode'

const READ = 'GET /api/v1/infra/sandboxes'

// ── Codes the server writes ─────────────────────────────────────────────

const PROBE_KINDS = ['fresh', 'warming', 'stale', 'error'] as const
const SHIM_STATUSES = ['matched', 'mismatch', 'undeclared', 'unavailable'] as const
/** Where a guest stands in the backend's container list, which keeps stopped
 *  containers. `present` is listed in a state the list does not name as
 *  running or stopped. */
const GUEST_PRESENCES = ['running', 'stopped', 'present', 'absent', 'probe_pending', 'unavailable'] as const
const SOCKET_STATUSES = ['socket_present', 'socket_absent', 'non_socket', 'unreadable'] as const
/** `Keeper_microvm_backend.to_string`, or `unresolved` when the host has no default backend. */
const MICROVM_BACKENDS = ['apple_container', 'microsandbox', 'nerdctl_kata', 'unresolved'] as const
const NETWORK_MODES = ['none', 'inherit', 'policy'] as const
const REACHABILITIES = ['probe_pending', 'reachable', 'unreachable'] as const
/** Why a remote_ssh Keeper is in no pool: it names no endpoint, or names one
 *  the endpoint settings do not declare (dispatch's remote_ssh_endpoint_unknown). */
const BINDING_STATES = ['unbound', 'endpoint_unknown'] as const
const VOLUME_GC_OUTCOMES = ['reported', 'skipped', 'failed'] as const
/** A Keeper whose TOML would not load comes as `keeper:<name>`, one string.
 *  It reads as an unknown scope and shows as written. */
const UNOBSERVED_SCOPES = ['tool_metrics', 'apple_container', 'remote_ssh_endpoints', 'remote_ssh_sessions'] as const
/** Every other reason is the server's own error text. */
const UNOBSERVED_REASONS = ['ssh_active_sessions_unreported'] as const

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
export type UnobservedReason = typeof UNOBSERVED_REASONS[number]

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

export interface SshPool {
  readonly name: string | null
  readonly host: string | null
  readonly port: number | null
  readonly user: string | null
  readonly remoteRoot: string | null
  readonly note: string | null
  readonly maxSessions: number | null
  /** The server does not count these yet and sends null. */
  readonly activeSessions: number | null
  /** Null when the row has no `reachability`. */
  readonly reachability: Reachability | null
  /** The Keepers bound to the pool's endpoint, each once. Null when the row
   *  has no `keeper_sessions`. */
  readonly keepers: readonly string[] | null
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

export interface VolumeGcReport {
  readonly outcome: CodeRead<VolumeGcOutcome>
  /** Unix seconds of the pass. */
  readonly observedAt: number | null
  /** Why a pass was skipped or failed, in the server's words. */
  readonly reason: string | null
  /** What a reported pass counted; null for any other outcome. */
  readonly counts: VolumeGcCounts | null
}

export interface Unobserved {
  readonly scope: CodeRead<UnobservedScope>
  readonly reason: CodeRead<UnobservedReason>
}

export interface SandboxFleet {
  readonly probe: ProbeState
  /** Keepers bound to a configured SSH endpoint, as the server counted them. */
  readonly sshKeepers: number | null
  readonly shim: ShimParity
  readonly guests: readonly MicroVmGuest[]
  readonly pools: readonly SshPool[]
  readonly unbound: readonly UnboundKeeper[]
  readonly docker: readonly DockerKeeper[]
  readonly volumeGc: VolumeGcReport | null
  /** The report as the server sent it, for the raw view. */
  readonly volumeGcRaw: Record<string, unknown> | null
  /** Decoded by the host storage card. */
  readonly hostStorage: Record<string, unknown> | null
  readonly unobserved: readonly Unobserved[]
}

export type SandboxFleetRead = SandboxFleet | { readonly observation: 'pending' }

function text(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  return trimmed === '' ? null : trimmed
}

function finite(raw: unknown): number | null {
  return typeof raw === 'number' && Number.isFinite(raw) ? raw : null
}

function record(raw: unknown): Record<string, unknown> | null {
  return isJsonRecord(raw) ? raw : null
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

function decodeShim(raw: Record<string, unknown>): ShimParity {
  return {
    status: readCode(raw.status, SHIM_STATUSES),
    buildIdentity: text(raw.build_identity),
    shimIdentity: text(raw.shim_identity),
    serverIdentity: text(raw.server_identity),
    detail: text(raw.detail),
  }
}

function decodeGuest(raw: Record<string, unknown>): MicroVmGuest {
  const socket = record(raw.agent_socket)
  const shim = record(raw.shim_parity)
  const size = record(raw.guest_size)
  return {
    keeper: text(raw.keeper),
    guestName: text(raw.guest_name),
    presence: readCode(raw.presence, GUEST_PRESENCES),
    socket: socket === null
      ? null
      : {
          status: readCode(socket.status, SOCKET_STATUSES),
          pathBasename: text(socket.path_basename),
          fileKind: text(socket.file_kind),
        },
    shim: shim === null ? null : decodeShim(shim),
    backend: readCode(raw.backend, MICROVM_BACKENDS),
    network: readCode(raw.network_mode, NETWORK_MODES),
    cpus: size === null ? null : finite(size.cpus),
    memoryMib: size === null ? null : finite(size.memory_mib),
  }
}

function decodePool(raw: Record<string, unknown>): SshPool {
  const reach = record(raw.reachability)
  const sessions: readonly unknown[] | null = Array.isArray(raw.keeper_sessions) ? raw.keeper_sessions : null
  return {
    name: text(raw.pool_name),
    host: text(raw.host),
    port: finite(raw.port),
    user: text(raw.unix_user),
    remoteRoot: text(raw.remote_root),
    note: text(raw.note),
    maxSessions: finite(raw.max_sessions),
    activeSessions: finite(raw.active_sessions),
    reachability: reach === null
      ? null
      : { status: readCode(reach.status, REACHABILITIES), rttMs: finite(reach.rtt_ms), detail: text(reach.detail) },
    keepers: sessions === null ? null : distinctNames(sessions.map((session) => record(session)?.keeper)),
  }
}

function decodeVolumeGc(raw: Record<string, unknown>): VolumeGcReport {
  const outcome = readCode(raw.outcome, VOLUME_GC_OUTCOMES)
  const summary = record(record(raw.answer)?.summary)
  const reported = outcome.kind === 'known' && outcome.code === 'reported'
  return {
    outcome,
    observedAt: finite(raw.observed_at),
    reason: text(raw.reason),
    counts: reported && summary !== null
      ? {
          kept: finite(summary.kept),
          reclaimCandidates: finite(summary.reclaim_candidates),
          reclaimed: finite(summary.reclaimed),
          reclaimFailed: finite(summary.reclaim_failed),
        }
      : null,
  }
}

/**
 * The fleet answer. A list that is not a list of objects fails the read and
 * the error names the list; a field missing from a row reads as not reported.
 */
export function decodeSandboxFleet(raw: unknown): SandboxFleetRead {
  const rec = expectWireRecord(raw, READ)
  if (rec.observation === 'pending' && Object.keys(rec).length === 1) return { observation: 'pending' }
  const probe = expectRequiredRecordField(rec, 'probe_state', READ)
  const summary = expectRequiredRecordField(rec, 'summary', READ)
  const shim = expectRequiredRecordField(rec, 'shim_parity', READ)
  const rows = (field: string) => expectOptionalRecordArrayField<Record<string, unknown>>(rec, field, READ)
  const guests = rows('microvm_guests')
  const pools = rows('ssh_pools')
  const docker = rows('docker_keepers')
  const unbound = rows('ssh_unbound_keepers')
  const unobserved = rows('unobserved_reasons')
  const volumeGcRaw = record(rec.volume_gc_report)
  return {
    probe: {
      kind: readCode(probe.kind, PROBE_KINDS),
      measuredAt: finite(probe.measured_at_unix),
      error: text(probe.error),
    },
    sshKeepers: finite(summary.ssh_keepers),
    shim: decodeShim(shim),
    guests: guests.map(decodeGuest),
    pools: pools.map(decodePool),
    unbound: unbound.map((row) => ({
      keeper: text(row.keeper),
      binding: readCode(row.binding_state, BINDING_STATES),
      endpoint: text(row.remote_endpoint),
    })),
    docker: docker.map((row) => ({ keeper: text(row.keeper), network: readCode(row.network_mode, NETWORK_MODES) })),
    volumeGc: volumeGcRaw === null ? null : decodeVolumeGc(volumeGcRaw),
    volumeGcRaw,
    hostStorage: record(rec.host_storage),
    unobserved: unobserved.map((row) => ({
      scope: readCode(row.scope, UNOBSERVED_SCOPES),
      reason: readCode(row.reason, UNOBSERVED_REASONS),
    })),
  }
}
