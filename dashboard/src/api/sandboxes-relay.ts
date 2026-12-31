/**
 * Shared Relay GraphQL readers for `Query.sandboxes` and `Query.keeperSandbox`.
 *
 * The probe is `POST /api/v1/infra/sandboxes/probe`. Uses
 * `fetchRelaySnapshot` so fresh reads after probe mutations never rejoin a
 * stale in-flight Relay query, and preserves `CanAdmin` / `Sandbox_or_stop`
 * `FORBIDDEN` classification via `core/relay-environment.ts`.
 */

import { graphql, readInlineData } from 'relay-runtime'
import { readToolSeriesStat } from './tool-series-stat'
import type {
  SandboxesRelayToolMetrics_usage$data,
  SandboxesRelayToolMetrics_usage$key,
} from '../__generated__/SandboxesRelayToolMetrics_usage.graphql'
import type { SandboxesRelayFleetQuery } from '../__generated__/SandboxesRelayFleetQuery.graphql'
import type {
  SandboxBootChange,
  SandboxDispatchFailure,
  SandboxesRelayKeeperQuery,
  SandboxesRelayKeeperQuery$data,
  SandboxGuestPresence,
  SandboxNetworkMode,
  SandboxProbeKind,
  SandboxProcessStatus,
  SandboxSshBindingState,
  SandboxSshChannel,
} from '../__generated__/SandboxesRelayKeeperQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import {
  decodeMicroVmBackend,
  decodeNetworkMode,
  decodeSandboxFleetResult,
  type SandboxFleetRead,
  type SandboxInternet,
} from '../workspaces/infra/sandboxes-model'
import type { KeeperSandboxData, SandboxToolObservation } from '../workspaces/keepers/types'
import { decodeFailed } from '../core/transport'

export const sandboxesRelayFleetQuery = graphql`
  query SandboxesRelayFleetQuery {
    sandboxes {
      __typename
      ... on SandboxFleetPending {
        pending
      }
      ... on SandboxFleetUnavailable {
        message
      }
      ... on SandboxFleetSnapshot {
        probeState {
          kind
          measuredAtUnix
          error
        }
        shimParity {
          __typename
          ... on SandboxShimMatched {
            buildIdentity
          }
          ... on SandboxShimMismatch {
            shimIdentity
            serverIdentity
          }
          ... on SandboxShimUndeclared {
            undeclared
          }
          ... on SandboxShimUnavailable {
            detail
          }
        }
        microvmGuests {
          keeper
          guestName
          presence
          backend
          networkMode
          guestSize {
            cpus
            memoryMib
          }
          agentSocket {
            __typename
            ... on SandboxSocketPresent {
              pathBasename
            }
            ... on SandboxSocketAbsent {
              pathBasename
            }
            ... on SandboxSocketNonSocket {
              fileKind
            }
            ... on SandboxSocketUnreadable {
              unreadable
            }
          }
          shimParity {
            __typename
            ... on SandboxShimMatched {
              buildIdentity
            }
            ... on SandboxShimMismatch {
              shimIdentity
              serverIdentity
            }
            ... on SandboxShimUndeclared {
              undeclared
            }
            ... on SandboxShimUnavailable {
              detail
            }
          }
        }
        sshPools {
          poolName
          channel
          host
          port
          unixUser
          remoteRoot
          note
          maxSessions
          reachability {
            __typename
            ... on SandboxSshProbePending {
              pending
            }
            ... on SandboxSshReachable {
              rttMs
            }
            ... on SandboxSshUnreachable {
              detail
            }
          }
          shimProbe {
            __typename
            ... on SandboxShimProbeAnswered {
              observedAtUnix
              shimParity {
                __typename
                ... on SandboxShimMatched {
                  buildIdentity
                }
                ... on SandboxShimMismatch {
                  shimIdentity
                  serverIdentity
                }
                ... on SandboxShimUndeclared {
                  undeclared
                }
                ... on SandboxShimUnavailable {
                  detail
                }
              }
            }
            ... on SandboxShimProbeFailed {
              detail
            }
            ... on SandboxShimProbeNotAsked {
              notAsked
            }
          }
          keeperSessions {
            keeper
            lastDispatch {
              __typename
              ... on SandboxPayloadFinished {
                atUnix
                processStatus
                code
              }
              ... on SandboxDispatchFailed {
                atUnix
                failure
              }
            }
          }
        }
        sshShimsNotPlaced {
          folder
          reason
        }
        sshUnboundKeepers {
          keeper
          bindingState
          remoteEndpoint
        }
        dockerKeepers {
          keeper
          networkMode
        }
        volumeGcReportJson
        hostStorageJson
        unobservedReasons {
          scope
          reason
        }
      }
    }
    keeperCleanup {
      pass {
        startedAt
        owners
        scheduled
        notTheOperators
        noStep
        switchedOff
        withoutMeta
        stillRunning
        unreadable {
          keeper
          reason
        }
        steps {
          step
          enabled
          selected
        }
      }
      results {
        keeper
        step
        outcome
        reason
        needsLook
        removed
        notRemoved
        kept
        freedBytes
        availableBytes
        finishedAt
        reclaimedAt
      }
    }
  }
`

const sandboxToolMetrics = graphql`
  fragment SandboxesRelayToolMetrics_usage on SandboxToolMetrics24h @inline {
    __typename
    ... on SandboxToolMeasurement {
      coverage
      stats { ...ToolSeriesStat_stat }
    }
    ... on SandboxToolUnobserved { reason }
  }
`

export const sandboxesRelayKeeperQuery = graphql`
  query SandboxesRelayKeeperQuery($keeper: String!) {
    keeperSandbox(keeper: $keeper) {
      __typename
      ... on KeeperSandboxPending {
        message
      }
      ... on KeeperSandboxNotFound {
        message
      }
      ... on KeeperSandboxInvalidName {
        message
      }
      ... on KeeperSandboxUnavailable {
        message
      }
      ... on KeeperSandboxFound {
        keeper
        probeState {
          kind
          measuredAtUnix
          error
        }
        sandbox {
          __typename
          ... on SandboxMicrovmGuest {
            keeper
            backend
            guestName
            presence
            networkMode
            guestSize {
              cpus
              memoryMib
            }
            volume {
              __typename
              ... on SandboxWorkVolumeDeclared {
                name
              }
              ... on SandboxWorkVolumeInvalid {
                detail
              }
            }
            agentSocket {
              __typename
              ... on SandboxSocketPresent {
                pathBasename
              }
              ... on SandboxSocketAbsent {
                pathBasename
              }
              ... on SandboxSocketNonSocket {
                fileKind
              }
              ... on SandboxSocketUnreadable {
                unreadable
              }
            }
            shimParity {
              __typename
              ... on SandboxShimMatched {
                buildIdentity
              }
              ... on SandboxShimMismatch {
                shimIdentity
                serverIdentity
              }
              ... on SandboxShimUndeclared {
                undeclared
              }
              ... on SandboxShimUnavailable {
                detail
              }
            }
            toolMetrics24h { ...SandboxesRelayToolMetrics_usage }
          }
          ... on SandboxSshBoundKeeper {
            keeper
            backend
            pool {
              poolName
              channel
              host
              port
              unixUser
              remoteRoot
              note
              privateHome
              maxSessions
              activeSessions
              reachability {
                __typename
                ... on SandboxSshProbePending {
                  pending
                }
                ... on SandboxSshReachable {
                  rttMs
                  measuredAtUnix
                }
                ... on SandboxSshUnreachable {
                  detail
                  measuredAtUnix
                }
              }
              shimProbe {
                __typename
                ... on SandboxShimProbeAnswered {
                  protocolMajor
                  release
                  capabilities
                  observedAtUnix
                  bootChange
                  shimParity {
                    __typename
                    ... on SandboxShimMatched {
                      buildIdentity
                    }
                    ... on SandboxShimMismatch {
                      shimIdentity
                      serverIdentity
                    }
                    ... on SandboxShimUndeclared {
                      undeclared
                    }
                    ... on SandboxShimUnavailable {
                      detail
                    }
                  }
                }
                ... on SandboxShimProbeFailed {
                  atUnix
                  detail
                }
                ... on SandboxShimProbeNotAsked {
                  notAsked
                }
              }
            }
            session {
              keeper
              lastDispatch {
                __typename
                ... on SandboxPayloadFinished {
                  atUnix
                  processStatus
                  code
                }
                ... on SandboxDispatchFailed {
                  atUnix
                  failure
                  detail
                }
              }
              toolMetrics24h { ...SandboxesRelayToolMetrics_usage }
            }
          }
          ... on SandboxSshUnboundKeeper {
            keeper
            backend
            bindingState
            remoteEndpoint
            toolMetrics24h { ...SandboxesRelayToolMetrics_usage }
          }
          ... on SandboxDockerKeeper {
            keeper
            backend
            networkMode
            toolMetrics24h { ...SandboxesRelayToolMetrics_usage }
          }
        }
      }
    }
  }
`

export type KeeperSandboxRelayResult = SandboxesRelayKeeperQuery$data['keeperSandbox']
type FoundSandbox = Extract<KeeperSandboxRelayResult, { readonly __typename: 'KeeperSandboxFound' }>['sandbox']
type MicrovmSandbox = Extract<FoundSandbox, { readonly __typename: 'SandboxMicrovmGuest' }>
type SshBoundSandbox = Extract<FoundSandbox, { readonly __typename: 'SandboxSshBoundKeeper' }>

function probeKindWire(kind: SandboxProbeKind | null | undefined): string {
  if (kind == null) return 'unknown'
  switch (kind) {
    case 'FRESH':
      return 'fresh'
    case 'WARMING':
      return 'warming'
    case 'STALE':
      return 'stale'
    case 'ERROR':
      return 'error'
    case '%future added value':
      return 'unknown'
    default: {
      const raw: string = kind
      return raw.toLowerCase()
    }
  }
}

function guestPresenceWire(presence: SandboxGuestPresence): string {
  switch (presence) {
    case 'PROBE_PENDING':
      return 'probe_pending'
    case 'RUNNING':
      return 'running'
    case 'STOPPED':
      return 'stopped'
    case 'PRESENT':
      return 'present'
    case 'ABSENT':
      return 'absent'
    case 'UNAVAILABLE':
      return 'unavailable'
    case '%future added value':
      return 'unknown'
    default: {
      const raw: string = presence
      return raw.toLowerCase()
    }
  }
}

function networkModeWire(mode: SandboxNetworkMode): string {
  switch (mode) {
    case 'INHERIT':
      return 'inherit'
    case 'NONE':
      return 'none'
    case 'POLICY':
      return 'policy'
    case '%future added value':
      return 'unknown'
    default: {
      const raw: string = mode
      return raw.toLowerCase()
    }
  }
}

function bindingStateWire(state: SandboxSshBindingState): string {
  switch (state) {
    case 'UNBOUND':
      return 'unbound'
    case 'ENDPOINT_UNKNOWN':
      return 'endpoint_unknown'
    case 'CATALOG_UNAVAILABLE':
      return 'catalog_unavailable'
    case '%future added value':
      return 'unknown'
    default: {
      const raw: string = state
      return raw.toLowerCase()
    }
  }
}

function bootChangeWire(change: SandboxBootChange): string {
  switch (change) {
    case 'UNREPORTED':
      return 'unreported'
    case 'FIRST':
      return 'first'
    case 'UNCHANGED':
      return 'unchanged'
    case 'CHANGED':
      return 'changed'
    case '%future added value':
      return 'unknown'
    default: {
      const raw: string = change
      return raw.toLowerCase()
    }
  }
}

function processStatusWire(status: SandboxProcessStatus): string {
  switch (status) {
    case 'EXITED':
      return 'exited'
    case 'SIGNALED':
      return 'signaled'
    case 'STOPPED':
      return 'stopped'
    case '%future added value':
      return 'unknown'
    default: {
      const raw: string = status
      return raw.toLowerCase()
    }
  }
}

function dispatchFailureWire(failure: SandboxDispatchFailure): string {
  switch (failure) {
    case 'LOCAL_TIMEOUT':
      return 'local_timeout'
    case 'REMOTE_TIMEOUT':
      return 'remote_timeout'
    case 'TRANSPORT_FAILED':
      return 'transport_failed'
    case 'SHIM_REFUSED':
      return 'shim_refused'
    case 'TRAILER_DISAGREEMENT':
      return 'trailer_disagreement'
    case '%future added value':
      return 'unknown'
    default: {
      const raw: string = failure
      return raw.toLowerCase()
    }
  }
}

function projectToolMetrics(ref: SandboxesRelayToolMetrics_usage$key): SandboxToolObservation | null {
  const observation: SandboxesRelayToolMetrics_usage$data = readInlineData(sandboxToolMetrics, ref)
  if (!observation) return null
  switch (observation.__typename) {
    case 'SandboxToolMeasurement': {
      const { coverage } = observation
      if (coverage !== 'ALL_RECORDED' && coverage !== 'ATTRIBUTED_ONLY') return null
      const stats = readToolSeriesStat(observation.stats)
      if (!stats) return null
      return {
        state: 'measured',
        coverage: coverage === 'ALL_RECORDED' ? 'all_recorded' : 'attributed_only',
        stats,
      }
    }
    case 'SandboxToolUnobserved':
      switch (observation.reason) {
        case 'NOT_REQUESTED': return { state: 'unobserved', reason: 'not_requested' }
        case 'READ_FAILED': return { state: 'unobserved', reason: 'read_failed' }
        case 'CALLER_OMITTED': return { state: 'unobserved', reason: 'caller_omitted' }
        default: return null
      }
    default: {
      const unnamed: '%other' = observation.__typename
      void unnamed
      return null
    }
  }
}

function projectAgentSocket(socket: MicrovmSandbox['agentSocket']): Record<string, unknown> {
  switch (socket.__typename) {
    case 'SandboxSocketPresent':
      return { status: 'socket_present', exists: true, path_basename: socket.pathBasename }
    case 'SandboxSocketAbsent':
      return { status: 'socket_absent', exists: false, path_basename: socket.pathBasename }
    case 'SandboxSocketNonSocket':
      return { status: 'non_socket', exists: true, file_kind: socket.fileKind }
    case 'SandboxSocketUnreadable':
      return { status: 'unreadable', exists: false }
    case '%other':
      return { status: socket.__typename }
    default: {
      const exhaustive: never = socket
      return { status: String((exhaustive as { readonly __typename?: unknown }).__typename ?? 'unknown') }
    }
  }
}

function projectShimParity(shim: MicrovmSandbox['shimParity']): Record<string, unknown> {
  switch (shim.__typename) {
    case 'SandboxShimMatched':
      return { status: 'matched', build_identity: shim.buildIdentity }
    case 'SandboxShimMismatch':
      return {
        status: 'mismatch',
        shim_identity: shim.shimIdentity,
        server_identity: shim.serverIdentity,
      }
    case 'SandboxShimUndeclared':
      return { status: 'undeclared' }
    case 'SandboxShimUnavailable':
      return { status: 'unavailable', detail: shim.detail }
    case '%other':
      return { status: shim.__typename }
    default: {
      const exhaustive: never = shim
      return { status: String((exhaustive as { readonly __typename?: unknown }).__typename ?? 'unknown') }
    }
  }
}

function projectWorkVolume(volume: MicrovmSandbox['volume']): Record<string, unknown> {
  switch (volume.__typename) {
    case 'SandboxWorkVolumeDeclared':
      return { status: 'declared', name: volume.name }
    case 'SandboxWorkVolumeInvalid':
      return { status: 'invalid', name: null, detail: volume.detail }
    case '%other':
      return { status: volume.__typename }
    default: {
      const exhaustive: never = volume
      return { status: String((exhaustive as { readonly __typename?: unknown }).__typename ?? 'unknown') }
    }
  }
}

function projectSshReachability(reach: SshBoundSandbox['pool']['reachability']): Record<string, unknown> {
  switch (reach.__typename) {
    case 'SandboxSshProbePending':
      return { status: 'probe_pending' }
    case 'SandboxSshReachable':
      return { status: 'reachable', rtt_ms: reach.rttMs, measured_at_unix: reach.measuredAtUnix }
    case 'SandboxSshUnreachable':
      return { status: 'unreachable', detail: reach.detail, measured_at_unix: reach.measuredAtUnix }
    case '%other':
      return { status: reach.__typename }
    default: {
      const exhaustive: never = reach
      return { status: String((exhaustive as { readonly __typename?: unknown }).__typename ?? 'unknown') }
    }
  }
}

function projectShimProbe(probe: SshBoundSandbox['pool']['shimProbe']): Record<string, unknown> {
  switch (probe.__typename) {
    case 'SandboxShimProbeAnswered':
      return {
        status: 'answered',
        protocol_major: probe.protocolMajor,
        release: probe.release,
        capabilities: [...probe.capabilities],
        observed_at_unix: probe.observedAtUnix,
        boot_change: bootChangeWire(probe.bootChange),
        shim_parity: projectShimParity(probe.shimParity),
      }
    case 'SandboxShimProbeFailed':
      return { status: 'failed', at_unix: probe.atUnix, detail: probe.detail }
    case 'SandboxShimProbeNotAsked':
      return { status: 'not_asked' }
    case '%other':
      return { status: probe.__typename }
    default: {
      const exhaustive: never = probe
      return { status: String((exhaustive as { readonly __typename?: unknown }).__typename ?? 'unknown') }
    }
  }
}

function projectLastDispatch(
  dispatch: SshBoundSandbox['session']['lastDispatch'],
): Record<string, unknown> | null {
  if (dispatch == null) return null
  switch (dispatch.__typename) {
    case 'SandboxPayloadFinished':
      return {
        kind: 'payload_finished',
        at_unix: dispatch.atUnix,
        process_status: processStatusWire(dispatch.processStatus),
        code: dispatch.code,
      }
    case 'SandboxDispatchFailed':
      return {
        kind: 'dispatch_failed',
        at_unix: dispatch.atUnix,
        failure: dispatchFailureWire(dispatch.failure),
        detail: dispatch.detail,
      }
    case '%other':
      return { kind: dispatch.__typename }
    default: {
      const exhaustive: never = dispatch
      return { kind: String((exhaustive as { readonly __typename?: unknown }).__typename ?? 'unknown') }
    }
  }
}

function sshInternet(channel: SandboxSshChannel): SandboxInternet | null {
  switch (channel) {
    case 'SHELL':
      return { from: 'machine' }
    case 'FIRECRACKER_DEFAULT':
    case 'FIRECRACKER_POOL':
      return { from: 'nowhere' }
    case '%future added value':
      return null
    default: {
      const unread: never = channel
      void unread
      return null
    }
  }
}

function projectKeeperSandboxDetail(
  sandbox: FoundSandbox,
  metrics: SandboxToolObservation,
): Pick<KeeperSandboxData, 'backend' | 'internet' | 'summary'> | null {
  switch (sandbox.__typename) {
    case 'SandboxMicrovmGuest':
      return {
        backend: sandbox.backend || 'microvm',
        internet: {
          from: 'setting', network: decodeNetworkMode(sandbox.networkMode), backend: decodeMicroVmBackend(sandbox.backend),
        },
        summary: {
          keeper: sandbox.keeper,
          backend: sandbox.backend,
          guest_name: sandbox.guestName,
          presence: guestPresenceWire(sandbox.presence),
          network_mode: networkModeWire(sandbox.networkMode),
          guest_size: {
            cpus: sandbox.guestSize.cpus,
            memory_mib: sandbox.guestSize.memoryMib,
          },
          volume: projectWorkVolume(sandbox.volume),
          agent_socket: projectAgentSocket(sandbox.agentSocket),
          shim_parity: projectShimParity(sandbox.shimParity),
          tool_metrics_24h: metrics,
        },
      }
    case 'SandboxSshBoundKeeper':
      return {
        backend: sandbox.backend || 'remote_ssh',
        internet: sshInternet(sandbox.pool.channel),
        summary: {
          keeper: sandbox.keeper,
          backend: sandbox.backend,
          pool: {
            pool_name: sandbox.pool.poolName,
            channel: sandbox.pool.channel,
            host: sandbox.pool.host,
            port: sandbox.pool.port,
            unix_user: sandbox.pool.unixUser,
            remote_root: sandbox.pool.remoteRoot,
            note: sandbox.pool.note,
            private_home: sandbox.pool.privateHome,
            max_sessions: sandbox.pool.maxSessions,
            active_sessions: sandbox.pool.activeSessions,
            reachability: projectSshReachability(sandbox.pool.reachability),
            shim_probe: projectShimProbe(sandbox.pool.shimProbe),
          },
          session: {
            keeper: sandbox.session.keeper,
            last_dispatch: projectLastDispatch(sandbox.session.lastDispatch),
            tool_metrics_24h: metrics,
          },
        },
      }
    case 'SandboxSshUnboundKeeper':
      return {
        backend: sandbox.backend || 'remote_ssh',
        internet: null,
        summary: {
          keeper: sandbox.keeper,
          backend: sandbox.backend,
          binding_state: bindingStateWire(sandbox.bindingState),
          remote_endpoint: sandbox.remoteEndpoint,
          tool_metrics_24h: metrics,
        },
      }
    case 'SandboxDockerKeeper':
      return {
        backend: sandbox.backend || 'docker',
        internet: { from: 'setting', network: decodeNetworkMode(sandbox.networkMode), backend: null },
        summary: {
          keeper: sandbox.keeper,
          backend: sandbox.backend,
          network_mode: networkModeWire(sandbox.networkMode),
          tool_metrics_24h: metrics,
        },
      }
    case '%other':
      return null
    default: {
      const exhaustive: never = sandbox
      void exhaustive
      return null
    }
  }
}

export function decodeKeeperSandboxResult(
  keeper: string,
  result: KeeperSandboxRelayResult,
): Result<KeeperSandboxData | 'pending' | null, ApiError> {
  switch (result.__typename) {
    case 'KeeperSandboxPending':
      return ok('pending' as const)
    case 'KeeperSandboxNotFound':
      return ok(null)
    case 'KeeperSandboxInvalidName':
      return err({
        kind: 'validation',
        status: 400,
        code: 'invalid_keeper_name',
        message: result.message || 'Invalid Keeper name',
        retryable: false,
      })
    case 'KeeperSandboxUnavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'sandbox_unavailable',
        message: result.message || '샌드박스 상태를 확인할 수 없습니다.',
        retryable: true,
      })
    case 'KeeperSandboxFound': {
      if (result.keeper !== keeper) {
        return err(decodeFailed('Invalid sandbox observation for this Keeper'))
      }
      const sandbox = result.sandbox
      if (!('keeper' in sandbox)) return err(decodeFailed(`Unsupported sandbox detail: ${sandbox.__typename}`))
      const caller = sandbox.__typename === 'SandboxSshBoundKeeper' ? sandbox.session : sandbox
      if (sandbox.keeper !== keeper || caller.keeper !== keeper) {
        return err(decodeFailed('Sandbox and caller identity must match the requested Keeper'))
      }
      const toolMetrics = projectToolMetrics(caller.toolMetrics24h)
      if (!toolMetrics) return err(decodeFailed('Invalid sandbox tool observation'))
      const projected = projectKeeperSandboxDetail(sandbox, toolMetrics)
      if (projected === null) {
        return err(decodeFailed(`Unsupported KeeperSandboxDetail variant: ${result.sandbox.__typename}`))
      }
      return ok({
        keeper,
        probe_kind: probeKindWire(result.probeState?.kind),
        ...projected,
        toolMetrics,
      })
    }
    case '%other':
      return err(decodeFailed(`Unsupported KeeperSandboxResult variant: ${result.__typename}`))
    default: {
      const exhaustive: never = result
      return err(
        decodeFailed(`Unsupported KeeperSandboxResult variant: ${String((exhaustive as { readonly __typename?: unknown }).__typename ?? 'unknown')}`),
      )
    }
  }
}

export async function fetchSandboxFleet(
  opts: FetchRelayQueryOptions = {},
): Promise<Result<SandboxFleetRead, ApiError>> {
  const res = await fetchRelaySnapshot<SandboxesRelayFleetQuery>(
    sandboxesRelayFleetQuery,
    {},
    opts,
  )
  if (!res.ok) return res
  const decoded = decodeSandboxFleetResult(res.value.sandboxes, res.value.keeperCleanup)
  switch (decoded.kind) {
    case 'ok':
      return ok(decoded.data)
    case 'unavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'sandbox_unavailable',
        message: decoded.message,
        retryable: true,
      })
    case 'decode_error':
      return err(decodeFailed(decoded.message))
  }
}

export async function fetchKeeperSandbox(
  keeper: string,
  opts: FetchRelayQueryOptions = {},
): Promise<Result<KeeperSandboxData | 'pending' | null, ApiError>> {
  const res = await fetchRelaySnapshot<SandboxesRelayKeeperQuery>(
    sandboxesRelayKeeperQuery,
    { keeper },
    opts,
  )
  if (!res.ok) {
    if (res.error.kind === 'forbidden') {
      return err({
        ...res.error,
        message: '이 Keeper의 샌드박스 상태는 소유자 또는 관리자만 조회할 수 있습니다 (403).',
      })
    }
    return res
  }
  return decodeKeeperSandboxResult(keeper, res.value.keeperSandbox)
}
