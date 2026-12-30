/**
 * Test fixture builders for `SandboxesRelayFleetQuery` (`Query.sandboxes`)
 * and `SandboxesRelayKeeperQuery` (`Query.keeperSandbox`).
 */
import type { KeeperCleanup } from '../workspaces/infra/sandboxes-model'
import { parseGraphqlRequest } from './graphql-request'

export const SANDBOXES_FLEET_GQL_OP = 'SandboxesRelayFleetQuery'
export const KEEPER_SANDBOX_GQL_OP = 'SandboxesRelayKeeperQuery'

export function isSandboxesFleetGqlUrl(url: string): boolean {
  return parseGraphqlRequest(url)?.op === SANDBOXES_FLEET_GQL_OP
}

export function isKeeperSandboxGqlUrl(url: string, keeper?: string): boolean {
  const read = parseGraphqlRequest(url)
  return read?.op === KEEPER_SANDBOX_GQL_OP && (keeper === undefined || read.vars.keeper === keeper)
}

function asRec(v: unknown): Record<string, unknown> | null {
  return v !== null && typeof v === 'object' && !Array.isArray(v) ? (v as Record<string, unknown>) : null
}

function enumUp(v: unknown, fallback: string): string {
  return typeof v === 'string' && v.trim() !== '' ? v.trim().toUpperCase() : fallback
}

function shimParityFromLegacy(raw: unknown): Record<string, unknown> {
  const rec = asRec(raw)
  const status = typeof rec?.status === 'string' ? rec.status : 'undeclared'
  switch (status) {
    case 'matched':
      return {
        __typename: 'SandboxShimMatched',
        buildIdentity: typeof rec?.build_identity === 'string' ? rec.build_identity : '',
      }
    case 'mismatch':
      return {
        __typename: 'SandboxShimMismatch',
        shimIdentity: typeof rec?.shim_identity === 'string' ? rec.shim_identity : '',
        serverIdentity: typeof rec?.server_identity === 'string' ? rec.server_identity : null,
      }
    case 'unavailable':
      return {
        __typename: 'SandboxShimUnavailable',
        detail: typeof rec?.detail === 'string' ? rec.detail : '',
      }
    case 'undeclared':
      return { __typename: 'SandboxShimUndeclared', undeclared: true }
    default:
      return { __typename: status }
  }
}

function agentSocketFromLegacy(raw: unknown): Record<string, unknown> {
  const rec = asRec(raw)
  const status = typeof rec?.status === 'string' ? rec.status : 'socket_absent'
  switch (status) {
    case 'socket_present':
      return {
        __typename: 'SandboxSocketPresent',
        pathBasename: typeof rec?.path_basename === 'string' ? rec.path_basename : '',
      }
    case 'socket_absent':
      return {
        __typename: 'SandboxSocketAbsent',
        pathBasename: typeof rec?.path_basename === 'string' ? rec.path_basename : '',
      }
    case 'non_socket':
      return {
        __typename: 'SandboxSocketNonSocket',
        fileKind: typeof rec?.file_kind === 'string' ? rec.file_kind : '',
      }
    case 'unreadable':
      return { __typename: 'SandboxSocketUnreadable', unreadable: true }
    default:
      return { __typename: status }
  }
}

function reachabilityFromLegacy(raw: unknown): Record<string, unknown> {
  const rec = asRec(raw)
  const status = typeof rec?.status === 'string' ? rec.status : 'probe_pending'
  switch (status) {
    case 'reachable':
      return {
        __typename: 'SandboxSshReachable',
        rttMs: typeof rec?.rtt_ms === 'number' ? rec.rtt_ms : 0,
        measuredAtUnix: typeof rec?.measured_at_unix === 'number' ? rec.measured_at_unix : 0,
      }
    case 'unreachable':
      return {
        __typename: 'SandboxSshUnreachable',
        detail: typeof rec?.detail === 'string' ? rec.detail : '',
        measuredAtUnix: typeof rec?.measured_at_unix === 'number' ? rec.measured_at_unix : 0,
      }
    case 'probe_pending':
      return { __typename: 'SandboxSshProbePending', pending: true }
    default:
      return { __typename: status }
  }
}

/** A pool that says nothing of its shim is one the server has not asked. */
function shimProbeFromLegacy(raw: unknown): Record<string, unknown> {
  const rec = asRec(raw)
  const status = typeof rec?.status === 'string' ? rec.status : 'not_asked'
  switch (status) {
    case 'answered':
      return { __typename: 'SandboxShimProbeAnswered', shimParity: shimParityFromLegacy(rec?.shim_parity),
        observedAtUnix: rec?.observed_at_unix ?? 0 }
    case 'failed':
      return { __typename: 'SandboxShimProbeFailed', detail: typeof rec?.detail === 'string' ? rec.detail : '' }
    case 'not_asked':
      return { __typename: 'SandboxShimProbeNotAsked', notAsked: true }
    default:
      return { __typename: status }
  }
}

export const ZERO_TOOL_METRICS = {
  __typename: 'SandboxToolMeasurement',
  coverage: 'ALL_RECORDED',
  stats: {
    callCount: 0,
    deferredCount: 0,
    failureCount: 0,
    failureUnclassifiedCount: 0,
    totalMs: 0,
    p50Ms: null,
    p95Ms: null,
    maxMs: null,
    failureClasses: {
      dependencyUnavailable: 0,
      runtimeFailure: 0,
      policyRejection: 0,
      workflowRejection: 0,
      operatorCancelled: 0,
    },
  },
}

/** The storage cleanup before its first pass. */
const NO_CLEANUP: KeeperCleanup = { pass: null, results: [] }

/**
 * Converts a fleet fixture written as one flat object (including
 * `{ observation: 'pending' }`) into the GraphQL wire envelope of
 * `SandboxesRelayFleetQuery`.
 */
export function sandboxesFleetFromLegacy(
  raw: Record<string, unknown>,
  keeperCleanup: KeeperCleanup = NO_CLEANUP,
): {
  readonly data: { readonly sandboxes: Record<string, unknown>; readonly keeperCleanup: KeeperCleanup }
} {
  if (raw.observation === 'pending' && Object.keys(raw).length === 1) {
    return sandboxesFleetPendingGqlBody()
  }
  const probe = asRec(raw.probe_state) ?? {}
  const guests = Array.isArray(raw.microvm_guests) ? raw.microvm_guests : []
  const pools = Array.isArray(raw.ssh_pools) ? raw.ssh_pools : []
  const shimsNotPlaced = Array.isArray(raw.ssh_shims_not_placed) ? raw.ssh_shims_not_placed : []
  const unbound = Array.isArray(raw.ssh_unbound_keepers) ? raw.ssh_unbound_keepers : []
  const docker = Array.isArray(raw.docker_keepers) ? raw.docker_keepers : []
  const unobserved = Array.isArray(raw.unobserved_reasons) ? raw.unobserved_reasons : []
  return {
    data: {
      sandboxes: {
        __typename: 'SandboxFleetSnapshot',
        probeState: {
          kind: enumUp(probe.kind, 'FRESH'),
          measuredAtUnix: typeof probe.measured_at_unix === 'number' ? probe.measured_at_unix : null,
          error: typeof probe.error === 'string' ? probe.error : null,
        },
        shimParity: shimParityFromLegacy(raw.shim_parity),
        microvmGuests: guests.map((g) => {
          const rec = asRec(g) ?? {}
          const size = asRec(rec.guest_size) ?? {}
          return {
            keeper: typeof rec.keeper === 'string' ? rec.keeper : '',
            guestName: typeof rec.guest_name === 'string' ? rec.guest_name : '',
            presence: enumUp(rec.presence, 'PROBE_PENDING'),
            backend: typeof rec.backend === 'string' ? rec.backend : 'unresolved',
            networkMode: enumUp(rec.network_mode, 'NONE'),
            guestSize: {
              cpus: typeof size.cpus === 'number' ? size.cpus : null,
              memoryMib: typeof size.memory_mib === 'number' ? size.memory_mib : null,
            },
            agentSocket: agentSocketFromLegacy(rec.agent_socket),
            shimParity: shimParityFromLegacy(rec.shim_parity),
          }
        }),
        sshPools: pools.map((p) => {
          const rec = asRec(p) ?? {}
          const sessions = Array.isArray(rec.keeper_sessions) ? rec.keeper_sessions : []
          return {
            poolName: typeof rec.pool_name === 'string' ? rec.pool_name : '',
            channel: rec.channel ?? 'SHELL',
            host: typeof rec.host === 'string' ? rec.host : '',
            port: typeof rec.port === 'number' ? rec.port : 22,
            unixUser: typeof rec.unix_user === 'string' ? rec.unix_user : '',
            remoteRoot: typeof rec.remote_root === 'string' ? rec.remote_root : '',
            note: typeof rec.note === 'string' ? rec.note : null,
            maxSessions: typeof rec.max_sessions === 'number' ? rec.max_sessions : 0,
            reachability: reachabilityFromLegacy(rec.reachability),
            shimProbe: shimProbeFromLegacy(rec.shim_probe),
            keeperSessions: sessions.map((s) => {
              const sr = asRec(s) ?? {}
              return { keeper: typeof sr.keeper === 'string' ? sr.keeper : '', lastDispatch: sr.last_dispatch ?? null }
            }),
          }
        }),
        sshShimsNotPlaced: shimsNotPlaced.map((s) => {
          const rec = asRec(s) ?? {}
          return {
            folder: typeof rec.folder === 'string' ? rec.folder : '',
            reason: typeof rec.reason === 'string' ? rec.reason : '',
          }
        }),
        sshUnboundKeepers: unbound.map((u) => {
          const rec = asRec(u) ?? {}
          return {
            keeper: typeof rec.keeper === 'string' ? rec.keeper : '',
            bindingState: enumUp(rec.binding_state, 'UNBOUND'),
            remoteEndpoint: typeof rec.remote_endpoint === 'string' ? rec.remote_endpoint : null,
          }
        }),
        dockerKeepers: docker.map((d) => {
          const rec = asRec(d) ?? {}
          return {
            keeper: typeof rec.keeper === 'string' ? rec.keeper : '',
            networkMode: enumUp(rec.network_mode, 'NONE'),
          }
        }),
        volumeGcReportJson: raw.volume_gc_report != null ? JSON.stringify(raw.volume_gc_report) : null,
        hostStorageJson: raw.host_storage != null ? JSON.stringify(raw.host_storage) : null,
        unobservedReasons: unobserved.map((u) => {
          const rec = asRec(u) ?? {}
          return {
            scope: typeof rec.scope === 'string' ? rec.scope : '',
            reason: typeof rec.reason === 'string' ? rec.reason : '',
          }
        }),
      },
      keeperCleanup,
    },
  }
}

export function sandboxesFleetPendingGqlBody(): {
  readonly data: { readonly sandboxes: Record<string, unknown>; readonly keeperCleanup: KeeperCleanup }
} {
  return { data: { sandboxes: { __typename: 'SandboxFleetPending', pending: true }, keeperCleanup: NO_CLEANUP } }
}

export function sandboxesFleetUnavailableGqlBody(message: string): {
  readonly data: { readonly sandboxes: Record<string, unknown>; readonly keeperCleanup: KeeperCleanup }
} {
  return { data: { sandboxes: { __typename: 'SandboxFleetUnavailable', message }, keeperCleanup: NO_CLEANUP } }
}

export function keeperSandboxFoundGqlBody(opts: {
  readonly toolMetrics?: Record<string, unknown>
  readonly keeper: string
  readonly probeKind?: 'FRESH' | 'WARMING' | 'STALE' | 'ERROR'
  readonly backend?: 'microvm' | 'docker' | 'ssh_unbound' | 'ssh_bound'
  /** What runs the guest of a `microvm`. */
  readonly guestBackend?: string
  readonly networkMode?: 'NONE' | 'INHERIT' | 'POLICY'
  /** How the machine of an `ssh_bound` is reached. */
  readonly channel?: 'SHELL' | 'FIRECRACKER_DEFAULT' | 'FIRECRACKER_POOL'
  readonly measuredAtUnix?: number
}): { readonly data: { readonly keeperSandbox: Record<string, unknown> } } {
  const kind = opts.backend ?? 'microvm'
  let sandbox: Record<string, unknown>
  if (kind === 'docker') {
    sandbox = {
      __typename: 'SandboxDockerKeeper',
      keeper: opts.keeper,
      backend: 'docker',
      networkMode: opts.networkMode ?? 'NONE',
      toolMetrics24h: opts.toolMetrics ?? ZERO_TOOL_METRICS,
    }
  } else if (kind === 'ssh_unbound') {
    sandbox = {
      __typename: 'SandboxSshUnboundKeeper',
      keeper: opts.keeper,
      backend: 'remote_ssh',
      bindingState: 'UNBOUND',
      remoteEndpoint: null,
      toolMetrics24h: opts.toolMetrics ?? ZERO_TOOL_METRICS,
    }
  } else if (kind === 'ssh_bound') {
    sandbox = {
      __typename: 'SandboxSshBoundKeeper',
      keeper: opts.keeper,
      backend: 'remote_ssh',
      pool: {
        poolName: 'pool-a',
        channel: opts.channel ?? 'SHELL',
        host: '10.0.0.1',
        port: 22,
        unixUser: 'masc',
        remoteRoot: '/srv/masc',
        note: null,
        privateHome: false,
        maxSessions: 4,
        activeSessions: 1,
        reachability: { __typename: 'SandboxSshReachable', rttMs: 2.5, measuredAtUnix: 1_700_000_000 },
        shimProbe: { __typename: 'SandboxShimProbeNotAsked', notAsked: true },
      },
      session: {
        keeper: opts.keeper,
        lastDispatch: null,
        toolMetrics24h: opts.toolMetrics ?? ZERO_TOOL_METRICS,
      },
    }
  } else {
    sandbox = {
      __typename: 'SandboxMicrovmGuest',
      keeper: opts.keeper,
      backend: opts.guestBackend ?? 'microvm',
      guestName: `guest-${opts.keeper}`,
      presence: 'RUNNING',
      networkMode: opts.networkMode ?? 'NONE',
      guestSize: { cpus: 2, memoryMib: 2048 },
      volume: { __typename: 'SandboxWorkVolumeDeclared', name: `vol-${opts.keeper}` },
      agentSocket: { __typename: 'SandboxSocketPresent', pathBasename: 'agent.sock' },
      shimParity: { __typename: 'SandboxShimMatched', buildIdentity: 'sha-1' },
      toolMetrics24h: opts.toolMetrics ?? ZERO_TOOL_METRICS,
    }
  }
  return {
    data: {
      keeperSandbox: {
        __typename: 'KeeperSandboxFound',
        keeper: opts.keeper,
        probeState: {
          kind: opts.probeKind ?? 'FRESH',
          measuredAtUnix: opts.measuredAtUnix ?? 1_700_000_000,
          error: null,
        },
        sandbox,
      },
    },
  }
}

export function keeperSandboxPendingGqlBody(message = 'sandbox probe pending') {
  return { data: { keeperSandbox: { __typename: 'KeeperSandboxPending', message } } }
}

export function keeperSandboxNotFoundGqlBody(message = 'sandbox telemetry missing') {
  return { data: { keeperSandbox: { __typename: 'KeeperSandboxNotFound', message } } }
}

export function keeperSandboxForbiddenGqlBody(message = 'not owner') {
  return {
    data: null,
    errors: [{ message, extensions: { code: 'FORBIDDEN' } }],
  }
}
