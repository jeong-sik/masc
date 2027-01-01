/**
 * Relay GraphQL readers for `Query.keeperTurnDiagnostics`:
 * - `turnRecord` (`KeeperTurnRecordRelayQuery`)
 * - `providerInputManifest` (`KeeperProviderInputManifestRelayQuery`)
 * - `providerInputPart` (`KeeperProviderInputPartRelayQuery`)
 * - `turnTranscript` (re-exported from `../../api/keeper-turn-transcript-relay`)
 *
 * Every read uses `fetchRelaySnapshot(..., { noStore: true })` so retries or
 * later tool rounds for the same `(keeper, turnRef)` never serve stale cache
 * entries and private Keeper diagnostics stay out of shared caches.
 */

import { graphql } from 'relay-runtime'
import type { KeeperProviderInputManifestRelayQuery } from '../../__generated__/KeeperProviderInputManifestRelayQuery.graphql'
import type { KeeperProviderInputPartRelayQuery } from '../../__generated__/KeeperProviderInputPartRelayQuery.graphql'
import type { KeeperTurnRecordRelayQuery } from '../../__generated__/KeeperTurnRecordRelayQuery.graphql'
import {
  decodeProviderInputPartGraphql,
  decodeProviderInputSnapshotGraphql,
  decodeReplyProviderInputPartGraphql,
  type ProviderInputPart,
  type ProviderInputSnapshot,
  type ReplyProviderInputPart,
} from '../../api/dashboard-provider-input'
import {
  decodeTurnRecordExact,
  type TurnRecordEntry,
} from '../../api/dashboard-turn-records'
import { fetchKeeperTurnTranscriptRelay } from '../../api/keeper-turn-transcript-relay'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'

export { fetchKeeperTurnTranscriptRelay }

const keeperTurnRecordRelayQuery = graphql`
  query KeeperTurnRecordRelayQuery($keeper: String!, $turnRef: String!) {
    keeperTurnDiagnostics(keeper: $keeper, turnRef: $turnRef) {
      keeper
      turnRef
      turnRecord {
        __typename
        ... on KeeperTurnRecordDiagnosticReady {
          skippedRows
          recordJson
        }
        ... on KeeperTurnRecordNotFound {
          notFoundDetail
        }
        ... on KeeperTurnRecordUnavailable {
          unavailableDetail
        }
      }
    }
  }
`

const keeperProviderInputManifestRelayQuery = graphql`
  query KeeperProviderInputManifestRelayQuery(
    $keeper: String!
    $turnRef: String!
    $includeReplyEvidence: Boolean
  ) {
    keeperTurnDiagnostics(keeper: $keeper, turnRef: $turnRef) {
      keeper
      turnRef
      providerInputManifest(includeReplyEvidence: $includeReplyEvidence) {
        __typename
        ... on KeeperProviderInputManifestReady {
          manifestJson
        }
        ... on KeeperProviderInputManifestNotFound {
          notFoundDetail
        }
        ... on KeeperProviderInputManifestUnavailable {
          unavailableDetail
        }
      }
    }
  }
`

const keeperProviderInputPartRelayQuery = graphql`
  query KeeperProviderInputPartRelayQuery(
    $keeper: String!
    $turnRef: String!
    $index: Int!
    $includeReplyEvidence: Boolean
  ) {
    keeperTurnDiagnostics(keeper: $keeper, turnRef: $turnRef) {
      keeper
      turnRef
      providerInputPart(
        includeReplyEvidence: $includeReplyEvidence
        index: $index
      ) {
        __typename
        ... on KeeperProviderInputPartReady {
          partJson
        }
        ... on KeeperProviderInputPartInvalidIndex {
          invalidDetail
        }
        ... on KeeperProviderInputPartNotFound {
          notFoundDetail
        }
        ... on KeeperProviderInputPartUnavailable {
          unavailableDetail
        }
      }
    }
  }
`

function parseJsonStrict(raw: string, errorMessage: string, code: string): Result<unknown, ApiError> {
  try {
    return ok(JSON.parse(raw) as unknown)
  } catch {
    return err(decodeFailed(errorMessage, code))
  }
}

export function mapRelayTurnRecord(
  data: KeeperTurnRecordRelayQuery['response'],
  expectedKeeper: string,
  expectedTurnRef: string,
): Result<TurnRecordEntry, ApiError> {
  const diag = data.keeperTurnDiagnostics
  if (diag.keeper !== expectedKeeper || diag.turnRef !== expectedTurnRef) {
    return err(
      decodeFailed(
        '유효하지 않은 keeper turn record lookup payload',
        'turn_record_mismatch',
      ),
    )
  }
  const result = diag.turnRecord
  switch (result.__typename) {
    case 'KeeperTurnRecordNotFound':
      return err({
        kind: 'not_found',
        status: 404,
        code: 'turn_record_not_found',
        message: result.notFoundDetail.trim() || '턴 기록을 찾을 수 없습니다.',
        retryable: false,
      })
    case 'KeeperTurnRecordUnavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'turn_record_unavailable',
        message: result.unavailableDetail.trim() || '턴 기록을 읽을 수 없습니다.',
        retryable: true,
      })
    case 'KeeperTurnRecordDiagnosticReady': {
      if (!Number.isSafeInteger(result.skippedRows) || result.skippedRows < 0) {
        return err(
          decodeFailed(
            '유효하지 않은 keeper turn record lookup payload',
            'turn_record_decode_error',
          ),
        )
      }
      const parsed = parseJsonStrict(
        result.recordJson,
        '유효하지 않은 keeper turn record lookup payload',
        'turn_record_decode_error',
      )
      if (!parsed.ok) return parsed
      const record = decodeTurnRecordExact(parsed.value, expectedKeeper, expectedTurnRef)
      if (!record) {
        return err(
          decodeFailed(
            '유효하지 않은 keeper turn record lookup payload',
            'turn_record_decode_error',
          ),
        )
      }
      return ok(record)
    }
    default: {
      const unknown: '%other' = result.__typename
      return err(
        decodeFailed(
          `알 수 없는 KeeperTurnRecordDiagnosticResult: ${String(unknown)}`,
          'turn_record_decode_error',
        ),
      )
    }
  }
}

export async function fetchKeeperTurnRecordRelay(
  keeper: string,
  turnRef: string,
  signal?: AbortSignal,
): Promise<Result<TurnRecordEntry, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperTurnRecordRelayQuery>(
    keeperTurnRecordRelayQuery,
    { keeper, turnRef },
    {
      signal, noStore: true, timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      keeperInputPreparation: 'promptCaptureId', keeperTurnEvidence: 'retained',
    },
  )
  if (!res.ok) return res
  return mapRelayTurnRecord(res.value, keeper, turnRef)
}

export function mapRelayProviderInputManifest(
  data: KeeperProviderInputManifestRelayQuery['response'],
  expectedKeeper: string,
  expectedTurnRef: string,
): Result<ProviderInputSnapshot, ApiError> {
  const diag = data.keeperTurnDiagnostics
  if (diag.keeper !== expectedKeeper || diag.turnRef !== expectedTurnRef) {
    return err(
      decodeFailed(
        'provider-input manifest does not match the requested keeper and turn',
        'provider_input_mismatch',
      ),
    )
  }
  const result = diag.providerInputManifest
  switch (result.__typename) {
    case 'KeeperProviderInputManifestNotFound':
      return err({
        kind: 'not_found',
        status: 404,
        code: 'provider_input_not_found',
        message: result.notFoundDetail.trim() || '제공자 입력 스냅샷을 찾을 수 없습니다.',
        retryable: false,
      })
    case 'KeeperProviderInputManifestUnavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'provider_input_unavailable',
        message: result.unavailableDetail.trim() || '제공자 입력 스냅샷을 읽을 수 없습니다.',
        retryable: true,
      })
    case 'KeeperProviderInputManifestReady': {
      const parsed = parseJsonStrict(
        result.manifestJson,
        'provider-input manifest does not match the requested keeper and turn',
        'provider_input_decode_error',
      )
      if (!parsed.ok) return parsed
      const snapshot = decodeProviderInputSnapshotGraphql(parsed.value)
      if (snapshot === null || snapshot.keeper !== expectedKeeper || snapshot.turnRef !== expectedTurnRef) {
        return err(
          decodeFailed(
            'provider-input manifest does not match the requested keeper and turn',
            'provider_input_decode_error',
          ),
        )
      }
      return ok(snapshot)
    }
    default: {
      const unknown: '%other' = result.__typename
      return err(
        decodeFailed(
          `알 수 없는 KeeperProviderInputManifestResult: ${String(unknown)}`,
          'provider_input_decode_error',
        ),
      )
    }
  }
}

export async function fetchKeeperProviderInputRelay(
  keeper: string,
  turnRef: string,
  signal?: AbortSignal,
): Promise<Result<ProviderInputSnapshot, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperProviderInputManifestRelayQuery>(
    keeperProviderInputManifestRelayQuery,
    { keeper, turnRef, includeReplyEvidence: true },
    { signal, noStore: true, timeoutMs: DEFAULT_GET_TIMEOUT_MS, keeperInputPreparation: 'promptCaptureId' },
  )
  if (!res.ok) return res
  return mapRelayProviderInputManifest(res.value, keeper, turnRef)
}

export function mapRelayProviderInputPart(
  data: KeeperProviderInputPartRelayQuery['response'],
  expected: { readonly keeper: string; readonly turnRef: string; readonly part: ProviderInputPart },
  replyEvidence: boolean,
): Result<string | ReplyProviderInputPart, ApiError> {
  const diag = data.keeperTurnDiagnostics
  if (diag.keeper !== expected.keeper || diag.turnRef !== expected.turnRef) {
    return err(
      decodeFailed(
        `provider-input part ${expected.part.index} does not match the manifest`,
        'provider_input_part_mismatch',
      ),
    )
  }
  const result = diag.providerInputPart
  switch (result.__typename) {
    case 'KeeperProviderInputPartInvalidIndex':
      return err({
        kind: 'validation',
        status: 400,
        code: 'provider_input_part_invalid_index',
        message: result.invalidDetail.trim() || '잘못된 입력 파트 인덱스입니다.',
        retryable: false,
      })
    case 'KeeperProviderInputPartNotFound':
      return err({
        kind: 'not_found',
        status: 404,
        code: 'provider_input_part_not_found',
        message: result.notFoundDetail.trim() || '입력 파트를 찾을 수 없습니다.',
        retryable: false,
      })
    case 'KeeperProviderInputPartUnavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'provider_input_part_unavailable',
        message: result.unavailableDetail.trim() || '입력 파트를 읽을 수 없습니다.',
        retryable: true,
      })
    case 'KeeperProviderInputPartReady': {
      const parsed = parseJsonStrict(
        result.partJson,
        `provider-input part ${expected.part.index} does not match the manifest`,
        'provider_input_part_decode_error',
      )
      if (!parsed.ok) return parsed
      const content = replyEvidence
        ? decodeReplyProviderInputPartGraphql(parsed.value, expected)
        : decodeProviderInputPartGraphql(parsed.value, expected)
      if (content === null) {
        return err(
          decodeFailed(
            `provider-input part ${expected.part.index} does not match the manifest`,
            'provider_input_part_decode_error',
          ),
        )
      }
      return ok(content)
    }
    default: {
      const unknown: '%other' = result.__typename
      return err(
        decodeFailed(
          `알 수 없는 KeeperProviderInputPartResult: ${String(unknown)}`,
          'provider_input_part_decode_error',
        ),
      )
    }
  }
}

export async function fetchKeeperProviderInputPartRelay(
  keeper: string,
  turnRef: string,
  part: ProviderInputPart,
  signal?: AbortSignal,
  replyEvidence = false,
): Promise<Result<string | ReplyProviderInputPart, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperProviderInputPartRelayQuery>(
    keeperProviderInputPartRelayQuery,
    { keeper, turnRef, index: part.index, includeReplyEvidence: replyEvidence },
    { signal, noStore: true, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
  )
  if (!res.ok) return res
  return mapRelayProviderInputPart(res.value, { keeper, turnRef, part }, replyEvidence)
}
