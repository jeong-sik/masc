/**
 * Schema at the boundary of `GET /api/v1/keepers/:name/memory/personal`, the
 * Admin-only private read of every account's personal Memory facts
 * (lib/server/server_dashboard_http_keeper_memory_personal.ml).
 *
 * Closed: an unknown field, connector kind or account version fails the whole
 * read instead of showing a partial or defaulted row.
 */

import { apiGet, type ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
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

export function fetchKeeperPersonalMemoryApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperPersonalMemory, ApiError>> {
  return apiGet<KeeperPersonalMemory>(
    `/api/v1/keepers/${encodeURIComponent(keeper)}/memory/personal`,
    // Private rows: no ETag cache keeps the body after the section closes.
    { signal, cache: 'no-store', decode: (raw) => decodeKeeperPersonalMemory(raw, keeper) },
  )
}
