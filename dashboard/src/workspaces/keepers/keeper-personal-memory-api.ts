/**
 * Schema at the boundary of `Query.keeperPersonalMemory`, the private read of
 * every account's personal Memory facts (lib/graphql_logs_and_keeper_memory.ml).
 *
 * Closed: an unknown connector kind or account version fails the whole read
 * instead of showing a partial or defaulted row.
 */

import { graphql } from 'relay-runtime'
import type { KeeperPersonalMemoryApiQuery } from '../../__generated__/KeeperPersonalMemoryApiQuery.graphql'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { Schema } from '../../lib/wire-schema'

const SnowflakeSchema = Schema.String.pipe(Schema.pattern(/^[1-9][0-9]*$/))

export const personalMemoryIdPattern = /^sha256-personal:[0-9a-f]{64}$/

const PersonalFactSchema = Schema.Struct({
  memory_id: Schema.String.pipe(Schema.pattern(personalMemoryIdPattern)),
  account: Schema.Struct({
    kind: Schema.Literal('discord_user'),
    version: Schema.Literal(1),
    user_id: SnowflakeSchema,
  }),
  // Names the Discord connector has seen for the ids; null when it has not.
  account_name: Schema.NullOr(Schema.String),
  server_name: Schema.NullOr(Schema.String),
  channel_name: Schema.NullOr(Schema.String),
  conversation: Schema.Struct({
    kind: Schema.Literal('discord'),
    guild_id: Schema.NullOr(SnowflakeSchema),
    channel_id: SnowflakeSchema,
  }),
  claim: Schema.String,
  first_seen: Schema.Finite,
  last_seen: Schema.Finite,
  evidence_message_ids: Schema.NonEmptyArray(SnowflakeSchema),
})

const PersonalMemorySchema = Schema.Union(
  Schema.Struct({ keeper: Schema.String, present: Schema.Literal(false) }),
  Schema.Struct({
    keeper: Schema.String,
    present: Schema.Literal(true),
    revision: Schema.NonNegativeInt,
    facts: Schema.Array(PersonalFactSchema),
  }),
)

export type PersonalMemoryFact = Schema.Schema.Type<typeof PersonalFactSchema>
export type KeeperPersonalMemory = Schema.Schema.Type<typeof PersonalMemorySchema>

const decodeClosed = Schema.decodeUnknownSync(PersonalMemorySchema, { onExcessProperty: 'error' })

export function decodeKeeperPersonalMemory(raw: unknown, keeper: string): KeeperPersonalMemory {
  const decoded = decodeClosed(raw)
  if (decoded.keeper !== keeper) throw new Error('개인 기억 응답의 Keeper가 요청과 다릅니다.')
  return decoded
}

const keeperPersonalMemoryApiQuery = graphql`
  query KeeperPersonalMemoryApiQuery($keeper: String!) {
    keeperPersonalMemory(keeper: $keeper) {
      __typename
      ... on KeeperPersonalMemoryAbsent {
        keeper
        present
      }
      ... on KeeperPersonalMemoryPresent {
        keeper
        present
        revision
        facts {
          memoryId
          account {
            kind
            version
            userId
          }
          accountName
          conversation {
            kind
            guildId
            channelId
          }
          serverName
          channelName
          claim
          firstSeen
          lastSeen
          evidenceMessageIds
        }
      }
      ... on KeeperPersonalMemoryReadError {
        keeper
        readError
      }
    }
  }
`

type PersonalMemoryAnswer = KeeperPersonalMemoryApiQuery['response']['keeperPersonalMemory']

const UNREADABLE = '개인 기억 응답의 형식을 해석하지 못했습니다.'

function schemaDrift(cause: unknown): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'schema_drift',
    message: cause instanceof Error ? cause.message : String(cause),
    retryable: false,
    cause,
  }
}

/** The closed schema judges every value; the answer only gets the schema's key names. */
function decodeWire(raw: unknown, keeper: string): Result<KeeperPersonalMemory, ApiError> {
  try {
    return ok(decodeKeeperPersonalMemory(raw, keeper))
  } catch (cause) {
    return err(schemaDrift(cause))
  }
}

function decodePersonalMemoryAnswer(
  answer: PersonalMemoryAnswer,
  keeper: string,
): Result<KeeperPersonalMemory, ApiError> {
  switch (answer.__typename) {
    case 'KeeperPersonalMemoryAbsent':
      return decodeWire({ keeper: answer.keeper, present: answer.present }, keeper)
    case 'KeeperPersonalMemoryPresent': {
      // Check the containers before projecting their fields into the closed schema.
      const facts: unknown = answer.facts
      if (!Array.isArray(facts) || !facts.every(fact =>
        isRecord(fact) && isRecord(fact.account) && isRecord(fact.conversation))) {
        return err(schemaDrift(new Error(UNREADABLE)))
      }
      return decodeWire(
        {
          keeper: answer.keeper,
          present: answer.present,
          revision: answer.revision,
          facts: answer.facts.map((fact) => ({
            memory_id: fact.memoryId,
            account: { kind: fact.account.kind, version: fact.account.version, user_id: fact.account.userId },
            account_name: fact.accountName,
            server_name: fact.serverName,
            channel_name: fact.channelName,
            conversation: {
              kind: fact.conversation.kind,
              guild_id: fact.conversation.guildId,
              channel_id: fact.conversation.channelId,
            },
            claim: fact.claim,
            first_seen: fact.firstSeen,
            last_seen: fact.lastSeen,
            evidence_message_ids: fact.evidenceMessageIds,
          })),
        },
        keeper,
      )
    }
    case 'KeeperPersonalMemoryReadError':
      return err({
        kind: 'server',
        status: 500,
        code: 'personal_memory_read_failed',
        message: answer.readError,
        retryable: true,
      })
    case '%other':
      return err(schemaDrift(new Error(UNREADABLE)))
    default: {
      const exhaustive: never = answer
      void exhaustive
      return err(schemaDrift(new Error(UNREADABLE)))
    }
  }
}

export async function fetchKeeperPersonalMemoryApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperPersonalMemory, ApiError>> {
  // Private rows: neither the browser's HTTP cache nor the transport's ETag cache keeps the
  // body after the section closes.
  const res = await fetchRelaySnapshot<KeeperPersonalMemoryApiQuery>(
    keeperPersonalMemoryApiQuery,
    { keeper },
    { signal, noStore: true },
  )
  if (!res.ok) return res
  // An answer with no variant at all is a broken contract, not an absent memory.
  // The check reads an `unknown` alias so the decoder keeps the generated union.
  const answered: unknown = res.value.keeperPersonalMemory
  if (!isRecord(answered) || typeof answered.__typename !== 'string') {
    return err(schemaDrift(new Error(UNREADABLE)))
  }
  return decodePersonalMemoryAnswer(res.value.keeperPersonalMemory, keeper)
}
