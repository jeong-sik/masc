/**
 * The host runtime logs of a Keeper's sandbox (`Query.keeperSandboxLogs`).
 *
 * The server answers every case with a variant. The three failures carry the
 * messages the REST route sent with 404, 503 and 502, and become the same kinds
 * of error. A state or variant this build does not know fails the read instead
 * of showing a log that looks empty.
 */

import { graphql } from 'relay-runtime'
import type { KeeperSandboxLogsReadQuery } from '../../__generated__/KeeperSandboxLogsReadQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'

/** Lines asked of each instance's stdout and stderr. */
const SANDBOX_LOGS_TAIL = 200

const keeperSandboxLogsReadQuery = graphql`
  query KeeperSandboxLogsReadQuery($keeper: String!, $tail: Int) {
    keeperSandboxLogs(keeper: $keeper, tail: $tail) {
      __typename
      ... on KeeperSandboxLogsSnapshot {
        backend
        state
        reason
        reasonCode
        instances {
          instanceId
          instanceName
          running
          stdout
          stderr
          error
        }
      }
      ... on KeeperSandboxLogsNotFound {
        message
      }
      ... on KeeperSandboxLogsMetaReadFailed {
        message
      }
      ... on KeeperSandboxLogsBackendFailed {
        message
      }
    }
  }
`

export type SandboxLogsState = 'available' | 'no_instance' | 'no_local_stream'

export interface SandboxLogInstance {
  readonly instanceId: string
  readonly instanceName: string
  readonly running: boolean | null
  readonly stdout: string
  readonly stderr: string
  readonly error: string | null
}

export interface SandboxLogsPayload {
  readonly backend: string | null
  readonly state: SandboxLogsState
  readonly reason: string | null
  readonly reasonCode: string | null
  readonly instances: readonly SandboxLogInstance[]
}

type SandboxLogsAnswer = KeeperSandboxLogsReadQuery['response']['keeperSandboxLogs']
type SnapshotAnswer = Extract<SandboxLogsAnswer, { readonly __typename: 'KeeperSandboxLogsSnapshot' }>

const UNREADABLE = '호스트 샌드박스 로그 응답 형식을 해석하지 못했습니다.'

function decodeFailure(message: string): ApiError {
  return { kind: 'decode', status: 200, code: 'decode_failed', message, retryable: false }
}

function sandboxLogsState(state: SnapshotAnswer['state']): SandboxLogsState | null {
  switch (state) {
    case 'AVAILABLE':
      return 'available'
    case 'NO_INSTANCE':
      return 'no_instance'
    case 'NO_LOCAL_STREAM':
      return 'no_local_stream'
    default: {
      const unnamed: '%future added value' = state
      void unnamed
      return null
    }
  }
}

function decodeKeeperSandboxLogs(answer: SandboxLogsAnswer): Result<SandboxLogsPayload, ApiError> {
  switch (answer.__typename) {
    case 'KeeperSandboxLogsSnapshot': {
      const instances: unknown = answer.instances
      if (!Array.isArray(instances) || !instances.every(isRecord)) return err(decodeFailure(UNREADABLE))
      const state = sandboxLogsState(answer.state)
      if (state === null) {
        return err(decodeFailure(`${UNREADABLE} (상태: ${String(answer.state)})`))
      }
      return ok({
        backend: answer.backend ?? null,
        state,
        reason: answer.reason ?? null,
        reasonCode: answer.reasonCode ?? null,
        instances: answer.instances.map((instance) => ({
          instanceId: instance.instanceId,
          instanceName: instance.instanceName,
          running: instance.running ?? null,
          stdout: instance.stdout,
          stderr: instance.stderr,
          error: instance.error ?? null,
        })),
      })
    }
    case 'KeeperSandboxLogsNotFound':
      return err({ kind: 'not_found', status: 404, code: 'keeper_not_found', message: answer.message, retryable: false })
    case 'KeeperSandboxLogsMetaReadFailed':
      return err({
        kind: 'server',
        status: 503,
        code: 'sandbox_logs_meta_read_failed',
        message: answer.message,
        retryable: true,
      })
    case 'KeeperSandboxLogsBackendFailed':
      return err({
        kind: 'server',
        status: 502,
        code: 'sandbox_logs_backend_failed',
        message: answer.message,
        retryable: true,
      })
    case '%other':
      return err(decodeFailure(UNREADABLE))
    default: {
      const exhaustive: never = answer
      void exhaustive
      return err(decodeFailure(UNREADABLE))
    }
  }
}

export async function readKeeperSandboxLogs(
  keeper: string,
  opts: FetchRelayQueryOptions,
): Promise<Result<SandboxLogsPayload, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperSandboxLogsReadQuery>(
    keeperSandboxLogsReadQuery,
    { keeper, tail: SANDBOX_LOGS_TAIL },
    opts,
  )
  if (!res.ok) return res
  // An answer with no variant at all is a broken contract, not a quiet Keeper.
  // The check reads an `unknown` alias so the decoder keeps the generated union.
  const answered: unknown = res.value.keeperSandboxLogs
  if (!isRecord(answered) || typeof answered.__typename !== 'string') {
    return err(decodeFailure(UNREADABLE))
  }
  return decodeKeeperSandboxLogs(res.value.keeperSandboxLogs)
}
