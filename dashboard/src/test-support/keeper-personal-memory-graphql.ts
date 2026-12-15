/**
 * Test fixture builders for `KeeperPersonalMemoryApiQuery` (`Query.keeperPersonalMemory`).
 *
 * `keeperPersonalMemoryFromLegacy` takes the inventory the REST route used to send
 * (`memory_id`, `evidence_message_ids`, ...) and builds the GraphQL answer, so a test
 * keeps the inventory and the rows it always wrote.
 */

export const KEEPER_PERSONAL_MEMORY_GQL_OP = 'KeeperPersonalMemoryApiQuery'

export function isKeeperPersonalMemoryGqlUrl(url: string): boolean {
  return url.includes('/graphql') && url.includes(`operationName=${KEEPER_PERSONAL_MEMORY_GQL_OP}`)
}

/** The variables a read sent, or `null` when the URL carries none. */
export function keeperPersonalMemoryVariables(url: string): Record<string, unknown> | null {
  const raw = new URL(url, 'http://localhost').searchParams.get('variables')
  return raw === null ? null : (JSON.parse(raw) as Record<string, unknown>)
}

type Row = Record<string, unknown>

function asRow(value: unknown): Row {
  return typeof value === 'object' && value !== null ? (value as Row) : {}
}

function factOf(legacy: Row): Row {
  const account = asRow(legacy.account)
  const conversation = asRow(legacy.conversation)
  return {
    memoryId: legacy.memory_id,
    account: { kind: account.kind, version: account.version, userId: account.user_id },
    accountName: legacy.account_name ?? null,
    conversation: { kind: conversation.kind, guildId: conversation.guild_id ?? null, channelId: conversation.channel_id },
    serverName: legacy.server_name ?? null,
    channelName: legacy.channel_name ?? null,
    claim: legacy.claim,
    firstSeen: legacy.first_seen,
    lastSeen: legacy.last_seen,
    evidenceMessageIds: legacy.evidence_message_ids,
  }
}

/** The answer envelope for an inventory written in the REST route's shape. */
export function keeperPersonalMemoryFromLegacy(legacy: {
  readonly keeper: string
  readonly present: boolean
  readonly revision?: number
  readonly facts?: readonly unknown[]
}): { data: { keeperPersonalMemory: Row } } {
  if (!legacy.present) {
    return {
      data: { keeperPersonalMemory: { __typename: 'KeeperPersonalMemoryAbsent', keeper: legacy.keeper, present: false } },
    }
  }
  return {
    data: {
      keeperPersonalMemory: {
        __typename: 'KeeperPersonalMemoryPresent',
        keeper: legacy.keeper,
        present: true,
        revision: legacy.revision ?? 0,
        facts: (legacy.facts ?? []).map((fact) => factOf(asRow(fact))),
      },
    },
  }
}

export function keeperPersonalMemoryReadError(keeper: string, readError: string): { data: { keeperPersonalMemory: Row } } {
  return { data: { keeperPersonalMemory: { __typename: 'KeeperPersonalMemoryReadError', keeper, readError } } }
}
