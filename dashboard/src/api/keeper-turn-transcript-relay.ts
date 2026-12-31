/**
 * Relay GraphQL reader for per-turn transcript diagnostics on
 * `Query.keeperTurnDiagnostics.turnTranscript`.
 *
 * Kept separate from `dashboard-turn-records.ts` so `dashboard-turn-records.ts`
 * can re-export `TurnTranscript` / `fetchKeeperTurnTranscript` without a module
 * cycle.
 */

import { graphql } from 'relay-runtime'
import type {
  KeeperTurnTranscriptRelayQuery,
  KeeperTurnTranscriptRole,
} from '../__generated__/KeeperTurnTranscriptRelayQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { fetchRelaySnapshot } from '../core/relay-environment'
import { decodeFailed, type ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'

export type TurnTranscriptLine = {
  role: 'user' | 'assistant' | 'request_failure'
  content: string
  ts: number
}

export type TurnTranscript = {
  schema: 'masc.keeper.turn-transcript.v2'
  keeper: string
  turn_ref: string
  found: boolean
  source: 'keeper_chat_store'
  user: TurnTranscriptLine[]
  assistant: TurnTranscriptLine[]
}

const keeperTurnTranscriptRelayQuery = graphql`
  query KeeperTurnTranscriptRelayQuery($keeper: String!, $turnRef: String!) {
    keeperTurnDiagnostics(keeper: $keeper, turnRef: $turnRef) {
      keeper
      turnRef
      turnTranscript {
        __typename
        ... on KeeperTurnTranscriptReady {
          found
          user {
            role
            content
            ts
          }
          assistant {
            role
            content
            ts
          }
        }
        ... on KeeperTurnTranscriptUnavailable {
          detail
        }
      }
    }
  }
`

function mapTranscriptRole(
  role: KeeperTurnTranscriptRole,
): 'user' | 'assistant' | 'request_failure' | null {
  switch (role) {
    case 'USER':
      return 'user'
    case 'ASSISTANT':
      return 'assistant'
    case 'REQUEST_FAILURE':
      return 'request_failure'
    default: {
      const unknown: '%future added value' = role
      void unknown
      return null
    }
  }
}

export function mapRelayTurnTranscript(
  data: KeeperTurnTranscriptRelayQuery['response'],
  expectedKeeper: string,
  expectedTurnRef: string,
): Result<TurnTranscript, ApiError> {
  const diag = data.keeperTurnDiagnostics
  if (diag.keeper !== expectedKeeper || diag.turnRef !== expectedTurnRef) {
    return err(
      decodeFailed(
        '선택한 Keeper와 턴의 발화 원문을 확인할 수 없습니다.',
        'turn_transcript_mismatch',
      ),
    )
  }

  const result = diag.turnTranscript
  switch (result.__typename) {
    case 'KeeperTurnTranscriptUnavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'turn_transcript_unavailable',
        message: result.detail.trim() || '발화 원문을 읽을 수 없습니다.',
        retryable: true,
      })
    case 'KeeperTurnTranscriptReady': {
      const decodeSide = (
        rows: ReadonlyArray<{
          readonly role: KeeperTurnTranscriptRole
          readonly content: string
          readonly ts: number
        }>,
        side: 'user' | 'assistant',
      ): TurnTranscriptLine[] | null => {
        const lines: TurnTranscriptLine[] = []
        for (const row of rows) {
          const role = mapTranscriptRole(row.role)
          if (
            role === null
            || (side === 'user' ? role !== 'user' : role === 'user')
            || typeof row.content !== 'string'
            || typeof row.ts !== 'number'
            || !Number.isFinite(row.ts)
          ) {
            return null
          }
          lines.push({ role, content: row.content, ts: row.ts })
        }
        return lines
      }
      const user = decodeSide(result.user, 'user')
      const assistant = decodeSide(result.assistant, 'assistant')
      if (
        user === null
        || assistant === null
        || result.found !== (user.length > 0 || assistant.length > 0)
      ) {
        return err(
          decodeFailed(
            '유효하지 않은 keeper turn transcript payload',
            'turn_transcript_decode_error',
          ),
        )
      }
      return ok({
        schema: 'masc.keeper.turn-transcript.v2',
        keeper: expectedKeeper,
        turn_ref: expectedTurnRef,
        found: result.found,
        source: 'keeper_chat_store',
        user,
        assistant,
      })
    }
    default: {
      const unknown: '%other' = result.__typename
      return err(
        decodeFailed(
          `알 수 없는 KeeperTurnTranscriptResult: ${String(unknown)}`,
          'turn_transcript_decode_error',
        ),
      )
    }
  }
}

export async function fetchKeeperTurnTranscriptRelay(
  keeper: string,
  turnRef: string,
  signal?: AbortSignal,
): Promise<Result<TurnTranscript, ApiError>> {
  const res = await fetchRelaySnapshot<KeeperTurnTranscriptRelayQuery>(
    keeperTurnTranscriptRelayQuery,
    { keeper, turnRef },
    { signal, noStore: true, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
  )
  if (!res.ok) return res
  return mapRelayTurnTranscript(res.value, keeper, turnRef)
}
